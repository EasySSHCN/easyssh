package cn.easyssh.app.bridge

import uniffi.easyssh_android.GatewayTunnel
import uniffi.easyssh_android.OtaProgressCallback
import uniffi.easyssh_android.SftpProgressCallback as UniSftpProgressCallback
import uniffi.easyssh_android.SftpTransferOutcome
import uniffi.easyssh_android.SshSession
import uniffi.easyssh_android.TerminalEventCallback
import uniffi.easyssh_android.keyGenerate as rustKeyGenerate
import uniffi.easyssh_android.knockFire as rustKnockFire
import uniffi.easyssh_android.otaCheck as rustOtaCheck
import uniffi.easyssh_android.otaCheckMobile as rustOtaCheckMobile
import uniffi.easyssh_android.otaDownload as rustOtaDownload
import uniffi.easyssh_android.otaDownloadMobile as rustOtaDownloadMobile
import uniffi.easyssh_android.sftpDownload
import uniffi.easyssh_android.sftpDownloadDir as rustSftpDownloadDir
import uniffi.easyssh_android.sftpDownloadResumable as rustSftpDownloadResumable
import uniffi.easyssh_android.sftpTransferCancel as rustSftpTransferCancel
import uniffi.easyssh_android.sftpUploadResumable as rustSftpUploadResumable
import uniffi.easyssh_android.sftpLs
import uniffi.easyssh_android.sftpMkdir as rustSftpMkdir
import uniffi.easyssh_android.sftpRemove as rustSftpRemove
import uniffi.easyssh_android.sftpRename as rustSftpRename
import uniffi.easyssh_android.sftpStat as rustSftpStat
import uniffi.easyssh_android.sftpUpload
import uniffi.easyssh_android.sshConnect
import uniffi.easyssh_android.sshConnectViaGateway
import uniffi.easyssh_android.sshHandshake
import uniffi.easyssh_android.sshLastHostFingerprint
import uniffi.easyssh_android.sshProbe
import uniffi.easyssh_android.webdavPull as rustWebdavPull
import uniffi.easyssh_android.webdavPush as rustWebdavPush
import uniffi.easyssh_android.version as rustVersion
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import java.util.concurrent.ConcurrentHashMap

/**
 * EasySSH Android 原生 SSH 门面（ad-found）。
 * 包装 UniFFI 生成层（包 uniffi.easyssh_android，产物 crates/easyssh-android/bindings/android，
 * 构建链：android/build-rust.ps1 → cargo ndk 三 ABI so + Kotlin 生成物拷入 app/src/main/java），
 * 对上层提供：连接（口令/私钥/PPK/known_hosts）、shell 事件流（SharedFlow<String>）、
 * write/resize/disconnect、SFTP 三操作、网关隧道、host key 指纹采集。
 *
 * 事件流协议（与 crates/easyssh-android/src/ssh.rs 的回调字符串一致，即 harmony H2 同款）：
 *   "d:<base64>"      终端输出（base64，字节无损）
 *   "s:open"          pty+shell 已建立
 *   "s:exit:<code>"   远端 exit status
 *   "s:error:<原因>"   通道级错误
 *   "s:closed:<原因>"  通道/连接关闭
 * 错误为 SshException.Ssh（其 message 被 uniffi 包装为 "message=<原文>"，含分类前缀）：
 *   HOST_KEY_MISMATCH / AUTH_PUBLICKEY_REJECTED / KEY_DECODE / auth: / connect: / GW_*
 */
object SshBridge {

    private const val TAG = "easyssh-ssh"

    init {
        try {
            System.loadLibrary("easyssh_android")
            android.util.Log.i(TAG, "libeasyssh_android.so loaded OK")
        } catch (t: Throwable) {
            // UnsatisfiedLinkError 等必须显式落日志（Error 不进普通 catch）
            android.util.Log.e(TAG, "libeasyssh_android.so LOAD FAILED", t)
            throw t
        }
    }

    /** 事件缓冲：Rust reader 30ms 聚合粒度，终端页另有 16ms 合帧，256 条余量足够背压 */
    private const val EVENT_BUFFER = 256

    /** 构建信息（russh 版本 + easyssh-core 自检），链路诊断用 */
    fun version(): String = rustVersion()

    /** 活跃 SessionHandle 注册表（sessionId → handle）：SftpBridge/广播组按 id 取句柄；
     *  TerminalWebBridge 连接成功 put、teardown remove。 */
    internal val registry = ConcurrentHashMap<String, SessionHandle>()

    fun session(sessionId: String): SessionHandle? = registry[sessionId]

    /** 当前活跃会话 id 集合（SFTP/广播页会话候选的双保险来源：
     *  HostStore.status 回写有异步时差，registry 是连接事实的权威源） */
    fun activeSessionIds(): Set<String> = registry.keys.toSet()

    class SessionHandle internal constructor(
        val sessionId: String,
        internal val raw: SshSession,
    ) {
        private val _events = MutableSharedFlow<String>(extraBufferCapacity = EVENT_BUFFER)

        /** shell 事件流（Rust 回调线程发射；收集方自行切线程） */
        val events: SharedFlow<String> = _events

        /** 建立 pty+shell；结果经 [events] 的 s:open / s:error 上报 */
        fun shell(cols: Int, rows: Int) {
            android.util.Log.i(TAG, "shell() request cols=$cols rows=$rows sid=$sessionId")
            raw.shell(cols.toUInt(), rows.toUInt(), object : TerminalEventCallback {
                override fun onEvent(message: String) {
                    _events.tryEmit(message)
                }
            })
            android.util.Log.i(TAG, "shell() call returned (async reader task started) sid=$sessionId")
        }

        /** 键盘上行（UTF-8 文本；同步无锁入队，writer task 写 SSH channel） */
        fun write(data: String) = raw.write(data)

        /** window-change（shell 未启动前暂存） */
        fun resize(cols: Int, rows: Int) = raw.resize(cols.toUInt(), rows.toUInt())

        /** 断开并关闭会话（幂等） */
        fun disconnect(reason: String? = null) = raw.disconnect(reason)
    }

    /**
     * SSH 连接（直连或网关本地隧道口）。
     * - hostFingerprint：known_hosts 记录的 "SHA256:xxxx"；null = 首连（信任并采集）；
     *   采集结果用 [lastHostFingerprint] 读取后由调用方落 EncryptedSharedPreferences。
     * - privateKeyText：OpenSSH PEM 或 PuTTY PPK v2/v3 文本（自动识别）；非空走公钥认证。
     * 失败抛 SshException（message 带分类前缀）。
     */
    suspend fun connect(
        sessionId: String,
        host: String,
        port: Int,
        username: String,
        password: String,
        timeoutMs: Int = 15000,
        hostFingerprint: String? = null,
        privateKeyText: String? = null,
        keyPassphrase: String? = null,
    ): SessionHandle {
        android.util.Log.i(
            TAG,
            "sshConnect enter sid=$sessionId $host:$port user=$username timeout=${timeoutMs}ms " +
                "fp=${hostFingerprint?.take(12) ?: "first"} key=${privateKeyText != null} pwLen=${password.length}",
        )
        val t0 = android.os.SystemClock.elapsedRealtime()
        val raw = try {
            sshConnect(
                host = host,
                port = port.toUInt(),
                username = username,
                password = password,
                timeoutMs = timeoutMs.toUInt(),
                hostFingerprint = hostFingerprint,
                privateKeyText = privateKeyText,
                keyPassphrase = keyPassphrase,
            )
        } catch (t: Throwable) {
            android.util.Log.e(
                TAG,
                "sshConnect THREW sid=$sessionId after ${android.os.SystemClock.elapsedRealtime() - t0}ms " +
                    "${t.javaClass.name}: ${t.message}",
                t,
            )
            throw t
        }
        android.util.Log.i(
            TAG,
            "sshConnect OK sid=$sessionId in ${android.os.SystemClock.elapsedRealtime() - t0}ms",
        )
        return SessionHandle(sessionId, raw)
    }

    // ---------------- SFTP（E4/T1，远端路径，字节数返回） ----------------

    /** 列远端目录 → JSON 数组文本 [{name,isDir,size,mtime}]（目录优先+按名排序） */
    suspend fun sftpLs(handle: SessionHandle, remotePath: String): String =
        sftpLs(handle.raw, remotePath)

    /** 下载远端文件（流式，maxBytes 默认 16MB 上限）→ 写入字节数 */
    suspend fun sftpDownload(
        handle: SessionHandle,
        remotePath: String,
        localPath: String,
        maxBytes: Long? = null,
    ): Long = sftpDownload(handle.raw, remotePath, localPath, maxBytes?.toULong()).toLong()

    /** 上传本地文件（流式分块，maxBytes 默认 16MB 上限）→ 上传字节数 */
    suspend fun sftpUpload(
        handle: SessionHandle,
        remotePath: String,
        localPath: String,
        maxBytes: Long? = null,
    ): Long = sftpUpload(handle.raw, remotePath, localPath, maxBytes?.toULong()).toLong()

    // ---------------- C-01 SFTP 流式 + 断点续传 + 进度 + 取消 ----------------
    //
    // Rust 契约（crates/easyssh-android/src/ssh.rs）：
    //   sftp_download_resumable / sftp_upload_resumable → SftpTransferOutcome{bytes,total,resumedFrom,path}
    //   下载写 `<local>.part`，完成后原子改名；resume=true 按 `.part` 长度 seek 续传；
    //   sftp_transfer_cancel(id) 置位取消旗标 → 传输循环下一 chunk 抛
    //   SshException.Ssh("TRANSFER_CANCELED: ...")，`.part` 保留可续传。

    /** 传输结果（Kotlin 侧解耦 ULong，UI/Store 只用 Long） */
    data class TransferOutcome(
        /** 本次实际写入字节（续传时为增量） */
        val bytes: Long,
        /** 文件总大小（远端/本地原文；0 = 未知，进度条退化为不确定） */
        val total: Long,
        /** 续传起点（0 = 全新传输） */
        val resumedFrom: Long,
        /** 最终落地路径（下载=本地绝对路径；上传=远端路径） */
        val path: String,
    )

    /** 取消/暂停时 Rust 抛出的错误前缀（`.part` 保留，可 resume） */
    const val TRANSFER_CANCELED = "TRANSFER_CANCELED"

    /** 异常文案是否属于「用户主动暂停/取消」 */
    fun isTransferCanceled(t: Throwable): Boolean =
        (t.message ?: "").contains(TRANSFER_CANCELED)

    /**
     * 流式下载（可续传 + 进度）。
     *
     * @param transferId 稳定任务 id（= [cn.easyssh.app.ui.TransferTask.id]），供 [sftpTransferCancel] 暂停；
     * @param maxBytes null = Rust 侧默认 16MB 硬上限（C-01 设计约束）；
     * @param resume true = 按已存在的 `<local>.part` 续传（任务重跑自动续传）；
     * @param onProgress 在 Rust 传输循环线程回调（非主线程），transferred/total 单位字节。
     *   异常必须吞掉，绝不能穿回 Rust（否则打断传输）。
     */
    suspend fun sftpDownloadResumable(
        handle: SessionHandle,
        transferId: String,
        remotePath: String,
        localPath: String,
        maxBytes: Long? = null,
        resume: Boolean = true,
        onProgress: ((transferred: Long, total: Long) -> Unit)? = null,
    ): TransferOutcome {
        val cb = progressCallback(onProgress)
        val out = rustSftpDownloadResumable(
            transferId,
            handle.raw,
            remotePath,
            localPath,
            maxBytes?.toULong(),
            resume,
            cb,
        )
        return out.toBridge()
    }

    /** 流式上传（可续传 + 进度）；远端已有大小 < 本地大小时从该偏移续写 */
    suspend fun sftpUploadResumable(
        handle: SessionHandle,
        transferId: String,
        remotePath: String,
        localPath: String,
        maxBytes: Long? = null,
        resume: Boolean = true,
        onProgress: ((transferred: Long, total: Long) -> Unit)? = null,
    ): TransferOutcome {
        val cb = progressCallback(onProgress)
        val out = rustSftpUploadResumable(
            transferId,
            handle.raw,
            remotePath,
            localPath,
            maxBytes?.toULong(),
            resume,
            cb,
        )
        return out.toBridge()
    }

    /**
     * 置位取消旗标（同步、立即返回，不阻塞）：true=命中在途传输。
     * 语义 = 暂停（保留 `.part` 可续传）；删除半成品由调用方决定。
     */
    fun sftpTransferCancel(transferId: String): Boolean =
        rustSftpTransferCancel(transferId)

    private fun progressCallback(
        onProgress: ((Long, Long) -> Unit)?,
    ): UniSftpProgressCallback = object : UniSftpProgressCallback {
        override fun onProgress(transferred: ULong, total: ULong) {
            val sink = onProgress ?: return
            try {
                sink(transferred.toLong(), total.toLong())
            } catch (t: Throwable) {
                android.util.Log.w(TAG, "sftp progress callback threw: ${t.message}")
            }
        }
    }

    private fun SftpTransferOutcome.toBridge(): TransferOutcome = TransferOutcome(
        bytes = bytes.toLong(),
        total = total.toLong(),
        resumedFrom = resumedFrom.toLong(),
        path = path,
    )

    // ---------------- E5 SFTP 补齐（远端路径；语义对齐 ohos lib.rs） ----------------

    /** 新建远端目录（父目录须已存在） */
    suspend fun sftpMkdir(handle: SessionHandle, path: String) =
        rustSftpMkdir(handle.raw, path)

    /** 远端重命名 */
    suspend fun sftpRename(handle: SessionHandle, from: String, to: String) =
        rustSftpRename(handle.raw, from, to)

    /** 统一删除：文件直接删；目录 recursive=true 递归，缺省只删空目录（非空报错） */
    suspend fun sftpRemove(handle: SessionHandle, path: String, recursive: Boolean = false) =
        rustSftpRemove(handle.raw, path, recursive)

    /** 远端 stat → JSON {isDir,isSymlink,size,mtime,atime,perms,permsOctal,uid,gid} */
    suspend fun sftpStat(handle: SessionHandle, path: String): String =
        rustSftpStat(handle.raw, path)

    /** 整目录递归下载（深度 40 / 2 万条目防护）→ JSON {files,dirs,bytes,failed,truncated} */
    suspend fun sftpDownloadDir(
        handle: SessionHandle,
        remoteDir: String,
        localDir: String,
        maxFileBytes: Long? = null,
    ): String = rustSftpDownloadDir(handle.raw, remoteDir, localDir, maxFileBytes?.toULong())

    // ---------------- E5 knock / keygen / webdav（无会话依赖，独立入口） ----------------

    /**
     * SPA 单包授权 / knockd 序列敲门。cfgJson（camelCase）：
     * host 必填；sshPort 默认 22；type "sequence"|"spa"；ports "7000,8000"；
     * protocol udp|tcp；delayMs；seqTimeout；spaPort 默认 62201；key/hmacKey（SPA）；
     * openPorts "tcp/22"；fwTimeout 默认 30。
     * 成功返回 JSON {ok,kind,host,sshPort,reachable,elapsedMs,windowSec}；
     * 失败抛 SshException，message 带 KNOCK_INVALID:/KNOCK_TIMEOUT: 前缀。
     */
    suspend fun knockFire(cfgJson: String): String = rustKnockFire(cfgJson)

    /**
     * 生成 OpenSSH 密钥对。algo "ed25519"（默认）|"rsa"（bits clamp 2048..=8192）；
     * passphrase 非空 → PKCS#8 加密 PEM。
     * 返回 JSON {algo,bits,encrypted,privateKeyPem,pubLine,fingerprint}。
     */
    suspend fun keyGenerate(algo: String?, bits: Int?, passphrase: String?): String =
        rustKeyGenerate(algo, bits?.toUInt(), passphrase)

    /** 配置打包 + WebDAV PUT（.esshbak，与桌面版逐字节互通）→ JSON {ok,bytes,filename,urlRedacted} */
    suspend fun webdavPush(cfgJson: String): String = rustWebdavPush(cfgJson)

    /** WebDAV GET + 信封解密 → payload JSON 字符串（错口令/包损坏抛 ESSHBAK| 前缀） */
    suspend fun webdavPull(cfgJson: String): String = rustWebdavPull(cfgJson)

    // ---------------- F-OTA（安卓自建 OTA：清单验签 + APK 下载校验） ----------------

    /**
     * 检查更新：拉取 [manifestUrl] 指向的清单并做 Ed25519 验签（公钥编译期内嵌 so），
     * **验签通过后**再做版本单调校验。
     *
     * 对应 Rust `ota_check(manifest_url, current_version, current_version_code)`
     * （crates/easyssh-android/src/ota.rs::check）：返回 JSON `{ok,version,versionCode,apkUrl,
     * sha256,notes,releaseDate,signatureVerified,pubkeyFingerprint,fetchedAt,
     * currentVersion,currentVersionCode,versionIncreasing}`。
     *
     * **版本单调校验在 Rust 侧强制执行**（防旧清单回放）：清单版本不高于本机 →
     * 抛 `OTA_VERSION|更新包版本不高于当前版本，已拒绝`，不回包、不进安装链路。
     * [currentVersion]/[currentVersionCode] 由调用方传 `BuildConfig.VERSION_NAME` /
     * `BuildConfig.VERSION_CODE`（Rust 侧不硬编码版本号）。
     *
     * 失败抛 SshException，message 带分类前缀（用 [OtaError.code] 归一）：
     * OTA_ARG / OTA_PUBKEY / OTA_NET / OTA_FORMAT / OTA_SIG / OTA_VERSION。
     */
    suspend fun otaCheck(
        manifestUrl: String,
        currentVersion: String,
        currentVersionCode: Long,
    ): String {
        val url = manifestUrl.trim()
        android.util.Log.i(TAG, "otaCheck url=${url.take(120)} cur=$currentVersion/$currentVersionCode")
        return rustOtaCheck(url, currentVersion, currentVersionCode)
    }

    /**
     * 下载 APK 到 [destDir]（Rust 侧边下边算 SHA-256，落盘前校验；摘要不符直接删包），
     * 返回本地 APK 绝对路径。
     *
     * - [destDir]：传 `OtaInstaller.destDir(context)`（= filesDir/ota，与 file_paths.xml 一致）。
     * - [onProgress]：**在 Rust 的 spawn_blocking 线程上回调**（非主线程），
     *   received/total 单位字节，total=0 表示服务端未给 Content-Length；
     *   实现方需自行切线程（UI 建议 MutableStateFlow + collectAsState，天然线程安全）。
     *   传 null 等价于空实现（Rust 侧 `ota::download_to` 要求非空回调，这里补空壳）。
     *
     * 失败抛 SshException，前缀 OTA_ARG / OTA_NET / OTA_HASH / OTA_IO。
     */
    suspend fun otaDownload(
        apkUrl: String,
        sha256: String,
        destDir: String,
        onProgress: ((received: Long, total: Long) -> Unit)? = null,
    ): String {
        val cb = object : OtaProgressCallback {
            override fun onProgress(received: ULong, total: ULong) {
                val sink = onProgress ?: return
                try {
                    sink(received.toLong(), total.toLong())
                } catch (t: Throwable) {
                    // 回调异常绝不能穿回 Rust（会打断下载 goroutine 语义）
                    android.util.Log.w(TAG, "ota progress callback threw: ${t.message}")
                }
            }
        }
        return rustOtaDownload(apkUrl.trim(), sha256.trim(), destDir, cb)
    }

    // ---------------- 统一 mobile 清单 OTA（§2.1；旧 otaCheck/otaDownload 保持给旧流程） ----------------

    /** 日志脱敏：去掉 userinfo/query/fragment，只保留 scheme://host[:port]/path，限长 120 */
    private fun redactOtaUrl(raw: String): String {
        val noQuery = raw.substringBefore('?').substringBefore('#')
        val schemeEnd = noQuery.indexOf("://")
        if (schemeEnd < 0) return noQuery.take(120)
        val scheme = noQuery.substring(0, schemeEnd + 3)
        val rest = noQuery.substring(schemeEnd + 3)
        val slash = rest.indexOf('/')
        val authority = if (slash >= 0) rest.substring(0, slash) else rest
        val path = if (slash >= 0) rest.substring(slash) else ""
        val hostPort = if (authority.contains('@')) authority.substringAfterLast('@') else authority
        return (scheme + hostPort + path).take(120)
    }

    /**
     * 统一 mobile 清单检查（`easymobile-ota-v1` + 分离 `.sig` 原始字节验签；参数与返回 JSON 语义见
     * crates/easyssh-android/src/lib.rs::ota_check_mobile 与 ota.rs::check_mobile）。
     *
     * [installId] 仅用于灰度分桶，**不写入日志、不回传**；[channel] 取 stable/beta；
     * [supportedAbisCsv] 按偏好顺序逗号分隔；[minSdk] 转 UInt 传给 Rust（u32）。
     * 失败抛 SshException，前缀 OTA_ARG / OTA_PUBKEY / OTA_NET / OTA_FORMAT / OTA_SIG / OTA_VERSION。
     */
    suspend fun otaCheckMobile(
        manifestUrl: String,
        currentVersion: String,
        currentVersionCode: Long,
        installId: String,
        channel: String,
        supportedAbisCsv: String,
        minSdk: Int,
    ): String {
        val url = manifestUrl.trim()
        android.util.Log.i(
            TAG,
            "otaCheckMobile url=${redactOtaUrl(url)} cur=$currentVersion/$currentVersionCode channel=$channel",
        )
        return rustOtaCheckMobile(
            url,
            currentVersion,
            currentVersionCode,
            installId,
            channel,
            supportedAbisCsv,
            minSdk.toUInt(),
        )
    }

    /**
     * 统一 mobile 下载：在旧下载流程上强制校验清单 `size`（Content-Length/实际字节/最终文件长度
     * 必须等于 [size]；不匹配删除临时与最终文件并返回 `OTA_HASH|`）。
     *
     * - [size] <= 0 视为非法参数，直接抛 `IllegalArgumentException("OTA_ARG|...")`
     *   （与 Rust 侧 `OTA_ARG|` 错误前缀同型，调用方按 OtaError 分类即可，不进入下载）。
     * - [onProgress] 与旧 [otaDownload] 同型：在 Rust 线程回调、异常吞掉不穿回 Rust。
     * Rust 侧失败抛 SshException，前缀 OTA_ARG / OTA_NET / OTA_HASH / OTA_IO。
     */
    suspend fun otaDownloadMobile(
        apkUrl: String,
        sha256: String,
        size: Long,
        destDir: String,
        onProgress: ((Long, Long) -> Unit)? = null,
    ): String {
        if (size <= 0L) throw IllegalArgumentException("OTA_ARG|更新包大小非法: $size")
        val cb = object : OtaProgressCallback {
            override fun onProgress(received: ULong, total: ULong) {
                val sink = onProgress ?: return
                try {
                    sink(received.toLong(), total.toLong())
                } catch (t: Throwable) {
                    // 回调异常绝不能穿回 Rust（会打断下载 goroutine 语义）
                    android.util.Log.w(TAG, "ota mobile progress callback threw: ${t.message}")
                }
            }
        }
        return rustOtaDownloadMobile(apkUrl.trim(), sha256.trim(), size, destDir, cb)
    }

    // ---------------- 2.3 网关隧道 ----------------

    /**
     * 网关模式：登录（长期 token → 600s JWT）→ WSS /tunnel/<resourceId> → 本地回环端口。
     * 返回 localPort 后以 [connect]("127.0.0.1", localPort, ...) 接入；凭据在 SSH 阶段消费。
     * 失败抛 SshException，message 按 GW_ARG/GW_TIMEOUT/GW_UNREACHABLE/GW_AUTH_DENIED/
     * GW_OTP_REQUIRED/GW_RESOURCE/GW_BACKEND/GW_TLS 前缀分类。
     */
    suspend fun connectViaGateway(
        gatewayBase: String,
        longToken: String,
        resourceId: String,
        sshUser: String,
        sshPassword: String?,
        sshKey: String? = null,
        timeoutMs: Int = 20000,
    ): GatewayTunnel = sshConnectViaGateway(
        gatewayBase = gatewayBase,
        longToken = longToken,
        resourceId = resourceId,
        sshUser = sshUser,
        sshPassword = sshPassword,
        timeoutMs = timeoutMs.toUInt(),
        sshKey = sshKey,
    )

    // ---------------- W1 known_hosts ----------------

    /** 最近一次握手采集的 host key 指纹（"SHA256:xxxx"）；无记录返回 null */
    fun lastHostFingerprint(): String? = sshLastHostFingerprint()

    /** 连接前探活：TCP + 读 SSH-2.0 横幅。"OK|SSH-2.0-xxx" / "ERR|原因" */
    fun probe(host: String, port: Int): String {
        val r = sshProbe(host, port.toUInt())
        android.util.Log.i(TAG, "probe $host:$port -> ${r.take(60)}")
        return r
    }

    /** 完整握手（版本交换+KEX，不认证），链路自检用 */
    suspend fun handshake(host: String, port: Int): String = sshHandshake(host, port.toUInt())
}
