package cn.easyssh.app.bridge

import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.os.SystemClock
import android.util.Log
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import cn.easyssh.app.ui.AuthMode
import cn.easyssh.app.ui.ConnectionTester
import cn.easyssh.app.ui.FileEntry
import cn.easyssh.app.ui.ForwardStore
import cn.easyssh.app.ui.HostStatus
import cn.easyssh.app.ui.HostStore
import cn.easyssh.app.ui.KnockResult
import cn.easyssh.app.ui.KnockStore
import cn.easyssh.app.ui.KnockTarget
import cn.easyssh.app.ui.KnownHostEntry
import cn.easyssh.app.ui.KnownHostStore
import cn.easyssh.app.ui.LocaleController
import cn.easyssh.app.ui.PinVerifier
import cn.easyssh.app.ui.MacroSequence
import cn.easyssh.app.ui.MacroStep
import cn.easyssh.app.ui.MacroStepType
import cn.easyssh.app.ui.MacroStore
import cn.easyssh.app.ui.PortForwardRule
import cn.easyssh.app.ui.QuickCommand
import cn.easyssh.app.ui.QuickCmdStore
import cn.easyssh.app.ui.SettingsStore
import cn.easyssh.app.ui.SshHost
import cn.easyssh.app.ui.TestResult
import cn.easyssh.app.ui.TransferDirection
import cn.easyssh.app.ui.TransferState
import cn.easyssh.app.ui.TransferStore
import cn.easyssh.app.ui.TransferTask
import uniffi.easyssh_android.masterpwChange as rustMasterpwChange
import uniffi.easyssh_android.masterpwExportDek as rustMasterpwExportDek
import uniffi.easyssh_android.masterpwImport as rustMasterpwImport
import uniffi.easyssh_android.masterpwInit as rustMasterpwInit
import uniffi.easyssh_android.masterpwIsUnlocked as rustMasterpwIsUnlocked
import uniffi.easyssh_android.masterpwLock as rustMasterpwLock
import uniffi.easyssh_android.masterpwUnlock as rustMasterpwUnlock
import uniffi.easyssh_android.masterpwUnlockWith as rustMasterpwUnlockWith
import uniffi.easyssh_android.masterpwWrapWith as rustMasterpwWrapWith
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.UUID

/**
 * 接线阶段真实数据面（ad-int）：
 * - SecurePrefs：EncryptedSharedPreferences 统一入口（主机凭据/known_hosts/SPA 密钥/
 *   生成私钥/WebDAV 口令），key 命名与 DataStoreSettings snake_case 语义一致；
 * - EncryptedHostStore / EncryptedKnownHostStore：加密 JSON 数组持久化；
 * - QuickCmd/Macro/Forward/Knock 四 store：SharedPreferences JSON 数组持久化
 *   （quick_cmds / macros / forward_rules / knock_targets）；
 * - PersistentKnockStore.knock → SshBridge.knockFire（libfko SPA 真实发包）；
 * - SshProbeConnectionTester → SshBridge.sshProbe；
 * - RustSftpBridge → SshBridge.registry 会话句柄 + sftpLs/Upload/Download/Mkdir/
 *   Rename/Remove/Stat/DownloadDir；本地面板 filesDir + Download；
 * - SecretKeyVault：keyGenerate 产物私钥落 EncryptedSharedPreferences。
 */

/* ============================ 加密存储入口 ============================ */

/** EncryptedSharedPreferences 统一入口（keyStore 异常时降级普通 prefs，保证可用性） */
object SecurePrefs {
    private const val TAG = "EasySSHSecure"
    private const val FILE = "easyssh_secure"

    fun create(context: Context): SharedPreferences = try {
        val master = MasterKey.Builder(context)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            context,
            FILE,
            master,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
        )
    } catch (e: Exception) {
        // 设备 Keystore 损坏等场景：降级普通 prefs（功能不中断，logcat 可查）
        Log.e(TAG, "EncryptedSharedPreferences create failed, fallback plain", e)
        context.getSharedPreferences("${FILE}_fallback", Context.MODE_PRIVATE)
    }
}

/** 生成私钥保管（EncryptedSharedPreferences；keygen.<id>.* 命名） */
class SecretKeyVault(private val prefs: SharedPreferences) {
    data class KeyMeta(
        val id: String,
        val algo: String,
        val bits: Int,
        val fingerprint: String,
        val pubLine: String,
    )

    fun save(id: String, algo: String, bits: Int, pem: String, pubLine: String, fingerprint: String) {
        prefs.edit()
            .putString("keygen.$id.algo", algo)
            .putInt("keygen.$id.bits", bits)
            .putString("keygen.$id.pem", pem)
            .putString("keygen.$id.pub", pubLine)
            .putString("keygen.$id.fp", fingerprint)
            .putString("keygen.ids", (prefs.getString("keygen.ids", null)?.let { "$it,$id" } ?: id))
            .apply()
    }

    fun list(): List<KeyMeta> {
        val ids = prefs.getString("keygen.ids", null)?.split(',')?.filter { it.isNotBlank() } ?: emptyList()
        return ids.mapNotNull { id ->
            val algo = prefs.getString("keygen.$id.algo", null) ?: return@mapNotNull null
            KeyMeta(
                id, algo, prefs.getInt("keygen.$id.bits", 0),
                prefs.getString("keygen.$id.fp", "").orEmpty(),
                prefs.getString("keygen.$id.pub", "").orEmpty(),
            )
        }
    }

    fun pem(id: String): String? = prefs.getString("keygen.$id.pem", null)

    fun delete(id: String) {
        prefs.edit()
            .remove("keygen.$id.algo").remove("keygen.$id.bits")
            .remove("keygen.$id.pem").remove("keygen.$id.pub").remove("keygen.$id.fp")
            .putString("keygen.ids", prefs.getString("keygen.ids", null)
                ?.split(',')?.filter { it.isNotBlank() && it != id }?.joinToString(","))
            .apply()
    }

    /** WebDAV 口令（webdav_pass_ref 语义：口令只存加密层；push/pull 时一次读取） */
    fun webdavPass(): String = prefs.getString("webdav.pass", "").orEmpty()

    fun setWebdavPass(pass: String) {
        prefs.edit().putString("webdav.pass", pass).apply()
    }
}

/**
 * 启动锁 PIN 通道（rev-review B2 修复 + C-02 主密码体系接线）。
 *
 * C-02（docs/mobile-spec-compliance-audit.md，方案 §2/§7-E3）：「启动锁底层即 Windows 主密码体系
 * （同一口令派生）」。本类把 PIN 从独立 6 位 SHA-256 摘要升级为**同一 DEK 再包一层**：
 *
 * - 主密码 → Rust `masterpwInit(pw)` = Argon2id(m=64MiB,t=3,p=1) 包裹 32B DEK，
 *   产出 `wrap:v3:<salt>:<iv>:<tag>:<ct>`（与桌面 `config.key` / `.esshbak` 逐字节同格式）；
 * - PIN → `masterpwWrapWith(pin)` = **同一个 DEK** 再用 PIN 包一层 → `lock.pin.wrap`；
 * - 生物识别 → 设备密钥库保护的 DEK 副本（`masterpw.dek`，EncryptedSharedPreferences，base64）
 *   → `masterpwImport` 注回进程缓存，使 PIN wrap 可用；
 * - 旧 `lock.pin`（SHA-256 摘要）**保留不删**作为迁移前兼容：校验成功后若进程已解锁 DEK
 *   则就地升级为 `lock.pin.wrap` 并删除旧摘要（用户无感），未解锁则保持旧路径。
 *
 * 存储分工（关键）：
 * - [plainPrefs] 普通 SharedPreferences：`masterpw.wrap`（本身就是 Argon2id 密文，落明文 prefs 安全）；
 * - [prefs] EncryptedSharedPreferences：`lock.pin`（旧 SHA-256）/ `lock.pin.wrap` / `masterpw.dek`。
 */
class SecurePinVerifier(
    private val prefs: SharedPreferences,
    private val plainPrefs: SharedPreferences = prefs,
) : PinVerifier {

    companion object {
        private const val TAG = "EasySSHPin"

        /** 主密码 Argon2id 包裹串（`wrap:v3:...`），普通 prefs */
        const val KEY_MASTERPW_WRAP = "masterpw.wrap"

        /** DEK base64（生物识别路径取用），**必须** EncryptedSharedPreferences */
        const val KEY_MASTERPW_DEK = "masterpw.dek"

        /** PIN 包裹串（同一 DEK 再包一层） */
        const val KEY_PIN_WRAP = "lock.pin.wrap"

        /** 旧独立 PIN 摘要（SHA-256 十六进制），迁移后删除 */
        const val KEY_PIN_SHA = "lock.pin"
    }

    private fun sha256(s: String): String =
        java.security.MessageDigest.getInstance("SHA-256")
            .digest(s.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }

    override fun isLockEnabled(): Boolean = prefs.getBoolean("lock.enabled", false)

    /* ------------------------- PIN 校验 / 迁移 ------------------------- */

    /**
     * PIN 校验（C-02）：
     * 1. `lock.pin.wrap` 存在 → `masterpwUnlockWith(wrap, pin)`（解出同一 DEK）；
     * 2. 否则走旧 SHA-256 比对，成功后**自动迁移**：
     *    - 进程已解锁 DEK → `masterpwWrapWith(pin)` 写 `lock.pin.wrap` 并删旧 `lock.pin`；
     *    - 未解锁 → 保持旧路径（等下次生物识别/主密码解锁后再迁移）。
     */
    override fun verifyPin(pin: String): Boolean {
        val pinWrap = prefs.getString(KEY_PIN_WRAP, null)
        if (!pinWrap.isNullOrEmpty()) {
            val ok = try {
                rustMasterpwUnlockWith(pinWrap, pin)
            } catch (t: Throwable) {
                // 口令错误 Rust 侧返回 false；仅结构性错误会抛（wrap 串损坏等）
                Log.w(TAG, "verifyPin(masterpw wrap) threw: ${t.message}")
                false
            }
            if (ok) {
                persistDek()
                return true
            }
            return false
        }
        val legacy = prefs.getString(KEY_PIN_SHA, null) ?: return false
        if (legacy != sha256(pin)) return false
        migrateLegacyPin(pin)
        return true
    }

    /** 旧 SHA-256 校验成功后升级（进程已解锁 DEK 才会真正落 wrap） */
    private fun migrateLegacyPin(pin: String) {
        if (!isMasterpwUnlocked()) {
            Log.i(TAG, "legacy PIN ok, DEK locked → keep SHA-256 path (migrate on next unlock)")
            return
        }
        try {
            val wrap = rustMasterpwWrapWith(pin)
            prefs.edit().putString(KEY_PIN_WRAP, wrap).remove(KEY_PIN_SHA).apply()
            Log.i(TAG, "legacy PIN migrated to masterpw wrap (lock.pin removed)")
        } catch (t: Throwable) {
            Log.w(TAG, "legacy PIN migration failed, keep SHA-256: ${t.message}")
        }
    }

    fun hasPin(): Boolean =
        !prefs.getString(KEY_PIN_WRAP, null).isNullOrEmpty() ||
            !prefs.getString(KEY_PIN_SHA, null).isNullOrEmpty()

    /**
     * 设置/更新 PIN：**始终**写旧 SHA-256（迁移前兼容），
     * 若已有 `masterpw.wrap` 且进程已解锁 DEK → 同时写 `lock.pin.wrap`（同一 DEK 包裹）。
     */
    fun setPin(pin: String) {
        var e = prefs.edit()
            .putString(KEY_PIN_SHA, sha256(pin))
            .putBoolean("lock.enabled", true)
        if (hasMasterpw() && isMasterpwUnlocked()) {
            try {
                e = e.putString(KEY_PIN_WRAP, rustMasterpwWrapWith(pin))
            } catch (t: Throwable) {
                Log.w(TAG, "setPin wrap failed (keep SHA-256 only): ${t.message}")
            }
        }
        e.apply()
    }

    /* ------------------------- 主密码体系（C-02） ------------------------- */

    /** 是否已设置主密码（`masterpw.wrap` 存在） */
    fun hasMasterpw(): Boolean =
        !plainPrefs.getString(KEY_MASTERPW_WRAP, null).isNullOrEmpty()

    /** 主密码包裹串（修改主密码时作为 oldWrap 传入） */
    fun masterpwWrap(): String? = plainPrefs.getString(KEY_MASTERPW_WRAP, null)

    /** 进程内 DEK 是否已解锁（PIN wrap / 生物识别导入都依赖它） */
    fun isMasterpwUnlocked(): Boolean = try {
        rustMasterpwIsUnlocked()
    } catch (t: Throwable) {
        false
    }

    /**
     * 首次设置主密码：`masterpwInit(pw)` → `wrap:v3:...` 落普通 prefs，
     * 同时 `masterpwExportDek()` 把 DEK base64 存 EncryptedSharedPreferences（生物识别路径取用）。
     * @return true=成功
     */
    fun setMasterpw(pw: String): Boolean = try {
        val wrap = rustMasterpwInit(pw)
        plainPrefs.edit().putString(KEY_MASTERPW_WRAP, wrap).apply()
        persistDek()
        true
    } catch (t: Throwable) {
        Log.e(TAG, "setMasterpw failed: ${t.message}", t)
        false
    }

    /** 修改主密码：旧口令解出 DEK → 新口令重包 → 覆盖 `masterpw.wrap` */
    fun changeMasterpw(oldPw: String, newPw: String): Boolean {
        val oldWrap = masterpwWrap() ?: return false
        return try {
            val wrap = rustMasterpwChange(oldWrap, oldPw, newPw)
            plainPrefs.edit().putString(KEY_MASTERPW_WRAP, wrap).apply()
            persistDek()
            true
        } catch (t: Throwable) {
            Log.w(TAG, "changeMasterpw failed: ${t.message}")
            false
        }
    }

    /** 主密码解锁：成功则把 DEK 副本落加密 prefs（供生物识别/后续 PIN wrap 迁移） */
    fun unlockMasterpw(pw: String): Boolean {
        val wrap = masterpwWrap() ?: return false
        val ok = try {
            rustMasterpwUnlock(wrap, pw)
        } catch (t: Throwable) {
            Log.w(TAG, "unlockMasterpw threw: ${t.message}")
            false
        }
        if (ok) persistDek()
        return ok
    }

    /** 立即锁定：清空进程内 DEK（加密 prefs 的 DEK 副本保留，供生物识别解封） */
    fun lockMasterpw() {
        try {
            rustMasterpwLock()
        } catch (t: Throwable) {
            Log.w(TAG, "lockMasterpw threw: ${t.message}")
        }
    }

    /**
     * 生物识别成功路径：从 EncryptedSharedPreferences 取 `masterpw.dek`（base64）→ `masterpwImport`，
     * 使后续 PIN wrap 可用（同一 DEK）。@return true=导入成功
     */
    fun importDekFromVault(): Boolean {
        val dek = prefs.getString(KEY_MASTERPW_DEK, null)
        if (dek.isNullOrEmpty()) return false
        return try {
            rustMasterpwImport(dek)
        } catch (t: Throwable) {
            Log.w(TAG, "importDekFromVault failed: ${t.message}")
            false
        }
    }

    /** 导出当前进程 DEK 到加密 prefs（仅在已解锁时有效） */
    private fun persistDek() {
        if (!isMasterpwUnlocked()) return
        try {
            val dek = rustMasterpwExportDek(null)
            prefs.edit().putString(KEY_MASTERPW_DEK, dek).apply()
        } catch (t: Throwable) {
            Log.w(TAG, "persistDek failed: ${t.message}")
        }
    }
}

/* ============================ 持久化 store ============================ */

/** 主机仓储：全模型（含 secretRef 凭据）JSON 进 EncryptedSharedPreferences（hosts key） */
class EncryptedHostStore(private val prefs: SharedPreferences) : HostStore {
    private val _hosts = MutableStateFlow(read())
    override val hosts: StateFlow<List<SshHost>> = _hosts.asStateFlow()

    private fun read(): List<SshHost> = try {
        val arr = JSONArray(prefs.getString("hosts", "[]") ?: "[]")
        (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            SshHost(
                id = o.optString("id"), name = o.optString("name"),
                host = o.optString("host"), port = o.optInt("port", 22),
                username = o.optString("username", "root"),
                comment = o.optString("comment"),
                labelColorIndex = o.optInt("labelColorIndex", -1),
                groupName = o.optString("groupName"),
                authMode = AuthMode.entries.firstOrNull { it.name == o.optString("authMode") } ?: AuthMode.PASSWORD,
                secretRef = o.optString("secretRef"),
                autoKnock = o.optBoolean("autoKnock"),
                encoding = o.optString("encoding", "UTF-8"),
                startupCommand = o.optString("startupCommand"),
                keepaliveSec = o.optInt("keepaliveSec", 30),
                gatewayMode = o.optBoolean("gatewayMode"),
                gatewayResourceId = o.optString("gatewayResourceId"),
                latencyMs = if (o.isNull("latencyMs")) null else o.optInt("latencyMs"),
                status = HostStatus.entries.firstOrNull { it.name == o.optString("status") } ?: HostStatus.OFFLINE,
                updatedAt = o.optLong("updatedAt", 0),
            )
        }
    } catch (e: Exception) {
        Log.e("EasySSHStore", "hosts read failed", e)
        emptyList()
    }

    private fun persist(list: List<SshHost>) {
        val arr = JSONArray()
        for (h in list) arr.put(JSONObject().apply {
            put("id", h.id); put("name", h.name); put("host", h.host); put("port", h.port)
            put("username", h.username); put("comment", h.comment)
            put("labelColorIndex", h.labelColorIndex); put("groupName", h.groupName)
            put("authMode", h.authMode.name); put("secretRef", h.secretRef)
            put("autoKnock", h.autoKnock); put("encoding", h.encoding)
            put("startupCommand", h.startupCommand); put("keepaliveSec", h.keepaliveSec)
            put("gatewayMode", h.gatewayMode); put("gatewayResourceId", h.gatewayResourceId)
            put("latencyMs", h.latencyMs ?: JSONObject.NULL); put("status", h.status.name)
            put("updatedAt", h.updatedAt)
        })
        prefs.edit().putString("hosts", arr.toString()).apply()
    }

    override suspend fun upsert(host: SshHost) {
        val list = _hosts.value.toMutableList()
        val now = System.currentTimeMillis()
        // C-03：mtime 只在「非易变字段」变化时刷新（延迟/在线状态更新不算修改），
        // 否则每次测活都会把本地改成「比远端新」，造成 WebDAV 假冲突。
        fun meaningful(h: SshHost) =
            h.copy(latencyMs = null, status = HostStatus.OFFLINE, updatedAt = 0)
        // 拉取合并带进来的远端 mtime（>0）原样保留；本地保存则打当前时间
        fun stamp(next: SshHost, old: SshHost?): SshHost {
            if (next.updatedAt > 0) return next
            val changed = old == null || meaningful(old) != meaningful(next)
            return next.copy(updatedAt = if (changed) now else (old?.updatedAt ?: now))
        }
        val idx = list.indexOfFirst { it.id == host.id }
        if (idx >= 0) {
            list[idx] = stamp(host, list[idx])
        } else {
            // 语义去重：同 name+host+port+username 视为同一主机，更新既有条目（保留原 id），
            // 防止"新建连接"入口反复保存产生重复卡片（真机 ssh-lab 双条目缺陷）
            val dup = list.indexOfFirst {
                it.name == host.name && it.host == host.host &&
                    it.port == host.port && it.username == host.username
            }
            if (dup >= 0) {
                Log.i("EasySSHStore", "host dedup: update existing ${list[dup].id} for ${host.host}:${host.port}")
                list[dup] = stamp(host.copy(id = list[dup].id), list[dup])
            } else {
                list.add(stamp(host, null))
            }
        }
        _hosts.value = list
        persist(list)
    }

    override suspend fun delete(id: String) {
        _hosts.value = _hosts.value.filterNot { it.id == id }.also { persist(it) }
    }

    override suspend fun clone(id: String): String? {
        val src = _hosts.value.firstOrNull { it.id == id } ?: return null
        val newId = UUID.randomUUID().toString()
        val copy = src.copy(id = newId, name = src.name + "-copy")
        upsert(copy)
        return newId
    }

    /** 归属地查询（E6 OSINT 面）：接线阶段返回 null（UI 显示本地） */
    override suspend fun queryLocation(id: String): String? = null

    /** 批量测活：TCP + SSH 横幅耗时（SshBridge.sshProbe） */
    override suspend fun pingAll(): Map<String, Int?> =
        _hosts.value.associate { it.id to ping(it.id) }

    override suspend fun ping(id: String): Int? {
        val h = _hosts.value.firstOrNull { it.id == id } ?: return null
        return withContext(Dispatchers.IO) {
            val t0 = SystemClock.elapsedRealtime()
            val r = try { SshBridge.probe(h.host, h.port) } catch (e: Exception) { "ERR|${e.message}" }
            if (r.startsWith("OK|")) (SystemClock.elapsedRealtime() - t0).toInt() else null
        }
    }
}

/** known_hosts：host:port → SHA256 指纹（EncryptedSharedPreferences，known_hosts key） */
class EncryptedKnownHostStore(private val prefs: SharedPreferences) : KnownHostStore {
    private val _entries = MutableStateFlow(read())
    override val entries: StateFlow<List<KnownHostEntry>> = _entries.asStateFlow()

    private fun read(): List<KnownHostEntry> = try {
        val arr = JSONArray(prefs.getString("known_hosts", "[]") ?: "[]")
        (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            KnownHostEntry(
                id = o.optString("id"), host = o.optString("host"),
                fingerprintSha256 = o.optString("fingerprintSha256"),
                addedAtMs = o.optLong("addedAtMs"),
            )
        }
    } catch (e: Exception) {
        emptyList()
    }

    private fun persist(list: List<KnownHostEntry>) {
        val arr = JSONArray()
        for (e in list) arr.put(JSONObject().apply {
            put("id", e.id); put("host", e.host)
            put("fingerprintSha256", e.fingerprintSha256); put("addedAtMs", e.addedAtMs)
        })
        prefs.edit().putString("known_hosts", arr.toString()).apply()
    }

    override suspend fun accept(host: String, fingerprintSha256: String) {
        val rest = _entries.value.filterNot { it.host == host }
        val entry = KnownHostEntry(
            UUID.randomUUID().toString(), host, fingerprintSha256, System.currentTimeMillis(),
        )
        _entries.value = rest + entry
        persist(_entries.value)
    }

    override suspend fun remove(id: String) {
        _entries.value = _entries.value.filterNot { it.id == id }.also { persist(it) }
    }

    override suspend fun hasFingerprint(host: String, fingerprintSha256: String): Boolean =
        _entries.value.any { it.host == host && it.fingerprintSha256 == fingerprintSha256 }
}

/** SharedPreferences JSON 数组持久化基类（quick_cmds / macros / forward_rules / knock_targets；
 *  public：public store 子类不能继承 internal/private 超类型（Kotlin 可见性规则）） */
abstract class JsonPrefsStore {
    protected abstract fun key(): String

    protected fun readArray(prefs: SharedPreferences): JSONArray = try {
        JSONArray(prefs.getString(key(), "[]") ?: "[]")
    } catch (e: Exception) {
        JSONArray()
    }

    protected fun writeArray(prefs: SharedPreferences, arr: JSONArray) {
        prefs.edit().putString(key(), arr.toString()).apply()
    }
}

/**
 * 默认快捷命令种子（与 Windows 端 ui/js/state.js DEFAULT_QUICK_CMDS 一致，11 条）。
 * 播种语义：仅当存储中 quick_cmds 从未写入过（key 不存在）时播种；
 * 用户显式清空（空数组已落盘）或自定义后完全尊重用户数据。
 */
private val DEFAULT_QUICK_CMDS: List<QuickCommand> = listOf(
    QuickCommand("qc-1", "系统信息", "uname -a && cat /etc/os-release 2>/dev/null | head -2", 0),
    QuickCommand("qc-2", "磁盘占用", "df -h", 1),
    QuickCommand("qc-3", "内存使用", "free -h", 2),
    QuickCommand("qc-4", "负载/运行时长", "uptime", 3),
    QuickCommand("qc-5", "监听端口", "ss -tlnp", 4),
    QuickCommand("qc-6", "耗资源进程", "ps aux --sort=-%cpu | head -11", 5),
    QuickCommand("qc-7", "TOP 监控", "top", 6),
    QuickCommand("qc-8", "最近登录", "last -n 10", 7),
    QuickCommand("qc-9", "网络连通", "ping -c 4 223.5.5.5", 8),
    QuickCommand("qc-10", "重启 sshd", "systemctl restart sshd", 9),
    QuickCommand("qc-11", "清屏", "clear", 10),
)

class SharedJsonQuickCmdStore(private val prefs: SharedPreferences) : JsonPrefsStore(), QuickCmdStore {
    private val _commands: MutableStateFlow<List<QuickCommand>>

    init {
        // 播种：key 从未写入过 → 写入 Windows 同款 11 条默认；已存在（含用户显式清空的空数组）→ 不动
        if (!prefs.contains("quick_cmds")) {
            val arr = JSONArray()
            for (c in DEFAULT_QUICK_CMDS) arr.put(JSONObject().apply {
                put("id", c.id); put("label", c.label); put("command", c.command); put("order", c.order)
            })
            writeArray(prefs, arr)
            _commands = MutableStateFlow(DEFAULT_QUICK_CMDS)
        } else {
            _commands = MutableStateFlow(read())
        }
    }

    override val commands: StateFlow<List<QuickCommand>> = _commands.asStateFlow()

    override fun key() = "quick_cmds"

    private fun read(): List<QuickCommand> {
        val arr = readArray(prefs)
        return (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            QuickCommand(o.optString("id"), o.optString("label"), o.optString("command"), o.optInt("order"))
        }
    }

    private fun persist(list: List<QuickCommand>) {
        val arr = JSONArray()
        for (c in list) arr.put(JSONObject().apply {
            put("id", c.id); put("label", c.label); put("command", c.command); put("order", c.order)
        })
        writeArray(prefs, arr)
    }

    override suspend fun upsert(cmd: QuickCommand) {
        val list = _commands.value.toMutableList()
        val idx = list.indexOfFirst { it.id == cmd.id }
        if (idx >= 0) list[idx] = cmd else list.add(cmd)
        _commands.value = list.sortedBy { it.order }.also { persist(it) }
    }

    override suspend fun delete(id: String) {
        _commands.value = _commands.value.filterNot { it.id == id }.also { persist(it) }
    }
}

class SharedJsonMacroStore(private val prefs: SharedPreferences) : JsonPrefsStore(), MacroStore {
    private val _macros = MutableStateFlow(read())
    override val macros: StateFlow<List<MacroSequence>> = _macros.asStateFlow()

    override fun key() = "macros"

    private fun read(): List<MacroSequence> {
        val arr = readArray(prefs)
        return (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            val steps = o.optJSONArray("steps")?.let { sa ->
                (0 until sa.length()).map { j ->
                    val so = sa.getJSONObject(j)
                    MacroStep(
                        type = MacroStepType.entries.firstOrNull { it.name == so.optString("type") }
                            ?: MacroStepType.SEND,
                        payload = so.optString("payload"),
                        waitMs = so.optLong("waitMs"),
                    )
                }
            }.orEmpty()
            MacroSequence(o.optString("id"), o.optString("name"), steps)
        }
    }

    private fun persist(list: List<MacroSequence>) {
        val arr = JSONArray()
        for (m in list) arr.put(JSONObject().apply {
            put("id", m.id); put("name", m.name)
            put("steps", JSONArray().apply {
                for (s in m.steps) put(JSONObject().apply {
                    put("type", s.type.name); put("payload", s.payload); put("waitMs", s.waitMs)
                })
            })
        })
        writeArray(prefs, arr)
    }

    override suspend fun upsert(macro: MacroSequence) {
        val list = _macros.value.toMutableList()
        val idx = list.indexOfFirst { it.id == macro.id }
        if (idx >= 0) list[idx] = macro else list.add(macro)
        _macros.value = list
        persist(list)
    }

    override suspend fun delete(id: String) {
        _macros.value = _macros.value.filterNot { it.id == id }.also { persist(it) }
    }
}

class SharedJsonForwardStore(private val prefs: SharedPreferences) : JsonPrefsStore(), ForwardStore {
    private val _rules = MutableStateFlow(read())
    override val rules: StateFlow<List<PortForwardRule>> = _rules.asStateFlow()

    override fun key() = "forward_rules"

    private fun read(): List<PortForwardRule> {
        val arr = readArray(prefs)
        return (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            PortForwardRule(
                o.optString("id"), o.optString("name"),
                o.optInt("localPort"), o.optString("targetHost"), o.optInt("targetPort"),
                o.optBoolean("enabled"),
            )
        }
    }

    private fun persist(list: List<PortForwardRule>) {
        val arr = JSONArray()
        for (r in list) arr.put(JSONObject().apply {
            put("id", r.id); put("name", r.name); put("localPort", r.localPort)
            put("targetHost", r.targetHost); put("targetPort", r.targetPort); put("enabled", r.enabled)
        })
        writeArray(prefs, arr)
    }

    override suspend fun upsert(rule: PortForwardRule) {
        val list = _rules.value.toMutableList()
        val idx = list.indexOfFirst { it.id == rule.id }
        if (idx >= 0) list[idx] = rule else list.add(rule)
        _rules.value = list
        persist(list)
    }

    override suspend fun delete(id: String) {
        _rules.value = _rules.value.filterNot { it.id == id }.also { persist(it) }
    }

    override suspend fun setEnabled(id: String, enabled: Boolean) {
        upsert(_rules.value.firstOrNull { it.id == id }?.copy(enabled = enabled) ?: return)
    }
}

/**
 * 敲门目标仓储 + 真实敲门：targets JSON（knock_targets）持久化；
 * SPA 密钥落 EncryptedSharedPreferences（knock.sec.<id>.*，对齐 harmony securestore）；
 * knock() → SshBridge.knockFire（libfko 原生线格式 SPA / knockd 序列）。
 */
class PersistentKnockStore(
    private val prefs: SharedPreferences,
    private val securePrefs: SharedPreferences,
) : JsonPrefsStore(), KnockStore {
    private val _targets = MutableStateFlow(read())
    override val targets: StateFlow<List<KnockTarget>> = _targets.asStateFlow()

    override fun key() = "knock_targets"

    private fun read(): List<KnockTarget> {
        val arr = readArray(prefs)
        return (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            KnockTarget(
                id = o.optString("id"), name = o.optString("name"),
                host = o.optString("host"), port = o.optInt("port", 62201),
                boundHostId = if (o.isNull("boundHostId")) null else o.optString("boundHostId"),
                kind = o.optString("kind", "spa"),
                sshPort = o.optInt("sshPort", 22),
                sequencePorts = o.optJSONArray("sequencePorts")?.let { sa ->
                    (0 until sa.length()).map { sa.optInt(it) }
                }.orEmpty(),
                protocol = o.optString("protocol", "udp"),
                delayMs = o.optLong("delayMs", 100),
                seqTimeoutSec = o.optLong("seqTimeoutSec", 10),
                openPorts = o.optString("openPorts", "tcp/22"),
                fwTimeoutSec = o.optLong("fwTimeoutSec", 30),
            )
        }
    }

    private fun persist(list: List<KnockTarget>) {
        val arr = JSONArray()
        for (t in list) arr.put(JSONObject().apply {
            put("id", t.id); put("name", t.name); put("host", t.host); put("port", t.port)
            put("boundHostId", t.boundHostId ?: JSONObject.NULL)
            put("kind", t.kind); put("sshPort", t.sshPort)
            put("sequencePorts", JSONArray().apply { t.sequencePorts.forEach { put(it) } })
            put("protocol", t.protocol); put("delayMs", t.delayMs)
            put("seqTimeoutSec", t.seqTimeoutSec); put("openPorts", t.openPorts)
            put("fwTimeoutSec", t.fwTimeoutSec)
        })
        writeArray(prefs, arr)
    }

    override suspend fun upsert(target: KnockTarget) {
        val list = _targets.value.toMutableList()
        val idx = list.indexOfFirst { it.id == target.id }
        if (idx >= 0) list[idx] = target else list.add(target)
        _targets.value = list
        persist(list)
    }

    override suspend fun delete(id: String) {
        _targets.value = _targets.value.filterNot { it.id == id }.also { persist(it) }
        securePrefs.edit().remove("knock.sec.$id.key").remove("knock.sec.$id.hmac").apply()
    }

    override suspend fun setSecret(id: String, key: String, hmacKey: String) {
        securePrefs.edit().putString("knock.sec.$id.key", key).putString("knock.sec.$id.hmac", hmacKey).apply()
    }

    override fun secret(id: String): Pair<String, String> =
        (securePrefs.getString("knock.sec.$id.key", "").orEmpty()) to
            (securePrefs.getString("knock.sec.$id.hmac", "").orEmpty())

    override suspend fun knock(targetId: String): KnockResult {
        val t = _targets.value.firstOrNull { it.id == targetId }
            ?: return KnockResult(false, "knock 目标不存在")
        val (key, hmac) = secret(targetId)
        val cfg = JSONObject().apply {
            put("host", t.host)
            put("sshPort", t.sshPort)
            put("type", t.kind.ifBlank { if (key.isNotEmpty()) "spa" else "sequence" })
            put("spaPort", t.port)
            if (t.kind == "sequence") {
                put("ports", t.sequencePorts.joinToString(","))
                put("protocol", t.protocol)
                put("delayMs", t.delayMs)
                put("seqTimeout", t.seqTimeoutSec)
            }
            if (key.isNotEmpty()) put("key", key)
            if (hmac.isNotEmpty()) put("hmacKey", hmac)
            put("openPorts", t.openPorts.ifBlank { "tcp/22" })
            put("fwTimeout", t.fwTimeoutSec)
        }
        return try {
            val out = SshBridge.knockFire(cfg.toString())
            val j = JSONObject(out)
            KnockResult(
                success = j.optBoolean("ok", false),
                message = "已开通 ${j.optString("host")}:${j.optInt("sshPort")} · " +
                    "${j.optString("kind")} · ${j.optLong("elapsedMs")}ms · 开门窗口 ${j.optLong("windowSec")}s",
            )
        } catch (e: Exception) {
            KnockResult(false, e.message ?: e.toString())
        }
    }
}

/** 连接测试：SshBridge.sshProbe（TCP + SSH-2.0 横幅，10s 超时） */
class SshProbeConnectionTester : ConnectionTester {
    override suspend fun test(host: SshHost): TestResult = withContext(Dispatchers.IO) {
        val t0 = SystemClock.elapsedRealtime()
        val r = try {
            SshBridge.probe(host.host, host.port)
        } catch (e: Exception) {
            "ERR|${e.message ?: e.toString()}"
        }
        val ms = (SystemClock.elapsedRealtime() - t0).toInt()
        if (r.startsWith("OK|")) {
            TestResult(success = true, latencyMs = ms, message = r.removePrefix("OK|"))
        } else {
            TestResult(success = false, message = r.removePrefix("ERR|").ifEmpty { r })
        }
    }
}

/** 语言切换：API 33+ 走系统 LocaleManager 应用级 locales（persisted 由系统托管） */
class RealLocaleController(private val context: Context) : LocaleController {
    override fun setLocale(tag: String) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            try {
                val lm = context.getSystemService(android.app.LocaleManager::class.java) ?: return
                lm.setApplicationLocales(android.os.LocaleList.forLanguageTags(tag))
            } catch (e: Exception) {
                Log.e("EasySSHLocale", "setApplicationLocales failed", e)
            }
        }
        // API < 33：系统无应用级 locale API；DataStore language 已持久化，切语言重启后按设置渲染。
    }
}

/* ============================ C-01 可续传传输队列 ============================ */

/**
 * 传输任务的可重放定义（C-01）：`resume()` 需要凭它原样重跑一次（续传），
 * 因此 [TransferTask] 之外单独保存「会话 + 双端路径」。
 */
data class TransferJobSpec(
    /** 稳定 transferId（= TransferTask.id = Rust `sftp_transfer_cancel` 的键） */
    val id: String,
    val sessionId: String,
    val direction: TransferDirection,
    /** 任务卡片标题（含 ↑/↓ 前缀） */
    val displayName: String,
    /** 下载=远端源文件；上传=远端目标文件 */
    val remotePath: String,
    /** 下载=本地目标文件（绝对）；上传=本地源文件（绝对） */
    val localPath: String,
    /** 完成后刷新的本地面板目录（下载用；上传为 null） */
    val refreshLocalDir: String? = null,
    /** 完成后刷新的远端面板目录（上传用；下载为 null） */
    val refreshRemoteDir: String? = null,
) {
    /** 半成品路径：Rust 下载写 `<local>.part`（上传无本地半成品） */
    val partPath: String?
        get() = if (direction == TransferDirection.DOWNLOAD) "$localPath.part" else null
}

/**
 * 真实传输队列（C-01）：把 `TransferStore` 从内存哑实现升级为**可暂停/续传/取消**的执行队列。
 *
 * 契约（对齐 Rust `sftp_download_resumable` / `sftp_upload_resumable` / `sftp_transfer_cancel`）：
 * - `transferId` 用 [TransferTask.id]，暂停 = `sftpTransferCancel(id)` 置位旗标 → Rust 抛
 *   `SshException.Ssh("TRANSFER_CANCELED: ...")`，`.part` 保留；
 * - 收到该前缀 → 任务置 **PAUSED（非 FAILED）**，续传起点由下次 `resume` 自动按 `.part` 长度 seek；
 * - `onProgress` 节流：**≥300ms 或进度变化 ≥1%** 才 `put`（防 Compose 过度重组）；
 * - `speedBps` 用相邻两次采样差分（Δbytes / Δms），保留一位小数（此处存 B/s 整数，UI 格式化）。
 *
 * 执行器由 [RustSftpBridge] 在构造时注入（[executor]），避免 store ⇄ bridge 构造期循环依赖。
 */
class ResumableTransferStore : TransferStore {

    private companion object {
        const val TAG = "EasySSHTransfer"
        /** 进度节流下限（ms） */
        const val PROGRESS_MIN_INTERVAL_MS = 300L
        /** 进度节流：百分比变化阈值 */
        const val PROGRESS_MIN_DELTA_PCT = 1
    }

    private val _tasks = MutableStateFlow<List<TransferTask>>(emptyList())
    override val tasks: StateFlow<List<TransferTask>> = _tasks.asStateFlow()

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    /** F-09 配套：传输串行闸门（同一 SSH 连接不并发开多条 SFTP 通道） */
    private val runGate = Mutex()
    private val lock = Any()
    private val jobs = HashMap<String, TransferJobSpec>()

    /** 进度采样（节流 + 速度差分） */
    private class Sample {
        var lastPutAt = 0L
        var lastBytes = 0L
        var lastAt = 0L
        var lastPct = -1
    }

    private val samples = HashMap<String, Sample>()

    /** 执行器：由 RustSftpBridge 注入；resume=true 表示按 `.part` 续传 */
    internal var executor: (suspend (TransferJobSpec, Boolean) -> Unit)? = null

    /* ------------------------------ 注册 / 查询 ------------------------------ */

    fun register(spec: TransferJobSpec) {
        synchronized(lock) { jobs[spec.id] = spec }
    }

    fun spec(id: String): TransferJobSpec? = synchronized(lock) { jobs[id] }

    fun task(id: String): TransferTask? = _tasks.value.firstOrNull { it.id == id }

    /* ------------------------------ TransferStore ------------------------------ */

    override suspend fun put(task: TransferTask) {
        val list = _tasks.value.toMutableList()
        val idx = list.indexOfFirst { it.id == task.id }
        if (idx >= 0) list[idx] = task else list.add(0, task)
        _tasks.value = list
    }

    /**
     * 进度回写（Rust 传输线程调用）：节流后 `put`；
     * `total>0` 时按 transferred/total 算真实百分比，速度用相邻采样差分。
     */
    fun onProgress(id: String, transferred: Long, total: Long) {
        val task = task(id) ?: return
        // F-16 修复：resume 后任务先落 QUEUED，旧实现「非 RUNNING 直接 return」会吞掉全部进度，
        // 界面卡在「排队中 · 旧字节 · 0B/s」直到完成的瞬间才跳 100%。改为：终态才忽略，
        // 其余状态（含 QUEUED）一律接管并把状态推进到 RUNNING。
        if (task.state == TransferState.DONE || task.state == TransferState.FAILED ||
            task.state == TransferState.CANCELED || task.state == TransferState.PAUSED
        ) {
            return
        }
        val base = if (task.state == TransferState.QUEUED) task.copy(state = TransferState.RUNNING) else task
        val now = SystemClock.elapsedRealtime()
        val sample = synchronized(lock) { samples.getOrPut(id) { Sample() } }
        val pct = if (total > 0) ((transferred * 100) / total).toInt() else -1

        val firstSample = sample.lastAt == 0L
        val elapsedEnough = now - sample.lastPutAt >= PROGRESS_MIN_INTERVAL_MS
        val pctChanged = pct >= 0 && sample.lastPct >= 0 &&
            kotlin.math.abs(pct - sample.lastPct) >= PROGRESS_MIN_DELTA_PCT
        val done = total > 0 && transferred >= total

        if (!firstSample && !elapsedEnough && !pctChanged && !done) return

        var speed = base.speedBps
        if (!firstSample && now > sample.lastAt) {
            val dBytes = transferred - sample.lastBytes
            val dMs = now - sample.lastAt
            if (dBytes >= 0 && dMs > 0) speed = (dBytes * 1000L) / dMs
        }
        sample.lastPutAt = now
        sample.lastBytes = transferred
        sample.lastAt = now
        if (pct >= 0) sample.lastPct = pct

        val updated = base.copy(
            transferredBytes = transferred,
            totalBytes = if (total > 0) total else base.totalBytes,
            speedBps = speed.coerceAtLeast(0L),
        )
        val list = _tasks.value.toMutableList()
        val idx = list.indexOfFirst { it.id == id }
        if (idx >= 0) list[idx] = updated else list.add(0, updated)
        _tasks.value = list
        // E5/6.4.6：通知栏常驻进度（前台服务由 NotifyCenter 按 RUNNING 数启停）
        try {
            cn.easyssh.app.notify.NotifyCenter.onProgress(
                updated.name, transferred, total, runningCountLocked(),
            )
        } catch (_: Throwable) {
            // 通知失败不影响传输
        }
    }

    /** 当前 RUNNING 任务数（供通知/前台服务判定） */
    private fun runningCountLocked(): Int =
        _tasks.value.count { it.state == TransferState.RUNNING }

    /** 传输成功收尾（DONE，进度拉满） */
    fun complete(id: String, total: Long) {
        val task = task(id) ?: return
        val t = if (total > 0) total else task.transferredBytes
        putSync(task.copy(totalBytes = t, transferredBytes = t, speedBps = 0, state = TransferState.DONE))
        try {
            cn.easyssh.app.notify.NotifyCenter.onState(task.name, TransferState.DONE, runningCountLocked())
        } catch (_: Throwable) {
        }
    }

    /** Rust 抛 TRANSFER_CANCELED → PAUSED（保留 `.part` 可续传，非 FAILED） */
    fun pauseFromRust(id: String) {
        val task = task(id) ?: return
        if (task.state == TransferState.CANCELED) return
        putSync(task.copy(state = TransferState.PAUSED, speedBps = 0))
        Log.i(TAG, "transfer $id paused (TRANSFER_CANCELED, .part kept)")
        try {
            cn.easyssh.app.notify.NotifyCenter.onState(task.name, TransferState.PAUSED, runningCountLocked())
        } catch (_: Throwable) {
        }
    }

    /** 真失败（网络/权限/超上限等） */
    fun fail(id: String) {
        val task = task(id) ?: return
        if (task.state == TransferState.CANCELED || task.state == TransferState.PAUSED) return
        putSync(task.copy(state = TransferState.FAILED, speedBps = 0))
        try {
            cn.easyssh.app.notify.NotifyCenter.onState(task.name, TransferState.FAILED, runningCountLocked())
        } catch (_: Throwable) {
        }
    }

    private fun putSync(task: TransferTask) {
        val list = _tasks.value.toMutableList()
        val idx = list.indexOfFirst { it.id == task.id }
        if (idx >= 0) list[idx] = task else list.add(0, task)
        _tasks.value = list
    }

    /**
     * 暂停：置位 Rust 取消旗标（同步返回），任务转 PAUSED。
     * Rust 侧在途循环下一 chunk 退出并保留 `.part`；此处立即改状态保证 UI 响应。
     */
    override suspend fun pause(id: String) {
        val hit = try {
            SshBridge.sftpTransferCancel(id)
        } catch (t: Throwable) {
            Log.w(TAG, "sftpTransferCancel($id) threw: ${t.message}")
            false
        }
        Log.i(TAG, "pause $id hit=$hit")
        task(id)?.let { putSync(it.copy(state = TransferState.PAUSED, speedBps = 0)) }
    }

    /**
     * 续传：任务置 QUEUED 并立即触发执行（`resume=true`，Rust 按 `.part` 长度 seek）。
     * 会话已断 → 保持 PAUSED（记录日志），避免误报 FAILED。
     */
    override suspend fun resume(id: String) {
        val spec = spec(id) ?: run {
            Log.w(TAG, "resume $id: no job spec (task started before C-01 wiring?)")
            return
        }
        val task = task(id) ?: return
        if (task.state != TransferState.PAUSED && task.state != TransferState.FAILED) return
        synchronized(lock) { samples.remove(id) }
        putSync(task.copy(state = TransferState.QUEUED, speedBps = 0))
        launch(spec, resume = true)
    }

    /**
     * 取消：置位旗标 + 删除 `.part` 半成品 + 移除任务卡片（取消即丢弃，不再占队列）。
     * 上传无本地半成品，远端已写部分保持（远端删除需会话与远端语义确认）。
     */
    override suspend fun cancel(id: String) {
        try {
            SshBridge.sftpTransferCancel(id)
        } catch (t: Throwable) {
            Log.w(TAG, "cancel → sftpTransferCancel($id) threw: ${t.message}")
        }
        val spec = spec(id)
        spec?.partPath?.let { p ->
            withContext(Dispatchers.IO) {
                val f = File(p)
                if (f.exists() && f.delete()) Log.i(TAG, "cancel $id: removed ${f.absolutePath}")
            }
        }
        synchronized(lock) {
            jobs.remove(id)
            samples.remove(id)
        }
        _tasks.value = _tasks.value.filterNot { it.id == id }
        Log.i(TAG, "cancel $id done (spec=${spec != null})")
    }

    /** 后台执行（resume 路径；异常在桥内已归类，这里兜底防协程崩溃） */
    private fun launch(spec: TransferJobSpec, resume: Boolean) {
        val run = executor ?: run {
            Log.w(TAG, "resume ${spec.id}: executor not bound")
            return
        }
        scope.launch {
            try {
                runGate.withLock { run(spec, resume) }
            } catch (t: Throwable) {
                Log.w(TAG, "run ${spec.id} ended: ${t.message}")
            }
        }
    }

    /**
     * F-09 修复：首次下载/上传也转后台执行。
     *
     * 旧实现由 `download()`/`upload()` 在**调用方协程**里直接 `executeTransfer(...)`，
     * 而调用方是 SFTP 页的 `rememberCoroutineScope` —— 一旦导航到「传输队列」页，
     * 该作用域被取消 → `withContext(IO)` 抛 CancellationException → 任务被打成「失败」
     * （真机 3/3 复现：不导航 12s 稳在 18%，打开队列页 6s 后即失败于 21MB）。
     * 现在统一走 store 自带的 `SupervisorJob + Dispatchers.IO`，与页面生命周期解耦。
     */
    fun startInBackground(spec: TransferJobSpec, resume: Boolean) {
        launch(spec, resume)
    }
}

/* ============================ SFTP 真实桥 ============================ */


/** 本地面板根条目（"/" 合成视图：应用私有目录 + 公共 Download） */
private fun localRootEntries(ctx: Context): List<FileEntry> = buildList {
    val filesDir = ctx.filesDir
    add(FileEntry(name = "app-files (${filesDir.absolutePath})", isDir = true))
    val dl = File(ctx.getExternalFilesDir(null)?.parentFile, "Download")
    add(FileEntry(name = "Download (${dl.absolutePath})", isDir = true))
    val ext = ctx.getExternalFilesDir(null)
    if (ext != null) add(FileEntry(name = "app-external (${ext.absolutePath})", isDir = true))
}

/**
 * 解析 "/" 合成条目名里的真实路径。
 *
 * F-13 修复：根条目展示名形如 `app-files (/data/user/0/<pkg>/files)`，点击后 UI 把**整串**
 * 当作目录回传，旧实现原样返回 → `File("app-files (…)")` 不存在 → 面板永远「空目录」。
 * 这里剥掉 `label (path)` 的展示壳，取括号内真实路径。
 */
private fun resolveLocalDir(ctx: Context, dir: String): String {
    if (dir == "/" || dir.isBlank()) return "/"
    val m = Regex("""^[^()]+\(\s*(/[^()]*)\s*\)$""").find(dir.trim())
    if (m != null) return m.groupValues[1]
    return dir
}

/**
 * SftpBridge 真实实现：远端走 SshBridge.registry 会话句柄（TerminalWebBridge 连接后登记），
 * 本地面板 filesDir/Download。
 *
 * C-01：单文件下载/上传改走 `sftpDownloadResumable` / `sftpUploadResumable`
 * （流式 + `.part` 断点续传 + 进度 + `sftpTransferCancel` 暂停），
 * 任务登记进 [ResumableTransferStore]（stable transferId = TransferTask.id）。
 * 整目录下载 `downloadDir` 仍走旧 `sftpDownloadDir`（不分块不续传，语义未变）。
 */
class RustSftpBridge(
    private val context: Context,
    private val transferStore: ResumableTransferStore,
) : cn.easyssh.app.ui.SftpBridge {

    init {
        // 注入执行器：store.resume() → 本类重跑（resume=true 自动按 .part 续传）
        transferStore.executor = { spec, doResume -> executeTransfer(spec, doResume) }
    }

    private val localFlows = mutableMapOf<String, MutableStateFlow<List<FileEntry>>>()
    private val remoteFlows = mutableMapOf<String, MutableStateFlow<List<FileEntry>>>()
    private val lock = Any()

    private fun handle(sessionId: String): SshBridge.SessionHandle {
        val h = SshBridge.session(sessionId)
        if (h == null) {
            android.util.Log.w(
                "easyssh-ssh",
                "sftp handle MISS sid=$sessionId active=${SshBridge.activeSessionIds()}",
            )
            throw IllegalStateException("SFTP: 会话 $sessionId 不在线（请先在终端连接）")
        }
        return h
    }

    private fun refreshLocalEntries(dir: String) {
        val path = resolveLocalDir(context, dir)
        val entries: List<FileEntry> = if (path == "/") {
            localRootEntries(context)
        } else {
            val f = File(path)
            f.listFiles()
                ?.sortedWith(compareByDescending<File> { it.isDirectory }.thenBy { it.name.lowercase() })
                ?.map { FileEntry(it.name, it.isDirectory, it.length(), "", it.lastModified()) }
                ?: emptyList()
        }
        synchronized(lock) {
            (localFlows[dir] ?: MutableStateFlow(entries).also { localFlows[dir] = it }).value = entries
        }
    }

    override fun observeLocal(dir: String): StateFlow<List<FileEntry>> {
        refreshLocalEntries(dir)
        return synchronized(lock) {
            localFlows.getOrPut(dir) { MutableStateFlow(emptyList()) }
        }.asStateFlow()
    }

    /** 本地面板 🔄（SftpBridge.refreshLocal） */
    override fun refreshLocal(dir: String) = refreshLocalEntries(dir)

    override fun observeRemote(sessionId: String, dir: String): StateFlow<List<FileEntry>> =
        synchronized(lock) {
            remoteFlows.getOrPut("$sessionId|$dir") { MutableStateFlow(emptyList()) }
        }.asStateFlow()

    override suspend fun listRemote(sessionId: String, dir: String) {
        android.util.Log.d("easyssh-ssh", "sftpLs enter sid=$sessionId dir=$dir")
        val json = withContext(Dispatchers.IO) { SshBridge.sftpLs(handle(sessionId), dir) }
        val arr = JSONArray(json)
        val entries = (0 until arr.length()).map { i ->
            val o = arr.getJSONObject(i)
            FileEntry(
                name = o.optString("name"),
                isDir = o.optBoolean("isDir"),
                sizeBytes = o.optLong("size"),
                permissions = "",
                mtimeMs = o.optLong("mtime") * 1000L,
            )
        }
        android.util.Log.d("easyssh-ssh", "sftpLs ok sid=$sessionId dir=$dir entries=${entries.size}")
        synchronized(lock) {
            (remoteFlows["$sessionId|$dir"] ?: MutableStateFlow(entries).also {
                remoteFlows["$sessionId|$dir"] = it
            }).value = entries
        }
    }

    private suspend fun taskStart(name: String, direction: TransferDirection): String {
        val id = UUID.randomUUID().toString()
        transferStore.put(TransferTask(id, name, direction, 0, 0, 0, TransferState.RUNNING))
        return id
    }

    private suspend fun taskDone(id: String, name: String, direction: TransferDirection, total: Long) {
        transferStore.put(TransferTask(id, name, direction, total, total, 0, TransferState.DONE))
    }

    private suspend fun taskFail(id: String, name: String, direction: TransferDirection) {
        transferStore.put(TransferTask(id, name, direction, 0, 0, 0, TransferState.FAILED))
    }

    override suspend fun upload(sessionId: String, localPath: String, remoteDir: String) {
        // F-17 修复：本地面板传下来的是「展示名」路径，形如
        //   `/app-files (/data/user/0/<pkg>/files)/u60.bin`
        // 旧实现直接 Join 后交给 Rust，`std::fs::metadata` 必然失败 → 任务判失败且 UI 无感。
        // 这里把父目录先经 resolveLocalDir 归一化（剥掉 `label (path)` 展示壳）再拼文件名。
        val name = localPath.substringAfterLast('/')
        val parentRaw = localPath.substringBeforeLast('/', "/").ifEmpty { "/" }
        val srcPath = if (parentRaw == "/") localPath else joinLocal(parentRaw, name)
        val spec = TransferJobSpec(
            id = UUID.randomUUID().toString(),
            sessionId = sessionId,
            direction = TransferDirection.UPLOAD,
            displayName = "↑ $name",
            remotePath = joinRemote(remoteDir, name),
            localPath = srcPath,
            refreshRemoteDir = remoteDir,
        )
        android.util.Log.i(
            "easyssh-ssh",
            "upload enqueue name=$name src=$srcPath remote=${spec.remotePath}",
        )
        transferStore.register(spec)
        transferStore.put(
            TransferTask(spec.id, spec.displayName, spec.direction, 0, 0, 0, TransferState.RUNNING),
        )
        // F-09：转后台执行（不绑定 SFTP 页协程，导航离开不打断）
        transferStore.startInBackground(spec, resume = true)
    }

    override suspend fun download(sessionId: String, remotePath: String, localDir: String) {
        val name = remotePath.substringAfterLast('/')
        val spec = TransferJobSpec(
            id = UUID.randomUUID().toString(),
            sessionId = sessionId,
            direction = TransferDirection.DOWNLOAD,
            displayName = "↓ $name",
            remotePath = remotePath,
            localPath = joinLocal(localDir, name),
            refreshLocalDir = localDir,
        )
        transferStore.register(spec)
        transferStore.put(
            TransferTask(spec.id, spec.displayName, spec.direction, 0, 0, 0, TransferState.RUNNING),
        )
        // F-09：转后台执行（不绑定 SFTP 页协程，导航离开不打断）
        transferStore.startInBackground(spec, resume = true)
    }

    /**
     * 执行（或续传）一次单文件传输。前台调用（首次）与后台调用（resume）共用：
     * - 成功 → DONE + 刷新对应面板；
     * - `TRANSFER_CANCELED` → PAUSED（保留 `.part`，可续传）；
     * - 其它 → FAILED。异常继续上抛，前台调用方可提示错误。
     */
    private suspend fun executeTransfer(spec: TransferJobSpec, resume: Boolean) {
        val handle = SshBridge.session(spec.sessionId)
            ?: throw IllegalStateException("SFTP: 会话 ${spec.sessionId} 不在线（请先在终端连接）")
        try {
            val out = withContext(Dispatchers.IO) {
                when (spec.direction) {
                    TransferDirection.DOWNLOAD -> SshBridge.sftpDownloadResumable(
                        handle = handle,
                        transferId = spec.id,
                        remotePath = spec.remotePath,
                        localPath = spec.localPath,
                        maxBytes = null,
                        resume = resume,
                        onProgress = { tr, tot -> transferStore.onProgress(spec.id, tr, tot) },
                    )
                    TransferDirection.UPLOAD -> SshBridge.sftpUploadResumable(
                        handle = handle,
                        transferId = spec.id,
                        remotePath = spec.remotePath,
                        localPath = spec.localPath,
                        maxBytes = null,
                        resume = resume,
                        onProgress = { tr, tot -> transferStore.onProgress(spec.id, tr, tot) },
                    )
                }
            }
            transferStore.complete(spec.id, if (out.total > 0) out.total else out.bytes)
            android.util.Log.i(
                "easyssh-ssh",
                "sftp ${spec.direction} ok id=${spec.id} bytes=${out.bytes} total=${out.total} " +
                    "resumedFrom=${out.resumedFrom}",
            )
            spec.refreshLocalDir?.let { refreshLocalEntries(it) }
            spec.refreshRemoteDir?.let { refreshParentRemote(spec.sessionId, it) }
        } catch (t: Throwable) {
            if (SshBridge.isTransferCanceled(t)) {
                transferStore.pauseFromRust(spec.id)
            } else {
                transferStore.fail(spec.id)
            }
            throw t
        }
    }

    /** 整目录递归下载（Rust 侧深度 40 / 2 万条目防护；结果 JSON files/truncated 回显） */
    override suspend fun downloadDir(sessionId: String, remoteDir: String, localDir: String) {
        val name = remoteDir.trimEnd('/').substringAfterLast('/')
        val id = taskStart("↓ $name/", TransferDirection.DOWNLOAD)
        try {
            val out = withContext(Dispatchers.IO) {
                SshBridge.sftpDownloadDir(handle(sessionId), remoteDir, joinLocal(localDir, name))
            }
            val j = JSONObject(out)
            taskDone(id, "$name/ (${j.optLong("files")} files)", TransferDirection.DOWNLOAD, j.optLong("bytes"))
        } catch (e: Exception) {
            taskFail(id, name, TransferDirection.DOWNLOAD)
            throw e
        }
        refreshLocalEntries(localDir)
    }

    override suspend fun mkdirRemote(sessionId: String, path: String) {
        withContext(Dispatchers.IO) { SshBridge.sftpMkdir(handle(sessionId), path) }
        refreshParentRemote(sessionId, path.substringBeforeLast('/', "/").ifEmpty { "/" })
    }

    override suspend fun renameRemote(sessionId: String, from: String, to: String) {
        withContext(Dispatchers.IO) { SshBridge.sftpRename(handle(sessionId), from, to) }
        refreshParentRemote(sessionId, from.substringBeforeLast('/', "/").ifEmpty { "/" })
    }

    /** 删除远端：目录缺省只删空目录（recursive=true 递归，Rust 深度优先） */
    override suspend fun removeRemote(sessionId: String, path: String, recursive: Boolean) {
        withContext(Dispatchers.IO) { SshBridge.sftpRemove(handle(sessionId), path, recursive) }
        refreshParentRemote(sessionId, path.substringBeforeLast('/', "/").ifEmpty { "/" })
    }

    override suspend fun statRemote(sessionId: String, path: String): String? = try {
        withContext(Dispatchers.IO) { SshBridge.sftpStat(handle(sessionId), path) }
    } catch (e: Exception) {
        null
    }

    private suspend fun refreshParentRemote(sessionId: String, parent: String) {
        try { listRemote(sessionId, parent.ifEmpty { "/" }) } catch (_: Exception) {}
    }

    override suspend fun mkdirLocal(path: String) {
        withContext(Dispatchers.IO) { File(path).mkdirs() }
        refreshLocalEntries(path.substringBeforeLast('/', "/").ifEmpty { "/" })
    }

    override suspend fun renameLocal(from: String, to: String) {
        withContext(Dispatchers.IO) { File(from).renameTo(File(to)) }
        refreshLocalEntries(from.substringBeforeLast('/', "/").ifEmpty { "/" })
    }

    override suspend fun removeLocal(path: String) {
        withContext(Dispatchers.IO) {
            val f = File(path)
            if (f.isDirectory) f.deleteRecursively() else f.delete()
        }
        refreshLocalEntries(path.substringBeforeLast('/', "/").ifEmpty { "/" })
    }

    private fun joinRemote(dir: String, name: String): String =
        if (dir.endsWith("/")) dir + name else "$dir/$name"

    private fun joinLocal(dir: String, name: String): String {
        val base = resolveLocalDir(context, dir)
        val d = if (base == "/") context.filesDir.absolutePath else base
        return if (d.endsWith("/")) d + name else "$d/$name"
    }
}
