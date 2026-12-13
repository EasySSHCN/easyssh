package cn.easyssh.app.bridge

import android.annotation.SuppressLint
import android.content.Context
import android.util.Log
import android.webkit.JavascriptInterface
import android.webkit.WebView
import android.webkit.WebViewClient
import cn.easyssh.app.ui.HostStatus
import cn.easyssh.app.ui.HostStore
import cn.easyssh.app.ui.KnownHostStore
import cn.easyssh.app.ui.SshHost
import cn.easyssh.app.ui.SettingsStore
import cn.easyssh.app.ui.TerminalBridge
import cn.easyssh.app.ui.TerminalSessionStatus
import cn.easyssh.app.ui.TerminalUiStatus
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap

/**
 * 终端 WebView 桥（ad-found 骨架 + ad-int 接线）：
 * cn.easyssh.app.ui.TerminalBridge 的原生实现。
 *
 * 数据链路（移植 harmony GatewayBridge/NTermBridge，16ms 合帧规格一致）：
 * - 上行：xterm onData → base64 → window.EasySSHAndroid.onData(b64)（@JavascriptInterface）
 *   → decode → SshBridge.SessionHandle.write（UTF-8）
 * - 下行：Rust 事件 "d:<b64>" → 16ms 合帧缓冲 → evaluateJavascript window.__push('b1,b2,…')
 * - 状态：s:open/exit/error/closed → __state(state, msg) + TerminalUiStatus StateFlow
 * - 尺寸：__fit 后 JS 上报 onResize(cols, rows) → SessionHandle.resize
 *
 * H3 断线重连（对齐 harmony TerminalPage.scheduleReconnect 语义）：
 * - 仅运行中断线（s:closed 非手动）自动重连；手动断开（user disconnect / closeSession）不重连；
 * - 指数退避 1/2/4/8/16s（上限 30s），共 5 次；每次黄条 detail「N 秒后第 n/5 次重连」；
 * - 凭据/期望指纹内存复用（Session.cachedHost 首次成功解析后缓存）；
 * - 重连成功（s:open 且 attempt>0）：xterm 写绿字「── 已重连(第 n 次) · shell 已重建 · 历史已保留 ──」
 *   （缓冲不清空），状态徽章回到 ●；RECONNECTING 期间徽章 ◐n/5。
 *
 * 广播（多会话同步输入）：broadcastSessions 活跃会话注册表子集；
 * 组内任一会话的 write（快捷命令/输入框/xterm onData）广播到组内全部会话。
 *
 * known_hosts：首连采集指纹 → KnownHostStore.accept；复连传入复验，不符 → FINGERPRINT_WARN。
 */
class TerminalWebBridge(
    private val context: Context,
    private val hostStore: HostStore,
    private val knownHostStore: KnownHostStore,
    private val settings: SettingsStore,
) : TerminalBridge {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val sessions = ConcurrentHashMap<String, Session>()

    /** 广播组（活跃 SessionHandle 注册表的子集；📢 高亮 + write 广播） */
    private val broadcastSessions = ConcurrentHashMap.newKeySet<String>()
    private val _broadcastSet = MutableStateFlow<Set<String>>(emptySet())

    private inner class Session(val sessionId: String) {
        var webView: WebView? = null
        var jsReady = false
        var handle: SshBridge.SessionHandle? = null
        var connectJob: Job? = null
        var frameJob: Job? = null
        var manualClose = false
        var expectFp: String? = null

        /** H3：凭据内存复用（首次成功解析的 SshHost 缓存；重连直用，不重读 store） */
        var cachedHost: SshHost? = null

        /** H3：重连计数（0=非重连路径；1..5） */
        var reconnectAttempt: Int = 0
        var reconnecting = false

        /** 16ms 合帧缓冲（UTF-8 文本段；pushText 通道） */
        val frameBuf = StringBuilder()
        val frameLock = Any()

        /** 下行取证计数 */
        var dlCount = 0L

        private val _status = MutableStateFlow(TerminalUiStatus(TerminalSessionStatus.DISCONNECTED))
        val status: StateFlow<TerminalUiStatus> = _status.asStateFlow()

        fun setStatus(s: TerminalSessionStatus, detail: String? = null, attempt: Int = 0) {
            _status.value = TerminalUiStatus(s, detail, attempt)
        }

        fun pushText(text: String) {
            synchronized(frameLock) { frameBuf.append(text) }
        }

        fun flushFrame() {
            val batch: String
            synchronized(frameLock) {
                if (frameBuf.isEmpty()) return
                batch = frameBuf.toString()
                frameBuf.setLength(0)
            }
            dlCount += batch.length
            Log.d(TAG, "flushFrame chars=${batch.length} dlTotal=$dlCount")
            evalJs("window.__pushText && window.__pushText(${jsonStr(batch)})")
            // 取证：write 后 dump xterm 行缓冲（前几次足够定位）
            if (dlCount < 400) {
                evalJs("window.__dumpBuf && window.__dumpBuf('after-push')")
            }
        }

        fun evalJs(js: String) {
            val w = webView ?: return
            w.post { w.evaluateJavascript(js, null) }
        }

        fun startFramePump() {
            frameJob?.cancel()
            frameJob = scope.launch {
                // 16ms 合帧（与 harmony 16ms pump 同规格）
                while (isActive) {
                    delay(16)
                    flushFrame()
                }
            }
        }

        fun teardown() {
            manualClose = true
            frameJob?.cancel()
            connectJob?.cancel()
            handle?.disconnect("user disconnect")
            handle = null
            SshBridge.registry.remove(sessionId)
            broadcastSessions.remove(sessionId)
            refreshBroadcastSet()
            sessions.remove(sessionId)
        }
    }

    // ------------------------------------------------------------------
    // TerminalBridge 接口实现
    // ------------------------------------------------------------------

    @SuppressLint("SetJavaScriptEnabled")
    override fun onWebViewReady(sessionId: String, webView: WebView) {
        Log.i(TAG, "onWebViewReady sid=$sessionId url=${webView.url} thread=${Thread.currentThread().name}")
        val st = sessions.getOrPut(sessionId) { Session(sessionId) }
        st.webView = webView
        st.evalJs("window.__reset && window.__reset()")
        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = false
            allowFileAccess = true
            allowFileAccessFromFileURLs = false
            allowUniversalAccessFromFileURLs = false
            cacheMode = android.webkit.WebSettings.LOAD_NO_CACHE
            // CSS 像素 = WebView 物理宽（不缩放）；页面已有 viewport meta
            useWideViewPort = false
            loadWithOverviewMode = false
        }
        webView.webViewClient = object : WebViewClient() {
            override fun onPageFinished(view: WebView, url: String) {
                Log.i(TAG, "onPageFinished sid=$sessionId url=$url")
                st.startFramePump()
                // WebView 尺寸就绪后重 fit（首 fit 在页面解析期，wrap 尺寸未定会算出 rows=1）
                st.evalJs("window.__refit && window.__refit()")
            }
        }
        // JS 侧 console 转发 logcat（取证 __pushText 到达；带 sid 区分双 WebView）
        webView.webChromeClient = object : android.webkit.WebChromeClient() {
            override fun onConsoleMessage(message: android.webkit.ConsoleMessage): Boolean {
                Log.d(TAG, "js-console[$sessionId]: ${message.message()}")
                return true
            }
        }
        webView.addJavascriptInterface(JsBridge(sessionId), "EasySSHAndroid")
        webView.loadUrl("file:///android_asset/terminal/index.html")
        // 修复（内测 F-03）：connectJob 完成后不会复位为 null，导致同会话再次进入终端页
        // 永不重新发起连接（connectPipeline 首次失败/断开后的重入死链）。改为 isCompleted 判定。
        val prevJob = st.connectJob
        if (st.handle == null && (prevJob == null || prevJob.isCompleted)) {
            st.manualClose = false
            st.connectJob = scope.launch { connectPipeline(sessionId) }
        }
    }

    override fun writeToTerminal(sessionId: String, data: String) {
        val st = sessions[sessionId] ?: return
        // 广播组：组内会话的输入同步到组内全部活跃会话
        val targets: List<SshBridge.SessionHandle> =
            if (sessionId in broadcastSessions) {
                broadcastSessions.mapNotNull { sessions[it]?.handle }
            } else {
                listOfNotNull(st.handle)
            }
        targets.forEach { it.write(data) }
    }

    /** 特殊键 → xterm 转义序列（键令牌与 ad-ui SpecialKeys 对齐） */
    override fun sendSpecialKey(sessionId: String, key: String) {
        val seq = SPECIAL_KEY_SEQUENCES[key] ?: COMBO_KEY_SEQUENCES[key] ?: return
        writeToTerminal(sessionId, seq)
    }

    override fun setFontSize(sessionId: String, fontPx: Float) {
        sessions[sessionId]?.evalJs("window.__fontSize(${fontPx.toInt()})")
    }

    override fun findInPage(sessionId: String, query: String, next: Boolean) {
        val q = query.replace("\\", "\\\\").replace("'", "\\'")
        sessions[sessionId]?.evalJs("window.__search('$q', ${if (next) "true" else "false"})")
    }

    override fun clearScreen(sessionId: String) {
        sessions[sessionId]?.evalJs("window.__clear && window.__clear()")
    }

    override fun observeStatus(sessionId: String): StateFlow<TerminalUiStatus> {
        return sessions.getOrPut(sessionId) { Session(sessionId) }.status
    }

    /** 广播模式（多会话同步输入）：BroadcastScreen 批量勾选后逐会话开关 */
    override fun setBroadcast(sessionId: String, enabled: Boolean) {
        if (enabled) broadcastSessions.add(sessionId) else broadcastSessions.remove(sessionId)
        refreshBroadcastSet()
    }

    override fun observeBroadcast(): StateFlow<Set<String>> = _broadcastSet.asStateFlow()

    override fun closeSession(sessionId: String) {
        sessions[sessionId]?.teardown()
    }

    /** 手动重连：断开旧句柄后走完整 connect（凭据与指纹内存重用；attempt 归零单发） */
    override fun reconnect(sessionId: String) {
        val st = sessions[sessionId] ?: return
        st.manualClose = false
        st.reconnectAttempt = 0
        st.connectJob?.cancel()
        st.handle?.disconnect("manual reconnect")
        st.handle = null
        SshBridge.registry.remove(sessionId)
        st.setStatus(TerminalSessionStatus.RECONNECTING, "manual", 0)
        st.evalJs("window.__state('connecting','')")
        st.connectJob = scope.launch { connectPipeline(sessionId) }
    }

    private fun refreshBroadcastSet() {
        // 只保留仍在线的会话
        broadcastSessions.retainAll { sessions.containsKey(it) }
        _broadcastSet.value = broadcastSessions.toSortedSet()
    }

    /** 会话状态回写 HostStore：SFTP/广播页按 host.status==CONNECTED 判活跃会话（缺这层则恒空） */
    private fun updateHostStatus(st: Session, status: HostStatus) {
        scope.launch {
            try {
                val cur = hostStore.hosts.value.firstOrNull { it.id == st.sessionId } ?: return@launch
                if (cur.status != status) {
                    hostStore.upsert(cur.copy(status = status))
                    Log.i(TAG, "hostStore status ${st.sessionId} -> $status")
                }
            } catch (t: Throwable) {
                Log.w(TAG, "updateHostStatus failed sid=${st.sessionId}", t)
            }
        }
    }

    // ------------------------------------------------------------------
    // 连接流程（H3 生命周期策略）
    // ------------------------------------------------------------------

    private suspend fun fetchHost(sessionId: String): SshHost? {
        val cached = sessions[sessionId]?.cachedHost
        if (cached != null) return cached
        return hostStore.hosts.first { list -> list.any { it.id == sessionId } }
            .firstOrNull { it.id == sessionId }
    }

    /** 统一连接管线：首连/手动重连（attempt=0 单发）+ H3 断线自动重连（1/2/4/8/16s×5） */
    private suspend fun connectPipeline(sessionId: String) {
        val st = sessions[sessionId] ?: return
        Log.i(TAG, "connectPipeline enter sid=$sessionId attempt=${st.reconnectAttempt}")
        if (st.reconnecting) {
            Log.w(TAG, "connectPipeline skip: already reconnecting sid=$sessionId")
            return
        }
        st.reconnecting = true
        try {
            val host = fetchHost(sessionId) ?: run {
                Log.e(TAG, "connectPipeline: host NOT FOUND sid=$sessionId (hostStore.size=${hostStore.hosts.value.size})")
                st.setStatus(TerminalSessionStatus.DISCONNECTED, "host missing")
                st.evalJs("window.__state('error', ${jsonStr("host missing")})")
                return
            }
            st.cachedHost = host
            Log.i(
                TAG,
                "connectPipeline host loaded sid=$sessionId id=${host.id} name=${host.name} " +
                    "target=${host.host}:${host.port} user=${host.username} auth=${host.authMode} " +
                    "gw=${host.gatewayMode} secretLen=${host.secretRef.length}",
            )

            val attempt0 = st.reconnectAttempt
            val (handle, err) = establishOnce(st, host)
            if (handle != null) {
                Log.i(TAG, "connectPipeline established sid=$sessionId (attempt0=$attempt0)")
                st.handle = handle
                SshBridge.registry[sessionId] = handle
                startEventPump(st, handle)
                handle.shell(80, 24)
                Log.i(TAG, "connectPipeline shell(80,24) requested sid=$sessionId")
                recordFingerprintIfNeeded(st, host)
                return // s:open 事件回调处理徽章/绿字
            }
            // 失败分类
            val msg = err ?: "unknown"
            Log.e(TAG, "connectPipeline FAILED sid=$sessionId attempt0=$attempt0 err=$msg")
            if (attempt0 > 0) {
                // 重连路径：退避继续（下一轮 attempt 由 scheduleReconnect 驱动）
                st.setStatus(TerminalSessionStatus.RECONNECTING, "重连尝试失败（继续退避）：${msg.take(80)}", attempt0)
                return
            }
            if (msg.contains("HOST_KEY_MISMATCH")) {
                st.setStatus(TerminalSessionStatus.FINGERPRINT_WARN, msg)
                updateHostStatus(st, HostStatus.FINGERPRINT_WARN)
                st.evalJs("window.__state('error', ${jsonStr(msg)})")
            } else {
                st.setStatus(TerminalSessionStatus.DISCONNECTED, msg)
                st.evalJs("window.__state('error', ${jsonStr(msg)})")
            }
        } catch (t: Throwable) {
            // Error 不得逃逸协程（UnsatisfiedLinkError/UniffiInternalError 等）：全量落日志并转状态
            Log.e(TAG, "connectPipeline THROWABLE sid=$sessionId", t)
            st.setStatus(TerminalSessionStatus.DISCONNECTED, "fatal: ${t.message ?: t.javaClass.simpleName}")
            st.evalJs("window.__state('error', ${jsonStr("fatal: ${t.message ?: t.javaClass.simpleName}")})")
        } finally {
            st.reconnecting = false
        }
    }

    /**
     * H3 断线重连（对齐 harmony scheduleReconnect）：指数退避 1/2/4/8/16s 上限 30s、
     * 共 5 次；凭据与指纹内存重用；手动断开立即终止。
     */
    private suspend fun scheduleReconnect(st: Session, why: String) {
        if (st.manualClose) return
        if (st.reconnecting) return
        st.reconnecting = true
        Log.i(TAG, "scheduleReconnect start sid=${st.sessionId} why=$why")
        try {
            val host = st.cachedHost
            while (st.reconnectAttempt < RECONNECT_MAX_ATTEMPTS) {
                st.reconnectAttempt += 1
                val n = st.reconnectAttempt
                val backoff = minOf(1000L * (1L shl (n - 1)), RECONNECT_BACKOFF_CAP_MS)
                Log.i(TAG, "reconnect attempt=$n/$RECONNECT_MAX_ATTEMPTS backoff=${backoff}ms sid=${st.sessionId}")
                st.setStatus(
                    TerminalSessionStatus.RECONNECTING,
                    "${why.take(40)} · ${backoff / 1000} 秒后第 $n/$RECONNECT_MAX_ATTEMPTS 次重连",
                    n,
                )
                delay(backoff)
                if (st.manualClose) {
                    st.setStatus(TerminalSessionStatus.DISCONNECTED, "manual")
                    st.evalJs("window.__state('closed-manual','')")
                    st.reconnectAttempt = 0
                    return
                }
                val (handle, err) = establishOnce(st, host ?: return)
                if (handle != null) {
                    st.handle = handle
                    SshBridge.registry[st.sessionId] = handle
                    startEventPump(st, handle)
                    handle.shell(80, 24)
                    recordFingerprintIfNeeded(st, host)
                    // s:open 事件回调写「已重连(第 n 次)」绿字并复位徽章
                    return
                }
                st.setStatus(
                    TerminalSessionStatus.RECONNECTING,
                    "重连尝试失败（继续退避）：${(err ?: "unknown").take(80)}",
                    n,
                )
            }
            // 5 次退避耗尽 → 停止重连
            st.reconnectAttempt = 0
            st.setStatus(
                TerminalSessionStatus.DISCONNECTED,
                "重连失败（已尝试 $RECONNECT_MAX_ATTEMPTS 次）· 请手动重连",
            )
            st.evalJs("window.__state('closed', ${jsonStr("reconnect exhausted")})")
        } finally {
            st.reconnecting = false
        }
    }

    /** 单次建立（凭据内存复用）：返回 (handle, 错误文本)；成功 err=null */
    private suspend fun establishOnce(st: Session, host: SshHost): Pair<SshBridge.SessionHandle?, String?> {
        Log.i(
            TAG,
            "establishOnce enter sid=${st.sessionId} target=${host.host}:${host.port} " +
                "user=${host.username} gwMode=${host.gatewayMode} key=${looksLikeKey(host.secretRef)}",
        )
        return try {
            val targetHost: String
            val targetPort: Int
            var gwPassword: String? = null
            if (host.gatewayMode) {
                // 网关模式：登录 + WSS 隧道 → 本地回环端口（Rust 内完成）
                val gwUrl = settings.gatewayUrl.value.trim()
                val gwToken = settings.gatewayToken.value.trim()
                Log.i(TAG, "establishOnce gateway tunnel url=$gwUrl rid=${host.gatewayResourceId}")
                val tunnel = SshBridge.connectViaGateway(
                    gatewayBase = gwUrl,
                    longToken = gwToken,
                    resourceId = host.gatewayResourceId,
                    sshUser = host.username,
                    sshPassword = host.secretRef,
                )
                targetHost = "127.0.0.1"
                targetPort = tunnel.localPort.toInt()
                gwPassword = host.secretRef
            } else {
                targetHost = host.host
                targetPort = host.port
            }

            val secret = host.secretRef
            val keyText = if (host.authMode != cn.easyssh.app.ui.AuthMode.PASSWORD &&
                secret.isNotBlank() && looksLikeKey(secret)
            ) secret else null

            val khId = "${host.host}:${host.port}"
            val recordedFp = st.expectFp
                ?: knownHostStore.entries.value
                    .firstOrNull { it.host == khId }?.fingerprintSha256
            st.expectFp = recordedFp
            Log.i(
                TAG,
                "establishOnce dial sid=${st.sessionId} dial=$targetHost:$targetPort " +
                    "passwordLen=${(gwPassword ?: if (keyText == null) secret else "").length} " +
                    "key=${keyText != null} fp=${recordedFp?.take(12) ?: "first-connect"}",
            )

            val handle = SshBridge.connect(
                sessionId = st.sessionId,
                host = targetHost,
                port = targetPort,
                username = host.username,
                password = gwPassword ?: if (keyText == null) secret else "",
                hostFingerprint = recordedFp,
                privateKeyText = keyText,
            )
            Log.i(TAG, "establishOnce OK sid=${st.sessionId} handle created")
            handle to null
        } catch (t: Throwable) {
            // SshException.Ssh 的 message 被 uniffi 包装为 "message=<原文>"；Error 同样收口（不逃逸协程）
            val msg = t.message ?: t.toString()
            Log.e(TAG, "establishOnce FAILED sid=${st.sessionId} ${t.javaClass.name}: $msg", t)
            null to msg
        }
    }

    private fun startEventPump(st: Session, handle: SshBridge.SessionHandle) {
        scope.launch {
            handle.events.collect { msg -> onSessionEvent(st, msg) }
        }
    }

    private suspend fun recordFingerprintIfNeeded(st: Session, host: SshHost) {
        val khId = "${host.host}:${host.port}"
        val recorded = knownHostStore.entries.value.firstOrNull { it.host == khId }?.fingerprintSha256
        if (recorded == null) {
            val fp = SshBridge.lastHostFingerprint()
            if (fp != null) knownHostStore.accept(khId, fp)
        }
    }

    private fun onSessionEvent(st: Session, msg: String) {
        if (msg.startsWith("d:")) {
            // 下行：base64 → UTF-8 文本（桌面版同 lossy 语义；二进制流不适用终端）
            val bytes = try {
                Base64.getDecoder().decode(msg.substring(2))
            } catch (_: IllegalArgumentException) {
                return
            }
            st.pushText(String(bytes, Charsets.UTF_8))
            return
        }
        Log.i(TAG, "event sid=${st.sessionId} msg=${msg.take(120)}")
        when {
            msg == "s:open" -> {
                if (st.reconnectAttempt > 0) {
                    val n = st.reconnectAttempt
                    st.reconnectAttempt = 0
                    Log.i(TAG, "s:open RECONNECTED sid=${st.sessionId} attempt=$n")
                    st.setStatus(TerminalSessionStatus.CONNECTED, "已重连(第 $n 次)")
                    updateHostStatus(st, HostStatus.CONNECTED)
                    st.evalJs("window.__state('open','')")
                    // 绿字横幅写进 xterm（缓冲不清空，历史保留——harmony nterm 同款语义）
                    st.evalJs(
                        "window.__text('\\u001b[32m── 已重连(第 $n 次) · shell 已重建 · 历史已保留 ──\\u001b[0m\\r\\n')",
                    )
                } else {
                    Log.i(TAG, "s:open sid=${st.sessionId}")
                    st.setStatus(TerminalSessionStatus.CONNECTED)
                    updateHostStatus(st, HostStatus.CONNECTED)
                    st.evalJs("window.__state('open','')")
                }
            }
            msg.startsWith("s:exit:") -> {
                val code = msg.removePrefix("s:exit:")
                st.evalJs("window.__state('exit', ${jsonStr(code)})")
            }
            msg.startsWith("s:error:") -> {
                val why = msg.removePrefix("s:error:")
                if (st.reconnectAttempt > 0) {
                    st.setStatus(TerminalSessionStatus.RECONNECTING, "重连尝试失败（继续退避）：${why.take(80)}", st.reconnectAttempt)
                } else {
                    st.setStatus(TerminalSessionStatus.DISCONNECTED, why)
                    st.evalJs("window.__state('error', ${jsonStr(why)})")
                }
            }
            msg.startsWith("s:closed:") -> {
                val why = msg.removePrefix("s:closed:")
                Log.w(TAG, "s:closed sid=${st.sessionId} why=$why manual=${st.manualClose}")
                st.handle = null
                SshBridge.registry.remove(st.sessionId)
                updateHostStatus(st, HostStatus.OFFLINE)
                if (st.manualClose || why == "user disconnect" || why == "user") {
                    // 手动断开：不重连（H3 边界）
                    st.setStatus(TerminalSessionStatus.DISCONNECTED, "manual")
                    st.evalJs("window.__state('closed-manual','')")
                    return
                }
                st.evalJs("window.__state('closed', ${jsonStr(why)})")
                // H3 运行中断线 → 自动重连（xterm 缓冲保持）
                scope.launch { scheduleReconnect(st, why) }
            }
        }
    }

    private fun jsonStr(s: String): String {
        val sb = StringBuilder("'")
        for (c in s) {
            when (c) {
                '\'' -> sb.append("\\'")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                else -> if (c.code < 0x20) sb.append("\\u%04x".format(c.code)) else sb.append(c)
            }
        }
        return sb.append('\'').toString()
    }

    private fun looksLikeKey(text: String): Boolean =
        text.contains("BEGIN ") && text.contains("PRIVATE KEY") || text.contains("PuTTY-User-Key-File")

    // ------------------------------------------------------------------
    // JS 桥（assets/terminal/index.html 调用面）
    // ------------------------------------------------------------------

    private inner class JsBridge(private val sessionId: String) {
        @JavascriptInterface
        fun onData(b64: String) {
            val st = sessions[sessionId] ?: return
            try {
                val bytes = Base64.getDecoder().decode(b64)
                writeToTerminal(sessionId, String(bytes, Charsets.UTF_8))
            } catch (_: IllegalArgumentException) {
            }
        }

        @JavascriptInterface
        fun onResize(cols: Int, rows: Int) {
            sessions[sessionId]?.handle?.resize(cols, rows)
        }

        @JavascriptInterface
        fun onReady() {
            val st = sessions[sessionId] ?: return
            st.jsReady = true
        }
    }

    companion object {
        /** 全链路诊断日志 tag（IT 回归：adb logcat -d | grep easyssh-ssh） */
        const val TAG = "easyssh-ssh"

        /** H3 重连：最多 5 次；退避上限 30s（1/2/4/8/16s 序列实际到不了 30） */
        const val RECONNECT_MAX_ATTEMPTS = 5
        const val RECONNECT_BACKOFF_CAP_MS = 30_000L

        /** 主键条/功能键令牌 → xterm 转义序列（与 harmony 键序列表同构） */
        val SPECIAL_KEY_SEQUENCES: Map<String, String> = mapOf(
            "ESC" to "\u001b",
            "TAB" to "\t",
            "UP" to "\u001b[A",
            "DOWN" to "\u001b[B",
            "RIGHT" to "\u001b[C",
            "LEFT" to "\u001b[D",
            "HOME" to "\u001b[H",
            "END" to "\u001b[F",
            "PGUP" to "\u001b[5~",
            "PGDN" to "\u001b[6~",
            "F1" to "\u001bOP",
            "F2" to "\u001bOQ",
            "F3" to "\u001bOR",
            "F4" to "\u001bOS",
            "F5" to "\u001b[15~",
            "F6" to "\u001b[17~",
            "F7" to "\u001b[18~",
            "F8" to "\u001b[19~",
            "F9" to "\u001b[20~",
            "F10" to "\u001b[21~",
            "F11" to "\u001b[23~",
            "F12" to "\u001b[24~",
            "CTRL_C" to "\u0003",
            "CTRL_V" to "\u0016",
            "CTRL_Z" to "\u001a",
        )

        /** 组合键令牌（CTRL_<X>，X=A..Z）→ C0 控制字符（页面拼前缀后直发） */
        val COMBO_KEY_SEQUENCES: Map<String, String> by lazy {
            buildMap {
                for (c in 'A'..'Z') {
                    put("CTRL_$c", (c.code - 64).toChar().toString())
                }
                for (c in 'A'..'Z') {
                    put("ALT_$c", "\u001b${c.lowercaseChar()}")
                }
            }
        }
    }
}
