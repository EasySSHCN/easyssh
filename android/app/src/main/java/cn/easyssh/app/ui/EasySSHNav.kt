package cn.easyssh.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Build
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.List
import androidx.compose.material.icons.filled.Person
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import androidx.navigation.navArgument
import cn.easyssh.app.R
import cn.easyssh.app.bridge.OtaInstaller
import cn.easyssh.app.ui.ota.OtaUpdateNotifier
import cn.easyssh.app.ui.ETextTabLabel
import cn.easyssh.app.ui.pages.AboutScreen
import cn.easyssh.app.ui.pages.AppearanceScreen
import cn.easyssh.app.ui.pages.BroadcastScreen
import cn.easyssh.app.ui.pages.ForwardListScreen
import cn.easyssh.app.ui.pages.FeedbackScreen
import cn.easyssh.app.ui.pages.GatewayScreen
import cn.easyssh.app.ui.pages.HostEditScreen
import cn.easyssh.app.ui.pages.HostListScreen
import cn.easyssh.app.ui.pages.HandoffImportDialog
import cn.easyssh.app.ui.pages.KnockScreen
import cn.easyssh.app.ui.pages.LanguageScreen
import cn.easyssh.app.ui.pages.LockScreen
import cn.easyssh.app.ui.pages.MacroEditScreen
import cn.easyssh.app.ui.pages.MacroListScreen
import cn.easyssh.app.ui.pages.MeScreen
import cn.easyssh.app.ui.pages.PingPanelScreen
import cn.easyssh.app.ui.pages.QuickCmdManageScreen
import cn.easyssh.app.ui.pages.SecurityScreen
import cn.easyssh.app.ui.pages.SftpBrowseScreen
import cn.easyssh.app.ui.pages.SyncBackupScreen
import cn.easyssh.app.ui.pages.TerminalScreen
import cn.easyssh.app.ui.pages.ToolsScreen
import cn.easyssh.app.ui.pages.TransferQueueScreen

/** 路由表（§4.1 导航骨架：lock 起始 → tabs(main) → terminal/hostEdit/sftp/queue/工具子页/我的子页） */
object Routes {
    const val LOCK = "lock"
    const val MAIN = "main"

    const val TERMINAL = "terminal/{sessionId}"
    fun terminal(sessionId: String) = "terminal/$sessionId"

    /**
     * F-35：按 hostId 直连终端的专用路由（新建页「保存并连接」用）。
     * 与 [TERMINAL] 语义区分：TERMINAL 的 sessionId 是已建立会话的标识，
     * 本路由的 hostId 是连接配置主键，进页后由桥按 hostId 自动发起连接。
     */
    const val TERMINAL_HOST = "terminal/host/{hostId}"
    fun terminalHost(hostId: String) = "terminal/host/$hostId"

    const val HOST_EDIT = "hostEdit?hostId={hostId}"
    fun hostEdit(hostId: String?): String =
        if (hostId != null) "hostEdit?hostId=$hostId" else "hostEdit"

    const val SFTP = "sftp?sessionId={sessionId}"
    fun sftp(sessionId: String?) =
        if (sessionId != null) "sftp?sessionId=$sessionId" else "sftp"

    const val TRANSFER_QUEUE = "transferQueue"

    const val TOOLS_FORWARD = "tools/forward"
    const val TOOLS_KNOCK = "tools/knock"
    const val TOOLS_MACRO = "tools/macro"
    const val TOOLS_MACRO_EDIT = "tools/macroEdit?macroId={macroId}"
    fun macroEdit(macroId: String?): String =
        if (macroId != null) "tools/macroEdit?macroId=$macroId" else "tools/macroEdit"
    const val TOOLS_QUICKCMD = "tools/quickcmd"
    const val TOOLS_BROADCAST = "tools/broadcast"
    const val TOOLS_PING = "tools/ping"

    const val ME_SECURITY = "me/security"
    const val ME_GATEWAY = "me/gateway"
    const val ME_SYNC = "me/sync"
    const val ME_APPEARANCE = "me/appearance"
    const val ME_LANGUAGE = "me/language"
    const val ME_FEEDBACK = "me/feedback"
    const val ME_ABOUT = "me/about"
}

enum class MainTab(val route: String, val icon: ImageVector, val labelRes: Int) {
    HOSTS("hosts", Icons.Filled.Home, R.string.tab_hosts),
    TRANSFER("transfer", Icons.Filled.List, R.string.tab_transfer),
    TOOLS("tools", Icons.Filled.Build, R.string.tab_tools),
    ME("me", Icons.Filled.Person, R.string.tab_me),
}

/**
 * App 单入口（MainActivity 组合根调用）：
 *   EasySSHProviders(...) { EasySSHTheme(mode) { EasySSHApp() } }
 * 主题模式持久于 SettingsStore（theme_mode key，与 harmony 语义一致）。
 */
@Composable
fun EasySSHApp() {
    val settings = LocalSettingsStore.current
    val themeModeName by settings.themeMode.collectAsState()
    val pendingNotice by OtaUpdateNotifier.pending.collectAsState()
    val navController = rememberNavController()
    // 锁屏流程优先：当前路由仍为 lock（未解锁）或尚未落路由时不弹全局更新提示，
    // 待解锁进入主框架后再显示；pending 保留在 StateFlow 中不丢失。
    val backStackEntry by navController.currentBackStackEntryAsState()
    val currentRoute = backStackEntry?.destination?.route
    EasySSHTheme(mode = themeModeFromName(themeModeName)) {
        EasySSHNavHost(navController = navController)
        pendingNotice?.let { notice ->
            if (currentRoute != null && currentRoute != Routes.LOCK) {
                AlertDialog(
                    onDismissRequest = { OtaUpdateNotifier.pending.value = null },
                    title = {
                        EText(
                            stringResource(R.string.me_ota_notice_title, notice.version),
                            maxLines = 2,
                        )
                    },
                    text = {
                        Column(verticalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                            if (notice.notes.isNotBlank()) {
                                EText(notice.notes, maxLines = 6, fontSize = 13.sp)
                            }
                            OtaInstaller.formatSize(notice.size)?.let { size ->
                                EText(
                                    stringResource(R.string.me_ota_notice_size, size),
                                    maxLines = 1,
                                    fontSize = 12.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                        }
                    },
                    confirmButton = {
                        TextButton(onClick = {
                            OtaUpdateNotifier.pending.value = null
                            navController.navigate(Routes.ME_ABOUT) { launchSingleTop = true }
                        }) {
                            EText(
                                stringResource(R.string.me_ota_notice_view),
                                maxLines = 1,
                                color = LocalEasySshPalette.current.accent,
                            )
                        }
                    },
                    dismissButton = {
                        TextButton(onClick = { OtaUpdateNotifier.pending.value = null }) {
                            EText(stringResource(R.string.me_ota_notice_later), maxLines = 1)
                        }
                    },
                )
            }
        }
    }
}

/**
 * NavHost：启动锁路由优先（startDestination = lock）；
 * LockScreen 内部按设置 lock_enabled 决定直接放行或停留。
 */
@Composable
fun EasySSHNavHost(navController: NavHostController) {
    NavHost(
        navController = navController,
        startDestination = Routes.LOCK,
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background),
    ) {
        // —— 启动锁（§7 E3；路由优先） ——
        composable(Routes.LOCK) {
            LockScreen(
                onUnlocked = {
                    navController.navigate(Routes.MAIN) {
                        popUpTo(Routes.LOCK) { inclusive = true }
                    }
                },
            )
        }

        // —— 主框架：底部 4 Tab ——
        composable(Routes.MAIN) {
            MainTabsScreen(navController = navController)
        }

        // —— 终端（全屏压 Tab 之上） ——
        composable(
            Routes.TERMINAL,
            arguments = listOf(navArgument("sessionId") { type = NavType.StringType }),
        ) { entry ->
            TerminalDestination(
                navController = navController,
                hostId = entry.arguments?.getString("sessionId").orEmpty(),
            )
        }

        // —— F-35：「保存并连接」专用入口（terminal/host/{hostId}）——
        // 与上面 terminal/{sessionId} 是两个不同路由（3 段 vs 2 段，不冲突）：
        // 前者由新建页传入尚未建会话的 hostId，渲染同一终端目的页，
        // 进页后由 TerminalWebBridge.onWebViewReady(hostId) 自动发起连接。
        composable(
            Routes.TERMINAL_HOST,
            arguments = listOf(navArgument("hostId") { type = NavType.StringType }),
        ) { entry ->
            TerminalDestination(
                navController = navController,
                hostId = entry.arguments?.getString("hostId").orEmpty(),
            )
        }

        // —— 新建/编辑连接 ——
        composable(
            Routes.HOST_EDIT,
            arguments = listOf(navArgument("hostId") {
                type = NavType.StringType
                nullable = true
                defaultValue = null
            }),
        ) { entry ->
            val hostId = entry.arguments?.getString("hostId")
            HostEditScreen(
                hostId = hostId,
                // F-34 配套：页面已写 store，「保存并连接」必须真正跳终端（此前为空实现 → 点了没反应）
                onSave = { h, connectNow ->
                    // F-35：保存并连接 → terminal/host/{hostId}（hostId 直连路由），
                    // 并把编辑页从栈里摘掉，终端页返回即回主机列表（不回到已保存的表单）；
                    // 仅保存 → 回列表
                    if (connectNow) {
                        navController.navigate(Routes.terminalHost(h.id)) {
                            popUpTo(Routes.HOST_EDIT) { inclusive = true }
                        }
                    } else {
                        navController.popBackStack()
                    }
                },
                onCancel = { navController.popBackStack() },
            )
        }

        // —— SFTP 浏览（自终端菜单跳转时带 sessionId） ——
        composable(
            Routes.SFTP,
            arguments = listOf(navArgument("sessionId") {
                type = NavType.StringType
                nullable = true
                defaultValue = null
            }),
        ) { entry ->
            val navSessionId = entry.arguments?.getString("sessionId")
            SftpBrowseScreen(
                onOpenQueue = { navController.navigate(Routes.TRANSFER_QUEUE) },
                onNeedSession = {
                    navController.navigate(Routes.MAIN) {
                        popUpTo(Routes.MAIN) { inclusive = true }
                    }
                },
            )
            // navSessionId 供 ad-found 在桥实现层锚定初始会话（页面自身从活跃会话推断）
        }

        // —— 传输队列 ——
        composable(Routes.TRANSFER_QUEUE) {
            TransferQueueScreen(onBack = { navController.popBackStack() })
        }

        // —— 工具子页 ——
        composable(Routes.TOOLS_FORWARD) {
            ForwardListScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.TOOLS_KNOCK) {
            KnockScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.TOOLS_MACRO) {
            MacroListScreen(
                onBack = { navController.popBackStack() },
                onEditMacro = { id -> navController.navigate(Routes.macroEdit(id)) },
            )
        }
        composable(
            Routes.TOOLS_MACRO_EDIT,
            arguments = listOf(navArgument("macroId") {
                type = NavType.StringType
                nullable = true
                defaultValue = null
            }),
        ) { entry ->
            MacroEditScreen(
                macroId = entry.arguments?.getString("macroId"),
                onBack = { navController.popBackStack() },
            )
        }
        composable(Routes.TOOLS_QUICKCMD) {
            QuickCmdManageScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.TOOLS_BROADCAST) {
            BroadcastScreen(
                onBack = { navController.popBackStack() },
                onEnterBroadcast = { navController.popBackStack() },
            )
        }
        composable(Routes.TOOLS_PING) {
            PingPanelScreen(onBack = { navController.popBackStack() })
        }

        // —— 我的子页 ——
        composable(Routes.ME_SECURITY) {
            SecurityScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.ME_GATEWAY) {
            GatewayScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.ME_SYNC) {
            SyncBackupScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.ME_APPEARANCE) {
            AppearanceScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.ME_LANGUAGE) {
            LanguageScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.ME_FEEDBACK) {
            FeedbackScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.ME_ABOUT) {
            AboutScreen(onBack = { navController.popBackStack() })
        }
    }
}

/**
 * 终端目的页（[Routes.TERMINAL] 与 [Routes.TERMINAL_HOST] 共用）。
 *
 * 自动连接入口：TerminalScreen 内 WebView 的 AndroidView.factory 会调用
 * `bridge.onWebViewReady(sessionId = hostId, webView)`（TerminalScreen.kt:724），
 * 由 TerminalWebBridge.onWebViewReady → connectPipeline 用该 hostId 查 HostStore
 * 并发起 SSH 连接（TerminalWebBridge.kt:152/190/288）。因此本页只需把 hostId
 * 作为 sessionId 传下去，无需额外的 autoConnect 参数。
 *
 * F-35 兜底：刚 upsert 的连接可能比导航晚一拍进入 hosts 流，此前"立即 popBackStack"
 * 会让页面根本不落地（表现为只保存不跳转）。改为最多等 2s 再回退，且回退前复查流。
 */
@Composable
private fun TerminalDestination(navController: NavHostController, hostId: String) {
    val store = LocalHostStore.current
    val hosts by store.hosts.collectAsState()
    val host = hosts.firstOrNull { it.id == hostId }
    if (host == null) {
        LaunchedEffect(hostId) {
            var waitedMs = 0
            while (waitedMs < 2000 && store.hosts.value.none { it.id == hostId }) {
                delay(100)
                waitedMs += 100
            }
            if (store.hosts.value.none { it.id == hostId }) navController.popBackStack()
        }
    } else {
        val active = hosts.filter { it.status == HostStatus.CONNECTED || it.id == hostId }
        TerminalScreen(
            sessionParams = TerminalSessionParams(
                sessionId = host.id,
                title = host.name,
                subtitle = "${host.username}@${host.host}:${host.port}",
            ),
            sessions = active.map {
                TerminalSessionParams(
                    sessionId = it.id,
                    title = it.name,
                    subtitle = "${it.username}@${it.host}:${it.port}",
                )
            },
            onSwitchSession = { /* pager 页内切换；路由语义由参数锚定，无需重导航 */ },
            onClose = { navController.popBackStack() },
            onOpenSftp = { sid -> navController.navigate(Routes.sftp(sid)) },
            onDisconnect = { navController.popBackStack() },
            onReconnect = { /* core 重连由 bridge.reconnect 承担 */ },
            onExportLog = { /* 会话输出导出：core 接线 */ },
            onManageQuickCmds = { navController.navigate(Routes.TOOLS_QUICKCMD) },
            onNewConnection = { navController.navigate(Routes.hostEdit(null)) },
        )
    }
}

/** 底部 4 Tab 主框架（§4.1：主机/传输/工具/我的；传输 Tab 默认 SFTP 浏览，队列走独立路由） */
@Composable
fun MainTabsScreen(navController: NavHostController) {
    var currentTab by rememberSaveable { mutableStateOf<String>(MainTab.HOSTS.name) }
    val tab = remember(currentTab) {
        MainTab.values().firstOrNull { it.name == currentTab } ?: MainTab.HOSTS
    }

    // P1-1：前台传输服务启动失败（Android 14 缺 FOREGROUND_SERVICE_DATA_SYNC / 通知权限被拒）
    // 原先在 NotifyCenter.startService 里被静默吞掉，用户只知道"切后台就不传了"。
    // 现在由 NotifyCenter.serviceError 上报到这里，用 Snackbar 告知（传输本身继续）。
    val snackbar = remember { SnackbarHostState() }
    val svcError = cn.easyssh.app.notify.NotifyCenter.serviceError.value
    val svcErrorFmt = stringResource(R.string.xfer_service_failed)
    LaunchedEffect(svcError) {
        if (svcError != null) {
            snackbar.showSnackbar(String.format(svcErrorFmt, svcError))
            // 一次性提示：显示过就清掉，避免下次重组重复弹
            cn.easyssh.app.notify.NotifyCenter.serviceError.value = null
        }
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            // §5.3：Tab 高 56dp + 底部安全区；标签固定 10sp 单行 ellipsis（§5.5）
            NavigationBar(
                modifier = Modifier
                    .windowInsetsPadding(WindowInsets.navigationBars)
                    .height(Dimens.BottomTabHeight),
                windowInsets = WindowInsets(0, 0, 0, 0),
                containerColor = MaterialTheme.colorScheme.surface,
                contentColor = MaterialTheme.colorScheme.onSurface,
            ) {
                MainTab.values().forEach { t ->
                    NavigationBarItem(
                        selected = tab == t,
                        onClick = {
                            currentTab = t.name
                            // 工具 Tab 内子路由返回后回到 main；此处仅切 Tab，不导航
                        },
                        icon = { Icon(t.icon, contentDescription = stringResource(t.labelRes)) },
                        label = {
                            ETextTabLabel(text = stringResource(t.labelRes))
                        },
                        alwaysShowLabel = true,
                    )
                }
            }
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(bottom = innerPadding.calculateBottomPadding()),
        ) {
            // E9 桌面快连：冷启时若由快捷方式拉起，直达对应主机终端
            androidx.compose.runtime.LaunchedEffect(Unit) {
                val pending = cn.easyssh.app.ui.PendingShortcut.consume()
                if (pending != null && pending.isNotEmpty()) {
                    navController.navigate(Routes.terminal(pending))
                }
            }
            var scanOpen by remember { mutableStateOf(false) }
            val scope = rememberCoroutineScope()
            val hostStore = LocalHostStore.current
            // N-2：接力导入备注（四语）——字符串资源必须在组合期取值，故在此处提升后传入回传 lambda
            val handoffImportNote = stringResource(R.string.handoff_import_note)
            when (tab) {
                MainTab.HOSTS -> HostListScreen(
                    onConnect = { id -> navController.navigate(Routes.terminal(id)) },
                    onEdit = { id -> navController.navigate(Routes.hostEdit(id)) },
                    onScanImport = { scanOpen = true },
                    onQueryLocation = { /* 归属地展示（Toast/卡片扩展）：接线 */ },
                )
                MainTab.TRANSFER -> SftpBrowseScreen(
                    onOpenQueue = { navController.navigate(Routes.TRANSFER_QUEUE) },
                    onNeedSession = { currentTab = MainTab.HOSTS.name },
                )
                MainTab.TOOLS -> ToolsScreen(
                    onOpenForward = { navController.navigate(Routes.TOOLS_FORWARD) },
                    onOpenKnock = { navController.navigate(Routes.TOOLS_KNOCK) },
                    onOpenMacro = { navController.navigate(Routes.TOOLS_MACRO) },
                    onOpenQuickCmd = { navController.navigate(Routes.TOOLS_QUICKCMD) },
                    onOpenBroadcast = { navController.navigate(Routes.TOOLS_BROADCAST) },
                    onOpenPing = { navController.navigate(Routes.TOOLS_PING) },
                )
                MainTab.ME -> MeScreen(
                    onOpen = { dest ->
                        when (dest) {
                            "security" -> navController.navigate(Routes.ME_SECURITY)
                            "gateway" -> navController.navigate(Routes.ME_GATEWAY)
                            "sync" -> navController.navigate(Routes.ME_SYNC)
                            "appearance" -> navController.navigate(Routes.ME_APPEARANCE)
                            "language" -> navController.navigate(Routes.ME_LANGUAGE)
                            "feedback" -> navController.navigate(Routes.ME_FEEDBACK)
                            "about" -> navController.navigate(Routes.ME_ABOUT)
                        }
                    },
                )
            }
            if (scanOpen) {
                HandoffImportDialog(
                    onDismiss = { scanOpen = false },
                    // P1-4：整份 Draft 回传（含 auth / hasToken），不再只挑 5 个字符串把字段丢掉
                    onImported = { draft ->
                        scanOpen = false
                        val rec = cn.easyssh.app.ui.SshHost(
                            id = "host_" + System.currentTimeMillis(),
                            name = draft.name,
                            host = draft.host,
                            port = draft.port,
                            username = draft.user,
                            // P1-4：auth 落库为认证*方式*（此前被丢弃 → 二维码里 auth=key 的用户
                            // 导入后静默变成口令认证）。二维码不含密码/密钥（§2.2.3），
                            // 所以只映射模式，凭据仍由用户在连接时补。
                            authMode = when (draft.auth.trim().lowercase()) {
                                "key", "publickey", "public_key", "private_key" -> AuthMode.PRIVATE_KEY
                                "ppk" -> AuthMode.PPK
                                else -> AuthMode.PASSWORD // "password" / "none" / 未知一律按口令
                            },
                            // N-2：备注走四语资源，且与鸿蒙口径一致——指纹只用于弹层展示/校验，
                            // 不写进备注（note 会被 WebDAV 同步到桌面端，写指纹会污染备注语义）。
                            comment = handoffImportNote,
                        )
                        // draft.hasToken：**明确忽略**。Handoff.kt 的安全口径是"token 只作为字段透传、
                        // 永不落盘"，因此这里不写库、不进 secretRef，只用于弹层内的"含一次性 token"提示。
                        // P1-3：upsert 与导航**串行**（同一协程内先写库再导航），消除"导航已到、
                        // hosts 流还没目标 id"的竞态；HostEditScreen / TerminalDestination 侧另有
                        // 2s 复查作为二次兜底。
                        scope.launch {
                            hostStore.upsert(rec)
                            // P1-4：「保存并连接」必须真的连接——复用 F-35 的 terminalHost 直连路由
                            //（TerminalDestination 按 hostId 自动发起 SSH），此前只跳编辑页、承诺未兑现。
                            navController.navigate(Routes.terminalHost(rec.id))
                        }
                    },
                )
            }
        }
    }
}
