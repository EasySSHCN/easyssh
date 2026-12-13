package cn.easyssh.app.ui

/** EasySSH 移动端 UI 层数据模型（与 Rust core/UniFFI 结构对齐的轻量视图模型） */

enum class AuthMode { PASSWORD, PRIVATE_KEY, PPK }

enum class HostStatus { OFFLINE, CONNECTING, CONNECTED, RECONNECTING, FINGERPRINT_WARN }

data class SshHost(
    val id: String,
    val name: String,
    val host: String,
    val port: Int = 22,
    val username: String = "root",
    val comment: String = "",
    /** LabelPalette 下标；-1 = 无颜色标签 */
    val labelColorIndex: Int = -1,
    val groupName: String = "",
    val authMode: AuthMode = AuthMode.PASSWORD,
    /** 密码/私钥/PPK 载荷由 core 层加密存储，UI 仅透传引用 */
    val secretRef: String = "",
    val autoKnock: Boolean = false,
    val encoding: String = "UTF-8",
    val startupCommand: String = "",
    val keepaliveSec: Int = 30,
    val gatewayMode: Boolean = false,
    val gatewayResourceId: String = "",
    val latencyMs: Int? = null,
    val status: HostStatus = HostStatus.OFFLINE,
    /** C-03：最后修改时间（ms）——WebDAV 跨端按 mtime+设备名合并冲突；0=未知 */
    val updatedAt: Long = 0,
)

/** 终端会话参数（页面签名固定项） */
data class TerminalSessionParams(
    val sessionId: String,
    val title: String,
    val subtitle: String,
)

enum class TerminalSessionStatus { CONNECTED, RECONNECTING, DISCONNECTED, FINGERPRINT_WARN }

/** 终端会话 UI 状态（detail 携带“第 n/5 次”等重连说明；attempt=RECONNECTING 时的重连尝试序号 1..5） */
data class TerminalUiStatus(
    val status: TerminalSessionStatus = TerminalSessionStatus.DISCONNECTED,
    val detail: String? = null,
    val attempt: Int = 0,
)

data class FileEntry(
    val name: String,
    val isDir: Boolean,
    val sizeBytes: Long = 0L,
    val permissions: String = "",
    val mtimeMs: Long = 0L,
)

enum class TransferDirection { UPLOAD, DOWNLOAD }

/** 传输任务状态；QUEUED = 已排队待续传（C-01 resume 置此态后立即拉起执行） */
enum class TransferState { QUEUED, RUNNING, PAUSED, DONE, FAILED, CANCELED }

data class TransferTask(
    val id: String,
    val name: String,
    val direction: TransferDirection,
    val totalBytes: Long,
    val transferredBytes: Long,
    val speedBps: Long,
    val state: TransferState,
)

data class QuickCommand(
    val id: String,
    val label: String,
    val command: String,
    val order: Int = 0,
)

enum class MacroStepType { SEND, WAIT, CONFIRM }

data class MacroStep(
    val type: MacroStepType,
    /** SEND=命令文本 / WAIT=毫秒 / CONFIRM=提示文案 */
    val payload: String,
    val waitMs: Long = 0L,
)

data class MacroSequence(
    val id: String,
    val name: String,
    val steps: List<MacroStep> = emptyList(),
)

data class PortForwardRule(
    val id: String,
    val name: String,
    val localPort: Int,
    val targetHost: String,
    val targetPort: Int,
    val enabled: Boolean = false,
)

data class KnockTarget(
    val id: String,
    val name: String,
    val host: String,
    /** SPA 监听端口（kind=spa 时使用；fwknopd 默认 62201） */
    val port: Int = 62201,
    /** 绑定为会话“连接前动作” */
    val boundHostId: String? = null,
    /** "spa" | "sequence" */
    val kind: String = "spa",
    /** 敲门后可达性验证的 SSH 端口（默认 22） */
    val sshPort: Int = 22,
    /** sequence 模式端口序列（按序发送） */
    val sequencePorts: List<Int> = emptyList(),
    /** sequence 模式协议 udp | tcp */
    val protocol: String = "udp",
    val delayMs: Long = 100,
    val seqTimeoutSec: Long = 10,
    /** SPA 开门目标，如 "tcp/22" */
    val openPorts: String = "tcp/22",
    /** SPA 防火墙开门保持秒数 */
    val fwTimeoutSec: Long = 30,
)

data class KnockResult(
    val success: Boolean,
    val message: String? = null,
)

data class KnownHostEntry(
    val id: String,
    val host: String,
    val fingerprintSha256: String,
    val addedAtMs: Long = 0L,
)

data class GatewayOption(
    val id: String,
    val label: String,
)

/** 连接测试结果（含 known_hosts 指纹首连确认数据） */
data class TestResult(
    val success: Boolean,
    val latencyMs: Int? = null,
    val fingerprintSha256: String? = null,
    val isNewFingerprint: Boolean = false,
    val message: String? = null,
)

/** 终端皮肤（Windows 同五套；专名不参与 i18n，§5.4.3.5） */
enum class TerminalSkin(val skinName: String) {
    DRACULA("Dracula"),
    PURE_BLACK("Pure Black"),
    SOLARIZED("Solarized"),
    LIGHT("Light"),
    MATRIX("Matrix"),
}
