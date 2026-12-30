package cn.easyssh.app.ui

import android.content.Context
import android.content.SharedPreferences
import android.util.Log
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import androidx.compose.runtime.staticCompositionLocalOf
import cn.easyssh.app.ui.ota.OtaAutoCheckPolicy
import cn.easyssh.app.ui.ota.OtaChannel
import java.util.UUID

/**
 * 设置项 key 命名与 harmony 端 config 语义一致（snake_case），
 * WebDAV 双向同步按同名 key 映射（§7 E4）。
 */
object SettingsKeys {
    const val THEME_MODE = "theme_mode"
    const val LANGUAGE = "language"
    const val LOCK_ENABLED = "lock_enabled"
    const val LOCK_TIMEOUT_MIN = "lock_timeout_min"
    const val LATENCY_BADGE_ENABLED = "latency_badge_enabled"
    const val TERMINAL_SKIN = "terminal_skin"
    const val TERMINAL_FONT_SIZE = "terminal_font_size"
    const val GATEWAY_URL = "gateway_url"
    const val GATEWAY_TOKEN = "gateway_token"
    const val SPA_DEFAULT_PORT = "spa_default_port"
    const val SPA_DEFAULT_TIMEOUT = "spa_default_timeout"
    const val WEBDAV_URL = "webdav_url"
    const val WEBDAV_USER = "webdav_user"
    const val WEBDAV_PASS_REF = "webdav_pass_ref" // 密码仅存 core 层派生密文引用
    const val OTA_MANIFEST_URL = "ota_manifest_url" // F-OTA 清单地址（About 页可改）
    const val OTA_AUTO_CHECK_POLICY = "ota_auto_check_policy" // "startup" | "daily" | "weekly" | "off"
    const val OTA_CHANNEL = "ota_channel"                     // "stable" | "beta"
    const val OTA_LAST_CHECK_AT = "ota_last_check_at"         // epoch millis（Long，0=从未检查）
    const val OTA_IGNORED_VERSION_CODE = "ota_ignored_version_code" // 用户忽略的 versionCode（Long，0=未忽略）
    /** OTA 灰度分桶安装 ID（UUID；仅本机持久化，不入 WebDAV 同步集，由 otaInstallId() 惰性生成） */
    const val OTA_INSTALL_ID = "ota_install_id"
    /** §6.1 下拉刷新=批量测活开关（默认关，省流量）；key 按需求单字面量命名，仅本地项不入 WebDAV 同步集 */
    const val HOST_LIST_PULL_TO_REFRESH = "hostList.pullToRefresh"
}

/**
 * OTA 清单默认地址：统一 mobile 清单（《六项目手机端OTA方案》§2.1），
 * 发布侧产出 `https://easyssh.cn/ota/mobile/manifest.json` 与分离的 `manifest.json.sig`。
 * 旧地址 `https://ota.example.com/ota/android/manifest.json` 仅旧客户端使用，不再作为默认值。
 */
const val OTA_MANIFEST_DEFAULT_URL = "https://easyssh.cn/ota/mobile/manifest.json"

private val Context.easySshDataStore by preferencesDataStore(name = "easyssh_settings")

val LocalSettingsStore = staticCompositionLocalOf<SettingsStore> { InMemorySettingsStore() }

/** 密钥生成保管（EncryptedSharedPreferences；MainActivity 组合根注入，SecurityScreen 消费） */
val LocalSecretKeyVault = staticCompositionLocalOf<cn.easyssh.app.bridge.SecretKeyVault?> { null }

/** 设置仓储：页面通过接口消费；默认实现走 Jetpack DataStore Preferences。
 *  全部属性以 StateFlow 暴露（设置项天然是"当前值状态"）：
 *  页面 collectAsState() 无需传 initial（ad-found 根修 30 处编译错误）。 */
interface SettingsStore {
    val themeMode: StateFlow<String>          // "dark" | "light" | "system"
    val language: StateFlow<String>           // "zh-CN" | "zh-TW" | "en" | "ko"
    val lockEnabled: StateFlow<Boolean>
    val lockTimeoutMin: StateFlow<Int>
    val latencyBadgeEnabled: StateFlow<Boolean>
    /** §6.1 下拉刷新批量测活（默认 false：关闭时下拉仅回弹，不发探测） */
    val pullToRefreshEnabled: StateFlow<Boolean>
    val terminalSkin: StateFlow<String>       // TerminalSkin.skinName
    val terminalFontSize: StateFlow<Float>    // sp
    val gatewayUrl: StateFlow<String>
    val gatewayToken: StateFlow<String>
    val spaDefaultPort: StateFlow<Int>
    val spaDefaultTimeout: StateFlow<Int>
    val webdavUrl: StateFlow<String>
    val webdavUser: StateFlow<String>
    val otaManifestUrl: StateFlow<String>
    /** OTA 自动检查策略："startup" | "daily" | "weekly" | "off"（默认 "daily"，非法值读/写均归一为默认） */
    val otaAutoCheckPolicy: StateFlow<String>
    /** OTA 渠道："stable" | "beta"（默认 "stable"，非法值读/写均归一为默认） */
    val otaChannel: StateFlow<String>
    /** 上次 OTA 自动检查时间（epoch millis，默认 0=从未检查） */
    val otaLastCheckAt: StateFlow<Long>
    /** 用户忽略的 OTA 版本 versionCode（默认 0=未忽略） */
    val otaIgnoredVersionCode: StateFlow<Long>

    suspend fun setThemeMode(v: String)
    suspend fun setLanguage(v: String)
    suspend fun setLockEnabled(v: Boolean)
    suspend fun setLockTimeoutMin(v: Int)
    suspend fun setLatencyBadgeEnabled(v: Boolean)
    suspend fun setPullToRefreshEnabled(v: Boolean)
    suspend fun setTerminalSkin(v: String)
    suspend fun setTerminalFontSize(v: Float)
    suspend fun setGatewayUrl(v: String)
    suspend fun setGatewayToken(v: String)
    suspend fun setSpaDefaultPort(v: Int)
    suspend fun setSpaDefaultTimeout(v: Int)
    suspend fun setWebdavUrl(v: String)
    suspend fun setWebdavUser(v: String)
    suspend fun setOtaManifestUrl(v: String)
    /** 非法值归一为默认策略后落盘（不抛异常，保证存储始终为合法枚举 key） */
    suspend fun setOtaAutoCheckPolicy(v: String)
    /** 非法值归一为默认渠道后落盘（不抛异常，保证存储始终为合法枚举 key） */
    suspend fun setOtaChannel(v: String)
    suspend fun setOtaLastCheckAt(v: Long)
    suspend fun setOtaIgnoredVersionCode(v: Long)
    /**
     * OTA 灰度分桶安装 ID（UUID 字符串，仅本机持久化，不入 WebDAV 同步）。
     * Preferences 实现并发安全：首次缺失/为空时生成并写回 DataStore；读取/写入异常时
     * 回退为本进程内稳定 UUID（不抛出、不崩溃）。InMemory 实现返回稳定的内存 UUID。
     */
    suspend fun otaInstallId(): String
}

class PreferencesSettingsStore(
    context: Context,
    /** rev-review M1：网关长 token 走 EncryptedSharedPreferences（鸿蒙 securestore 同语义） */
    private val securePrefs: SharedPreferences? = null,
) : SettingsStore {
    private val scope = CoroutineScope(Dispatchers.IO + SupervisorJob())
    private val ds = context.applicationContext.easySshDataStore
    /** OTA 安装 ID 首次生成的串行锁：并发首调只生成/写入一个 UUID */
    private val otaInstallIdMutex = Mutex()
    /** 进程内缓存（持锁访问）：正常时为已持久化值；持久化失败时为进程内回退 UUID */
    private var cachedOtaInstallId: String? = null

    private fun str(key: String, def: String): StateFlow<String> =
        ds.data.map { it[stringPreferencesKey(key)] ?: def }
            .stateIn(scope, SharingStarted.Eagerly, def)
    /** 字符串读取并归一（枚举类设置项：未知/非法存储值回退默认） */
    private fun normalizedStr(key: String, def: String, normalize: (String?) -> String): StateFlow<String> =
        ds.data.map { normalize(it[stringPreferencesKey(key)]) }
            .stateIn(scope, SharingStarted.Eagerly, def)
    private fun bool(key: String, def: Boolean): StateFlow<Boolean> =
        ds.data.map { it[booleanPreferencesKey(key)] ?: def }
            .stateIn(scope, SharingStarted.Eagerly, def)
    private fun int(key: String, def: Int): StateFlow<Int> =
        ds.data.map { it[floatPreferencesKey(key)]?.toInt() ?: def }
            .stateIn(scope, SharingStarted.Eagerly, def)
    private fun flt(key: String, def: Float): StateFlow<Float> =
        ds.data.map { it[floatPreferencesKey(key)] ?: def }
            .stateIn(scope, SharingStarted.Eagerly, def)
    /** Long 设置项（时间戳/versionCode）必须用 longPreferencesKey，避免 Float 精度丢失 */
    private fun long(key: String, def: Long): StateFlow<Long> =
        ds.data.map { it[longPreferencesKey(key)] ?: def }
            .stateIn(scope, SharingStarted.Eagerly, def)

    override val themeMode: StateFlow<String> = str(SettingsKeys.THEME_MODE, "dark")
    override val language: StateFlow<String> = str(SettingsKeys.LANGUAGE, "zh-CN")
    override val lockEnabled: StateFlow<Boolean> = bool(SettingsKeys.LOCK_ENABLED, false)
    override val lockTimeoutMin: StateFlow<Int> = int(SettingsKeys.LOCK_TIMEOUT_MIN, 5)
    override val latencyBadgeEnabled: StateFlow<Boolean> = bool(SettingsKeys.LATENCY_BADGE_ENABLED, false)
    /** §6.1 下拉刷新批量测活（默认关） */
    override val pullToRefreshEnabled: StateFlow<Boolean> = bool(SettingsKeys.HOST_LIST_PULL_TO_REFRESH, false)
    override val terminalSkin: StateFlow<String> = str(SettingsKeys.TERMINAL_SKIN, "Dracula")
    override val terminalFontSize: StateFlow<Float> = flt(SettingsKeys.TERMINAL_FONT_SIZE, 14f)
    override val gatewayUrl: StateFlow<String> = str(SettingsKeys.GATEWAY_URL, "")

    /** gateway token（rev-review M1 修复）：不再落 DataStore 明文，改走加密 prefs；
     *  旧版 DataStore gateway_token 非空时一次性迁移 → SecurePrefs → 删除明文键。 */
    private val _gatewayToken = MutableStateFlow("")
    override val gatewayToken: StateFlow<String> = _gatewayToken.asStateFlow()

    init {
        if (securePrefs != null) {
            scope.launch {
                try {
                    val legacy = ds.data.first()[stringPreferencesKey(SettingsKeys.GATEWAY_TOKEN)]
                    if (!legacy.isNullOrEmpty()) {
                        securePrefs.edit().putString("gw.token", legacy).apply()
                        ds.edit { it.remove(stringPreferencesKey(SettingsKeys.GATEWAY_TOKEN)) }
                        Log.i("EasySSHSecure", "gateway token migrated DataStore → SecurePrefs")
                    }
                } catch (e: Exception) {
                    Log.e("EasySSHSecure", "gateway token migration failed", e)
                }
                _gatewayToken.value = securePrefs.getString("gw.token", "").orEmpty()
            }
        }
    }

    override val spaDefaultPort: StateFlow<Int> = int(SettingsKeys.SPA_DEFAULT_PORT, 62201)
    override val spaDefaultTimeout: StateFlow<Int> = int(SettingsKeys.SPA_DEFAULT_TIMEOUT, 5)
    override val webdavUrl: StateFlow<String> = str(SettingsKeys.WEBDAV_URL, "")
    override val webdavUser: StateFlow<String> = str(SettingsKeys.WEBDAV_USER, "")

    /** F-OTA：清单地址（About 页可改；默认占位，发布后填正式域名） */
    override val otaManifestUrl: StateFlow<String> = str(SettingsKeys.OTA_MANIFEST_URL, OTA_MANIFEST_DEFAULT_URL)

    /** OTA 自动检查策略/渠道/检查时间/已忽略版本（§2.2/§2.3）；policy/channel 读取侧归一，未知值回退默认 */
    override val otaAutoCheckPolicy: StateFlow<String> =
        normalizedStr(SettingsKeys.OTA_AUTO_CHECK_POLICY, OtaAutoCheckPolicy.DEFAULT.key) {
            OtaAutoCheckPolicy.normalize(it)
        }
    override val otaChannel: StateFlow<String> =
        normalizedStr(SettingsKeys.OTA_CHANNEL, OtaChannel.DEFAULT.key) { OtaChannel.normalize(it) }
    override val otaLastCheckAt: StateFlow<Long> = long(SettingsKeys.OTA_LAST_CHECK_AT, 0L)
    override val otaIgnoredVersionCode: StateFlow<Long> = long(SettingsKeys.OTA_IGNORED_VERSION_CODE, 0L)

    private suspend fun putStr(key: String, v: String) { ds.edit { it[stringPreferencesKey(key)] = v } }
    private suspend fun putBool(key: String, v: Boolean) { ds.edit { it[booleanPreferencesKey(key)] = v } }
    private suspend fun putInt(key: String, v: Int) { ds.edit { it[floatPreferencesKey(key)] = v.toFloat() } }
    private suspend fun putFloat(key: String, v: Float) { ds.edit { it[floatPreferencesKey(key)] = v } }
    private suspend fun putLong(key: String, v: Long) { ds.edit { it[longPreferencesKey(key)] = v } }

    override suspend fun setThemeMode(v: String) = putStr(SettingsKeys.THEME_MODE, v)
    override suspend fun setLanguage(v: String) = putStr(SettingsKeys.LANGUAGE, v)
    override suspend fun setLockEnabled(v: Boolean) = putBool(SettingsKeys.LOCK_ENABLED, v)
    override suspend fun setLockTimeoutMin(v: Int) = putInt(SettingsKeys.LOCK_TIMEOUT_MIN, v)
    override suspend fun setLatencyBadgeEnabled(v: Boolean) = putBool(SettingsKeys.LATENCY_BADGE_ENABLED, v)
    override suspend fun setPullToRefreshEnabled(v: Boolean) = putBool(SettingsKeys.HOST_LIST_PULL_TO_REFRESH, v)
    override suspend fun setTerminalSkin(v: String) = putStr(SettingsKeys.TERMINAL_SKIN, v)
    override suspend fun setTerminalFontSize(v: Float) = putFloat(SettingsKeys.TERMINAL_FONT_SIZE, v)
    override suspend fun setGatewayUrl(v: String) = putStr(SettingsKeys.GATEWAY_URL, v)

    override suspend fun setGatewayToken(v: String) {
        if (securePrefs != null) {
            securePrefs.edit().putString("gw.token", v).apply()
        } else {
            putStr(SettingsKeys.GATEWAY_TOKEN, v)
        }
        _gatewayToken.value = v
    }

    override suspend fun setSpaDefaultPort(v: Int) = putInt(SettingsKeys.SPA_DEFAULT_PORT, v)
    override suspend fun setSpaDefaultTimeout(v: Int) = putInt(SettingsKeys.SPA_DEFAULT_TIMEOUT, v)
    override suspend fun setWebdavUrl(v: String) = putStr(SettingsKeys.WEBDAV_URL, v)
    override suspend fun setWebdavUser(v: String) = putStr(SettingsKeys.WEBDAV_USER, v)
    override suspend fun setOtaManifestUrl(v: String) = putStr(SettingsKeys.OTA_MANIFEST_URL, v)

    /** policy/channel 非法值归一为默认合法 key 后落盘（不抛异常）；Long 负值归一为 0 */
    override suspend fun setOtaAutoCheckPolicy(v: String) =
        putStr(SettingsKeys.OTA_AUTO_CHECK_POLICY, OtaAutoCheckPolicy.normalize(v))
    override suspend fun setOtaChannel(v: String) =
        putStr(SettingsKeys.OTA_CHANNEL, OtaChannel.normalize(v))
    override suspend fun setOtaLastCheckAt(v: Long) = putLong(SettingsKeys.OTA_LAST_CHECK_AT, v.coerceAtLeast(0L))
    override suspend fun setOtaIgnoredVersionCode(v: Long) = putLong(SettingsKeys.OTA_IGNORED_VERSION_CODE, v.coerceAtLeast(0L))

    /** OTA 灰度安装 ID：读取 -> 缺失/空则 UUID 并写回；读写异常回退进程内稳定 UUID，不抛出 */
    override suspend fun otaInstallId(): String = otaInstallIdMutex.withLock {
        cachedOtaInstallId?.let { return@withLock it }
        val key = stringPreferencesKey(SettingsKeys.OTA_INSTALL_ID)
        val stored: String? = try {
            ds.data.first()[key]?.trim()
        } catch (e: Exception) {
            // 读取失败不尝试写回（避免覆盖既有 ID），本进程固定使用一个回退 UUID
            val fallback = UUID.randomUUID().toString()
            cachedOtaInstallId = fallback
            Log.w("EasySSHOta", "otaInstallId read failed; using in-process UUID", e)
            return@withLock fallback
        }
        if (!stored.isNullOrEmpty()) {
            cachedOtaInstallId = stored
            return@withLock stored
        }
        val generated = UUID.randomUUID().toString()
        try {
            ds.edit { it[key] = generated }
        } catch (e: Exception) {
            // 写回失败同样不抛出：缓存本次生成值，进程内保持稳定（下次启动会重新尝试生成/持久化）
            Log.w("EasySSHOta", "otaInstallId persist failed; using in-process UUID", e)
        }
        cachedOtaInstallId = generated
        generated
    }
}

/** 无 Context 场景（Preview/单测）的内存实现 */
class InMemorySettingsStore : SettingsStore {
    private val _themeMode = MutableStateFlow("dark")
    private val _language = MutableStateFlow("zh-CN")
    private val _lockEnabled = MutableStateFlow(false)
    private val _lockTimeoutMin = MutableStateFlow(5)
    private val _latencyBadge = MutableStateFlow(false)
    private val _pullToRefresh = MutableStateFlow(false)
    private val _terminalSkin = MutableStateFlow("Dracula")
    private val _terminalFontSize = MutableStateFlow(14f)
    private val _gatewayUrl = MutableStateFlow("")
    private val _gatewayToken = MutableStateFlow("")
    private val _spaPort = MutableStateFlow(62201)
    private val _spaTimeout = MutableStateFlow(5)
    private val _webdavUrl = MutableStateFlow("")
    private val _webdavUser = MutableStateFlow("")
    private val _otaManifestUrl = MutableStateFlow(OTA_MANIFEST_DEFAULT_URL)
    private val _otaAutoCheckPolicy = MutableStateFlow(OtaAutoCheckPolicy.DEFAULT.key)
    private val _otaChannel = MutableStateFlow(OtaChannel.DEFAULT.key)
    private val _otaLastCheckAt = MutableStateFlow(0L)
    private val _otaIgnoredVersionCode = MutableStateFlow(0L)
    /** InMemory 安装 ID：实例生命周期内稳定（每个 store 实例一个 UUID） */
    private val memoryOtaInstallId: String = UUID.randomUUID().toString()

    override val themeMode: StateFlow<String> = _themeMode.asStateFlow()
    override val language: StateFlow<String> = _language.asStateFlow()
    override val lockEnabled: StateFlow<Boolean> = _lockEnabled.asStateFlow()
    override val lockTimeoutMin: StateFlow<Int> = _lockTimeoutMin.asStateFlow()
    override val latencyBadgeEnabled: StateFlow<Boolean> = _latencyBadge.asStateFlow()
    override val pullToRefreshEnabled: StateFlow<Boolean> = _pullToRefresh.asStateFlow()
    override val terminalSkin: StateFlow<String> = _terminalSkin.asStateFlow()
    override val terminalFontSize: StateFlow<Float> = _terminalFontSize.asStateFlow()
    override val gatewayUrl: StateFlow<String> = _gatewayUrl.asStateFlow()
    override val gatewayToken: StateFlow<String> = _gatewayToken.asStateFlow()
    override val spaDefaultPort: StateFlow<Int> = _spaPort.asStateFlow()
    override val spaDefaultTimeout: StateFlow<Int> = _spaTimeout.asStateFlow()
    override val webdavUrl: StateFlow<String> = _webdavUrl.asStateFlow()
    override val webdavUser: StateFlow<String> = _webdavUser.asStateFlow()
    override val otaManifestUrl: StateFlow<String> = _otaManifestUrl.asStateFlow()
    override val otaAutoCheckPolicy: StateFlow<String> = _otaAutoCheckPolicy.asStateFlow()
    override val otaChannel: StateFlow<String> = _otaChannel.asStateFlow()
    override val otaLastCheckAt: StateFlow<Long> = _otaLastCheckAt.asStateFlow()
    override val otaIgnoredVersionCode: StateFlow<Long> = _otaIgnoredVersionCode.asStateFlow()

    override suspend fun setThemeMode(v: String) { _themeMode.value = v }
    override suspend fun setLanguage(v: String) { _language.value = v }
    override suspend fun setLockEnabled(v: Boolean) { _lockEnabled.value = v }
    override suspend fun setLockTimeoutMin(v: Int) { _lockTimeoutMin.value = v }
    override suspend fun setLatencyBadgeEnabled(v: Boolean) { _latencyBadge.value = v }
    override suspend fun setPullToRefreshEnabled(v: Boolean) { _pullToRefresh.value = v }
    override suspend fun setTerminalSkin(v: String) { _terminalSkin.value = v }
    override suspend fun setTerminalFontSize(v: Float) { _terminalFontSize.value = v }
    override suspend fun setGatewayUrl(v: String) { _gatewayUrl.value = v }
    override suspend fun setGatewayToken(v: String) { _gatewayToken.value = v }
    override suspend fun setSpaDefaultPort(v: Int) { _spaPort.value = v }
    override suspend fun setSpaDefaultTimeout(v: Int) { _spaTimeout.value = v }
    override suspend fun setWebdavUrl(v: String) { _webdavUrl.value = v }
    override suspend fun setWebdavUser(v: String) { _webdavUser.value = v }
    override suspend fun setOtaManifestUrl(v: String) { _otaManifestUrl.value = v }
    override suspend fun setOtaAutoCheckPolicy(v: String) { _otaAutoCheckPolicy.value = OtaAutoCheckPolicy.normalize(v) }
    override suspend fun setOtaChannel(v: String) { _otaChannel.value = OtaChannel.normalize(v) }
    override suspend fun setOtaLastCheckAt(v: Long) { _otaLastCheckAt.value = v.coerceAtLeast(0L) }
    override suspend fun setOtaIgnoredVersionCode(v: Long) { _otaIgnoredVersionCode.value = v.coerceAtLeast(0L) }
    override suspend fun otaInstallId(): String = memoryOtaInstallId
}
