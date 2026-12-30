package cn.easyssh.app

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.util.Log
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import androidx.compose.runtime.CompositionLocalProvider
import androidx.fragment.app.FragmentActivity
import cn.easyssh.app.bridge.EncryptedHostStore
import cn.easyssh.app.bridge.EncryptedKnownHostStore
import cn.easyssh.app.bridge.PersistentKnockStore
import cn.easyssh.app.bridge.RealLocaleController
import cn.easyssh.app.bridge.RustSftpBridge
import cn.easyssh.app.bridge.SecurePinVerifier
import cn.easyssh.app.bridge.SecretKeyVault
import cn.easyssh.app.bridge.SecurePrefs
import cn.easyssh.app.bridge.SshProbeConnectionTester
import cn.easyssh.app.bridge.SharedJsonForwardStore
import cn.easyssh.app.bridge.SharedJsonMacroStore
import cn.easyssh.app.bridge.SharedJsonQuickCmdStore
import cn.easyssh.app.bridge.TerminalWebBridge
import cn.easyssh.app.ui.EasySSHApp
import cn.easyssh.app.ui.EasySSHProviders
import cn.easyssh.app.bridge.ResumableTransferStore
import cn.easyssh.app.ui.LocalPinManager
import cn.easyssh.app.ui.LocalSecretKeyVault
import cn.easyssh.app.ui.PreferencesSettingsStore
import cn.easyssh.app.ui.ota.OtaAutoCheckRunner
import cn.easyssh.app.ui.ota.OtaUpdateNotifier

/**
 * EasySSH Android 单 Activity 组合根（接线完成，真实数据面全量注入）。
 * - FragmentActivity：androidx.biometric.BiometricPrompt 硬依赖（LockScreen 启动锁）；
 *   fragment 1.2+ 的 FragmentActivity 已继承 androidx.activity.ComponentActivity，setContent 可用。
 * - store/桥注入（EasySSHProviders）：
 *   · PreferencesSettingsStore（DataStore，snake_case key 与 harmony config 同语义）；
 *   · HostStore/KnownHostStore → EncryptedSharedPreferences（凭据/指纹加密持久化）；
 *   · QuickCmd/Macro/Forward/Knock → SharedPreferences JSON 数组（quick_cmds/macros/
 *     forward_rules/knock_targets）；
 *   · ConnectionTester → SshBridge.sshProbe；KnockStore.knock → SshBridge.knockFire（libfko SPA）；
 *   · SftpBridge → RustSftpBridge（SshBridge.registry 会话句柄 + sftp 全操作）；
 *   · terminalBridge → TerminalWebBridge（xterm WebView 桥 + H3 断线重连 + 广播输入）；
 *   · LocaleController → API 33+ 系统 LocaleManager 应用级语言。
 */
class MainActivity : FragmentActivity() {

    /**
     * P1-1：`POST_NOTIFICATIONS` 运行时申请（Android 13+ / API 33+）。
     *
     * 原缺陷：manifest 只声明了权限，全仓没有任何运行时申请 →
     * Android 13+ 通知默认被拒，传输前台服务通知被系统静默丢弃（与鸿蒙 F-29 同型）。
     *
     * 交互约定：
     * - **只申请一次**：结果（同意/拒绝）都写 `notif_perm_answered`，之后冷启不再弹，
     *   避免"每次都弹"；用户想改可在系统设置里打开（应用设置 → 通知）。
     * - **拒绝不崩溃、不阻断**：回调里只记录状态；前台服务会退化为普通进度通知，
     *   再失败时由 NotifyCenter.serviceError → Snackbar 提示，传输本身继续。
     * - 注册必须在 STARTED 之前完成，故作为属性初始化器注册（框架允许的固定写法）。
     */
    private val notifPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            prefs().edit().putBoolean(KEY_NOTIF_PERM_ANSWERED, true).apply()
            Log.i(TAG, "POST_NOTIFICATIONS granted=$granted")
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        // E5/6.4.6：通知渠道初始化（传输进度常驻通知 + 前台服务）
        cn.easyssh.app.notify.NotifyCenter.init(applicationContext)

        super.onCreate(savedInstanceState)
        // P1-1：Android 13+ 首次运行申请通知权限（放在 super 之后，保证 ActivityResultRegistry 可用；
        // 拒绝也不影响启动，只在回调里记状态）
        maybeRequestNotificationPermission()
        // E9 桌面快连：快捷方式拉起时暂存 hostId，交给导航层直达终端
        if (intent?.action == cn.easyssh.app.ui.ShortcutE9.ACTION_OPEN_HOST) {
            cn.easyssh.app.ui.PendingShortcut.put(intent.getStringExtra(cn.easyssh.app.ui.ShortcutE9.EXTRA_HOST_ID))
        }
        val appContext = applicationContext
        val securePrefs = SecurePrefs.create(appContext)
        val plainPrefs = appContext.getSharedPreferences("easyssh_stores", MODE_PRIVATE)

        val settingsStore = PreferencesSettingsStore(appContext, securePrefs)
        // C-02：主密码体系（masterpw.wrap 落普通 prefs，lock.pin.wrap / masterpw.dek 落加密 prefs）
        val pinVerifier = SecurePinVerifier(securePrefs, plainPrefs)
        val hostStore = EncryptedHostStore(securePrefs)
        val knownHostStore = EncryptedKnownHostStore(securePrefs)
        val knockStore = PersistentKnockStore(plainPrefs, securePrefs)
        // C-01：真实可续传传输队列（RustSftpBridge 构造时注入执行器）
        val transferStore = ResumableTransferStore()
        val terminalBridge = TerminalWebBridge(appContext, hostStore, knownHostStore, settingsStore)

        // E9：主机列表变化 → 刷新「最近 4 个会话」动态快捷方式
        runCatching {
            lifecycleScope.launch {
                hostStore.hosts.collect { list ->
                    cn.easyssh.app.ui.ShortcutE9.update(appContext, list)
                }
            }
        }

        setContent {
            CompositionLocalProvider(
                LocalSecretKeyVault provides SecretKeyVault(securePrefs),
                LocalPinManager provides pinVerifier,
            ) {
                EasySSHProviders(
                    hostStore = hostStore,
                    settingsStore = settingsStore,
                    connectionTester = SshProbeConnectionTester(),
                    pinVerifier = pinVerifier,
                    quickCmdStore = SharedJsonQuickCmdStore(plainPrefs),
                    macroStore = SharedJsonMacroStore(plainPrefs),
                    forwardStore = SharedJsonForwardStore(plainPrefs),
                    knockStore = knockStore,
                    transferStore = transferStore,
                    sftpBridge = RustSftpBridge(appContext, transferStore),
                    knownHostStore = knownHostStore,
                    localeController = RealLocaleController(appContext),
                    terminalBridge = terminalBridge,
                ) {
                    EasySSHApp()
                }
            }
        }

        // OTA 自动检查：启动后延迟 10s 在 IO 线程执行（lifecycleScope：Activity 销毁即取消；
        // 仅冷启 savedInstanceState == null 启动一次，避免配置变化/重建重复触发）
        if (savedInstanceState == null) {
            lifecycleScope.launch {
                delay(10_000)
                val notice = OtaAutoCheckRunner.runIfDue(settingsStore)
                if (notice != null) OtaUpdateNotifier.pending.value = notice
            }
        }
    }

    /** 与 onCreate 内 plainPrefs 同名的普通 prefs（只存"是否已问过通知权限"这类非敏感标志） */
    private fun prefs() = getSharedPreferences("easyssh_stores", MODE_PRIVATE)

    /** P1-1：API 33+ 且尚未授权、也从未问过时才申请一次（详见 [notifPermissionLauncher]） */
    private fun maybeRequestNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        val granted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        if (granted) return
        if (prefs().getBoolean(KEY_NOTIF_PERM_ANSWERED, false)) return
        runCatching { notifPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS) }
            .onFailure {
                // 极端情况（Activity 状态不满足 launch）：不崩，下次冷启再试
                Log.w(TAG, "notif permission launch failed: ${it.javaClass.simpleName}")
            }
    }

    companion object {
        private const val TAG = "MainActivity"

        /** "已问过 POST_NOTIFICATIONS"（一次性语义：同意/拒绝之后都不再弹） */
        private const val KEY_NOTIF_PERM_ANSWERED = "notif_perm_answered"
    }
}
