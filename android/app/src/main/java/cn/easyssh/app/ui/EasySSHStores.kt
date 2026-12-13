package cn.easyssh.app.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.util.UUID

/**
 * UI 层数据/桥接接口 + 默认内存 stub。
 * ad-found（工程/桥接 worker）通过 EasySSHProviders 注入真实实现（UniFFI→Rust core）；
 * 未注入时页面以 stub 空态运行，不崩溃。
 */

interface HostStore {
    val hosts: StateFlow<List<SshHost>>
    suspend fun upsert(host: SshHost)
    suspend fun delete(id: String)
    /** 克隆会话，返回新 id */
    suspend fun clone(id: String): String?
    /** 归属地查询（IP/域名 → 地区文案），失败返回 null */
    suspend fun queryLocation(id: String): String?
    /** 批量测活，返回 hostId → 延迟 ms（失败 null） */
    suspend fun pingAll(): Map<String, Int?>
    suspend fun ping(id: String): Int?
}

class InMemoryHostStore : HostStore {
    private val _hosts = MutableStateFlow<List<SshHost>>(emptyList())
    override val hosts: StateFlow<List<SshHost>> = _hosts.asStateFlow()

    override suspend fun upsert(host: SshHost) {
        val list = _hosts.value.toMutableList()
        val idx = list.indexOfFirst { it.id == host.id }
        if (idx >= 0) list[idx] = host else list.add(host)
        _hosts.value = list
    }

    override suspend fun delete(id: String) {
        _hosts.value = _hosts.value.filterNot { it.id == id }
    }

    override suspend fun clone(id: String): String? {
        val src = _hosts.value.firstOrNull { it.id == id } ?: return null
        val newId = UUID.randomUUID().toString()
        val copy = src.copy(id = newId, name = src.name + "-copy")
        _hosts.value = _hosts.value + copy
        return newId
    }

    override suspend fun queryLocation(id: String): String? = null

    override suspend fun pingAll(): Map<String, Int?> =
        _hosts.value.associate { it.id to null }

    override suspend fun ping(id: String): Int? = null
}

interface ConnectionTester {
    suspend fun test(host: SshHost): TestResult
}

class StubConnectionTester : ConnectionTester {
    override suspend fun test(host: SshHost): TestResult =
        TestResult(success = false, message = "bridge-not-ready")
}

/**
 * 启动锁校验（底层 = Windows 主密码体系，同一口令派生）。
 * 生物识别通过后核心层放行派生密钥；PIN 为后备通道。
 */
interface PinVerifier {
    fun isLockEnabled(): Boolean
    fun verifyPin(pin: String): Boolean
}

class StubPinVerifier : PinVerifier {
    override fun isLockEnabled(): Boolean = false
    override fun verifyPin(pin: String): Boolean = false
}

/** PIN 设置/校验管理器（rev-review B2：启动锁 PIN 通道接线；实例见 bridge.SecurePinVerifier） */
val LocalPinManager = staticCompositionLocalOf<cn.easyssh.app.bridge.SecurePinVerifier?> { null }

interface QuickCmdStore {
    val commands: StateFlow<List<QuickCommand>>
    suspend fun upsert(cmd: QuickCommand)
    suspend fun delete(id: String)
}

class InMemoryQuickCmdStore : QuickCmdStore {
    private val _commands = MutableStateFlow(
        listOf(
            QuickCommand("qc-1", "ls -lh", "ls -lh", 0),
            QuickCommand("qc-2", "df -h", "df -h", 1),
            QuickCommand("qc-3", "free -m", "free -m", 2),
            QuickCommand("qc-4", "uptime", "uptime", 3),
            QuickCommand("qc-5", "tail -f /var/log/syslog", "tail -f /var/log/syslog", 4),
        )
    )
    override val commands: StateFlow<List<QuickCommand>> = _commands.asStateFlow()

    override suspend fun upsert(cmd: QuickCommand) {
        val list = _commands.value.toMutableList()
        val idx = list.indexOfFirst { it.id == cmd.id }
        if (idx >= 0) list[idx] = cmd else list.add(cmd)
        _commands.value = list.sortedBy { it.order }
    }

    override suspend fun delete(id: String) {
        _commands.value = _commands.value.filterNot { it.id == id }
    }
}

interface MacroStore {
    val macros: StateFlow<List<MacroSequence>>
    suspend fun upsert(macro: MacroSequence)
    suspend fun delete(id: String)
}

class InMemoryMacroStore : MacroStore {
    private val _macros = MutableStateFlow<List<MacroSequence>>(emptyList())
    override val macros: StateFlow<List<MacroSequence>> = _macros.asStateFlow()

    override suspend fun upsert(macro: MacroSequence) {
        val list = _macros.value.toMutableList()
        val idx = list.indexOfFirst { it.id == macro.id }
        if (idx >= 0) list[idx] = macro else list.add(macro)
        _macros.value = list
    }

    override suspend fun delete(id: String) {
        _macros.value = _macros.value.filterNot { it.id == id }
    }
}

interface ForwardStore {
    val rules: StateFlow<List<PortForwardRule>>
    suspend fun upsert(rule: PortForwardRule)
    suspend fun delete(id: String)
    suspend fun setEnabled(id: String, enabled: Boolean)
}

class InMemoryForwardStore : ForwardStore {
    private val _rules = MutableStateFlow<List<PortForwardRule>>(emptyList())
    override val rules: StateFlow<List<PortForwardRule>> = _rules.asStateFlow()

    override suspend fun upsert(rule: PortForwardRule) {
        val list = _rules.value.toMutableList()
        val idx = list.indexOfFirst { it.id == rule.id }
        if (idx >= 0) list[idx] = rule else list.add(rule)
        _rules.value = list
    }

    override suspend fun delete(id: String) {
        _rules.value = _rules.value.filterNot { it.id == id }
    }

    override suspend fun setEnabled(id: String, enabled: Boolean) {
        _rules.value = _rules.value.map { if (it.id == id) it.copy(enabled = enabled) else it }
    }
}

interface KnockStore {
    val targets: StateFlow<List<KnockTarget>>
    suspend fun upsert(target: KnockTarget)
    suspend fun delete(id: String)
    /** 单包授权敲门（fwknop/fko） */
    suspend fun knock(targetId: String): KnockResult
    /** SPA 密钥存储（EncryptedSharedPreferences，对齐 harmony securestore 语义） */
    suspend fun setSecret(id: String, key: String, hmacKey: String)
    /** 读取 (key, hmacKey)；缺省返回空串对 */
    fun secret(id: String): Pair<String, String>
}

class InMemoryKnockStore : KnockStore {
    private val _targets = MutableStateFlow<List<KnockTarget>>(emptyList())
    override val targets: StateFlow<List<KnockTarget>> = _targets.asStateFlow()
    private val secrets = mutableMapOf<String, Pair<String, String>>()

    override suspend fun upsert(target: KnockTarget) {
        val list = _targets.value.toMutableList()
        val idx = list.indexOfFirst { it.id == target.id }
        if (idx >= 0) list[idx] = target else list.add(target)
        _targets.value = list
    }

    override suspend fun delete(id: String) {
        _targets.value = _targets.value.filterNot { it.id == id }
        secrets.remove(id)
    }

    override suspend fun setSecret(id: String, key: String, hmacKey: String) {
        secrets[id] = key to hmacKey
    }

    override fun secret(id: String): Pair<String, String> = secrets[id] ?: ("" to "")

    override suspend fun knock(targetId: String): KnockResult =
        KnockResult(success = false, message = "bridge-not-ready")
}

interface TransferStore {
    val tasks: StateFlow<List<TransferTask>>
    suspend fun pause(id: String)
    suspend fun resume(id: String)
    suspend fun cancel(id: String)
    /** 传输桥登记/更新任务（接线阶段 RustSftpBridge 推送进度） */
    suspend fun put(task: TransferTask)
}

class InMemoryTransferStore : TransferStore {
    private val _tasks = MutableStateFlow<List<TransferTask>>(emptyList())
    override val tasks: StateFlow<List<TransferTask>> = _tasks.asStateFlow()

    override suspend fun put(task: TransferTask) {
        val list = _tasks.value.toMutableList()
        val idx = list.indexOfFirst { it.id == task.id }
        if (idx >= 0) list[idx] = task else list.add(0, task)
        _tasks.value = list
    }

    override suspend fun pause(id: String) {
        _tasks.value = _tasks.value.map { if (it.id == id && it.state == TransferState.RUNNING) it.copy(state = TransferState.PAUSED) else it }
    }

    override suspend fun resume(id: String) {
        _tasks.value = _tasks.value.map { if (it.id == id && it.state == TransferState.PAUSED) it.copy(state = TransferState.RUNNING) else it }
    }

    override suspend fun cancel(id: String) {
        _tasks.value = _tasks.value.map { if (it.id == id) it.copy(state = TransferState.CANCELED) else it }
    }
}

interface SftpBridge {
    fun observeLocal(dir: String): StateFlow<List<FileEntry>>
    fun observeRemote(sessionId: String, dir: String): StateFlow<List<FileEntry>>
    /** 请求远端列目录 */
    suspend fun listRemote(sessionId: String, dir: String)
    /** 刷新本地面板（🔄 按钮；缺省空实现） */
    fun refreshLocal(dir: String) = Unit
    suspend fun upload(sessionId: String, localPath: String, remoteDir: String)
    suspend fun download(sessionId: String, remotePath: String, localDir: String)
    suspend fun downloadDir(sessionId: String, remoteDir: String, localDir: String)
    suspend fun mkdirRemote(sessionId: String, path: String)
    suspend fun renameRemote(sessionId: String, from: String, to: String)
    /** 删除远端条目（目录缺省只删空目录；recursive=true 深度优先递归删除） */
    suspend fun removeRemote(sessionId: String, path: String, recursive: Boolean = false)
    /** 远端 stat → JSON 文本 {isDir,size,mtime,perms,permsOctal,...}；失败 null */
    suspend fun statRemote(sessionId: String, path: String): String?
    suspend fun mkdirLocal(path: String)
    suspend fun renameLocal(from: String, to: String)
    suspend fun removeLocal(path: String)
}

class StubSftpBridge : SftpBridge {
    private val empty = MutableStateFlow<List<FileEntry>>(emptyList())
    override fun observeLocal(dir: String): StateFlow<List<FileEntry>> = empty
    override fun observeRemote(sessionId: String, dir: String): StateFlow<List<FileEntry>> = empty
    override suspend fun listRemote(sessionId: String, dir: String) = Unit
    override suspend fun upload(sessionId: String, localPath: String, remoteDir: String) = Unit
    override suspend fun download(sessionId: String, remotePath: String, localDir: String) = Unit
    override suspend fun downloadDir(sessionId: String, remoteDir: String, localDir: String) = Unit
    override suspend fun mkdirRemote(sessionId: String, path: String) = Unit
    override suspend fun renameRemote(sessionId: String, from: String, to: String) = Unit
    override suspend fun removeRemote(sessionId: String, path: String, recursive: Boolean) = Unit
    override suspend fun statRemote(sessionId: String, path: String): String? = null
    override suspend fun mkdirLocal(path: String) = Unit
    override suspend fun renameLocal(from: String, to: String) = Unit
    override suspend fun removeLocal(path: String) = Unit
}

interface KnownHostStore {
    val entries: StateFlow<List<KnownHostEntry>>
    suspend fun accept(host: String, fingerprintSha256: String)
    suspend fun remove(id: String)
    suspend fun hasFingerprint(host: String, fingerprintSha256: String): Boolean
}

class InMemoryKnownHostStore : KnownHostStore {
    private val _entries = MutableStateFlow<List<KnownHostEntry>>(emptyList())
    override val entries: StateFlow<List<KnownHostEntry>> = _entries.asStateFlow()

    override suspend fun accept(host: String, fingerprintSha256: String) {
        _entries.value = _entries.value + KnownHostEntry(
            id = UUID.randomUUID().toString(),
            host = host,
            fingerprintSha256 = fingerprintSha256,
        )
    }

    override suspend fun remove(id: String) {
        _entries.value = _entries.value.filterNot { it.id == id }
    }

    override suspend fun hasFingerprint(host: String, fingerprintSha256: String): Boolean =
        _entries.value.any { it.host == host && it.fingerprintSha256 == fingerprintSha256 }
}

/** 语言切换控制器：接 AppCompatDelegate.setApplicationLocales（ad-found 接线） */
interface LocaleController {
    fun setLocale(tag: String)
}

class StubLocaleController : LocaleController {
    override fun setLocale(tag: String) = Unit
}

/** 一次性注入全部 store/桥。MainActivity 组合根调用：
 * EasySSHProviders(hostStore = ..., ..., content = { EasySSHTheme(...) { EasySSHApp() } })
 */
@Composable
fun EasySSHProviders(
    hostStore: HostStore,
    settingsStore: cn.easyssh.app.ui.SettingsStore,
    connectionTester: ConnectionTester,
    pinVerifier: PinVerifier,
    quickCmdStore: QuickCmdStore,
    macroStore: MacroStore,
    forwardStore: ForwardStore,
    knockStore: KnockStore,
    transferStore: TransferStore,
    sftpBridge: SftpBridge,
    knownHostStore: KnownHostStore,
    localeController: LocaleController,
    terminalBridge: TerminalBridge?,
    content: @Composable () -> Unit,
) {
    CompositionLocalProvider(
        LocalHostStore provides hostStore,
        LocalSettingsStore provides settingsStore,
        LocalConnectionTester provides connectionTester,
        LocalPinVerifier provides pinVerifier,
        LocalQuickCmdStore provides quickCmdStore,
        LocalMacroStore provides macroStore,
        LocalForwardStore provides forwardStore,
        LocalKnockStore provides knockStore,
        LocalTransferStore provides transferStore,
        LocalSftpBridge provides sftpBridge,
        LocalKnownHostStore provides knownHostStore,
        LocalLocaleController provides localeController,
        LocalTerminalBridge provides terminalBridge,
        content = content,
    )
}

val LocalHostStore = staticCompositionLocalOf<HostStore> { InMemoryHostStore() }
// 终端桥（可空：null = 离线态渲染）。正式实现由 cn.easyssh.app.bridge 提供（ad-found 接线）。
val LocalTerminalBridge = staticCompositionLocalOf<TerminalBridge?> { null }
val LocalConnectionTester = staticCompositionLocalOf<ConnectionTester> { StubConnectionTester() }
val LocalPinVerifier = staticCompositionLocalOf<PinVerifier> { StubPinVerifier() }
val LocalQuickCmdStore = staticCompositionLocalOf<QuickCmdStore> { InMemoryQuickCmdStore() }
val LocalMacroStore = staticCompositionLocalOf<MacroStore> { InMemoryMacroStore() }
val LocalForwardStore = staticCompositionLocalOf<ForwardStore> { InMemoryForwardStore() }
val LocalKnockStore = staticCompositionLocalOf<KnockStore> { InMemoryKnockStore() }
val LocalTransferStore = staticCompositionLocalOf<TransferStore> { InMemoryTransferStore() }
val LocalSftpBridge = staticCompositionLocalOf<SftpBridge> { StubSftpBridge() }
val LocalKnownHostStore = staticCompositionLocalOf<KnownHostStore> { InMemoryKnownHostStore() }
val LocalLocaleController = staticCompositionLocalOf<LocaleController> { StubLocaleController() }
