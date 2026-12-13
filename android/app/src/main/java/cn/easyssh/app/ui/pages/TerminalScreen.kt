package cn.easyssh.app.ui.pages

import android.view.View
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.KeyboardArrowLeft
import androidx.compose.material.icons.filled.KeyboardArrowRight
import androidx.compose.material.icons.filled.MoreVert
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import cn.easyssh.app.R
import cn.easyssh.app.ui.Dimens
import cn.easyssh.app.ui.EText
import cn.easyssh.app.ui.ETextMetric
import cn.easyssh.app.ui.LocalEasySshPalette
import cn.easyssh.app.ui.LocalQuickCmdStore
import cn.easyssh.app.ui.LocalSettingsStore
import cn.easyssh.app.ui.LocalTerminalBridge
import cn.easyssh.app.ui.SpecialKeys
import cn.easyssh.app.ui.TerminalBridge
import cn.easyssh.app.ui.TerminalSessionParams
import cn.easyssh.app.ui.TerminalSessionStatus
import cn.easyssh.app.ui.TerminalUiStatus
import cn.easyssh.app.ui.formatLatency
import cn.easyssh.app.ui.statusColorForTerminal
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.hypot

private const val FONT_MIN = 8f
private const val FONT_MAX = 32f

/**
 * §6.3 终端页（全屏压 Tab 之上）+ §7 E1 辅助键条 + §7 E2 手势。
 * WebView + xterm.js（assets/terminal/index.html，与 Windows 同一份资产）；
 * 桥接经 LocalTerminalBridge 注入（ad-found 提供 SshBridge 实现）。
 *
 * 签名固定（ad-found 接线）：
 *   TerminalScreen(TerminalSessionParams(sessionId, title, subtitle), sessions = activeSessions, ...)
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun TerminalScreen(
    sessionParams: TerminalSessionParams,
    sessions: List<TerminalSessionParams> = listOf(sessionParams),
    onSwitchSession: (String) -> Unit = {},
    onClose: () -> Unit = {},
    onOpenSftp: (String) -> Unit = {},
    onDisconnect: (String) -> Unit = {},
    onReconnect: (String) -> Unit = {},
    onExportLog: (String) -> Unit = {},
    onManageQuickCmds: () -> Unit = {},
    onNewConnection: () -> Unit = {},
) {
    val bridge = LocalTerminalBridge.current
    val settings = LocalSettingsStore.current
    val quickCmds by LocalQuickCmdStore.current.commands.collectAsState()
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()
    val keyboard = LocalSoftwareKeyboardController.current
    val sid = sessionParams.sessionId

    // —— 状态 ——
    var fontSize by rememberSaveable { mutableStateOf(14f) }
    LaunchedEffect(Unit) {
        settings.terminalFontSize.collect { fontSize = it.coerceIn(FONT_MIN, FONT_MAX) }
    }
    fun updateFontSize(v: Float) {
        fontSize = v.coerceIn(FONT_MIN, FONT_MAX)
        scope.launch { settings.setTerminalFontSize(fontSize) }
        bridge?.setFontSize(sid, fontSize)
    }

    val uiStatus: TerminalUiStatus = bridge?.observeStatus(sid)?.collectAsState()?.value
        ?: TerminalUiStatus(TerminalSessionStatus.DISCONNECTED, null)

    var chipsVisible by rememberSaveable { mutableStateOf(true) }
    var inputBoxMode by rememberSaveable { mutableStateOf(false) }
    var findBarVisible by rememberSaveable { mutableStateOf(false) }
    var drawerVisible by remember { mutableStateOf(false) }
    var skinSheetVisible by remember { mutableStateOf(false) }
    // 广播模式真实态：桥广播组集合（BroadcastScreen 批量勾选 / 终端页 📢 切换同源）
    val broadcastSet = bridge?.observeBroadcast()?.collectAsState()?.value ?: emptySet()
    val broadcastMode = sid in broadcastSet
    var menuVisible by remember { mutableStateOf(false) }
    var findQuery by rememberSaveable { mutableStateOf("") }
    var disconnectConfirm by remember { mutableStateOf(false) }

    var stickyCtrl by rememberSaveable { mutableStateOf(false) }
    var stickyAlt by rememberSaveable { mutableStateOf(false) }
    var stickyShift by rememberSaveable { mutableStateOf(false) }

    // 输入框模式草稿（E10）
    var draftCmd by rememberSaveable { mutableStateOf("") }

    // —— 会话 pager（左右滑切会话，E2） ——
    val initialPage = sessions.indexOfFirst { it.sessionId == sid }.coerceAtLeast(0)
    val pagerState = rememberPagerState(
        initialPage = initialPage,
        pageCount = { sessions.size },
    )
    LaunchedEffect(pagerState) {
        snapshotFlow { pagerState.settledPage }
            .drop(1)
            .collect { page ->
                val target = sessions.getOrNull(page)
                if (target != null && target.sessionId != sid) onSwitchSession(target.sessionId)
            }
    }

    fun sendKey(key: String) {
        val prefix = buildString {
            if (stickyCtrl) append("CTRL_")
            if (stickyAlt) append("ALT_")
            if (stickyShift) append("SHIFT_")
            append(key)
        }
        bridge?.sendSpecialKey(sid, prefix)
        // 组合键消费粘滞修饰键（§6.3：Shift 高亮等待组合、Ctrl 粘滞）
        stickyCtrl = false
        stickyAlt = false
        stickyShift = false
    }

    Column(modifier = Modifier.fillMaxSize().background(p.bgPrimary)) {
        // —— 顶栏 ——
        Surface(color = MaterialTheme.colorScheme.surface) {
            Column {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(Dimens.BtnPrimaryHeight)
                        .padding(horizontal = Dimens.SpacingXs),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    IconButton(onClick = onClose) {
                        Icon(
                            Icons.Filled.KeyboardArrowLeft,
                            contentDescription = stringResource(R.string.common_back),
                        )
                    }
                    // 会话切换抽屉 ▾
                    IconButton(onClick = { drawerVisible = true }) {
                        Icon(Icons.Filled.ArrowDropDown, contentDescription = stringResource(R.string.terminal_switch_session))
                    }
                    Column(modifier = Modifier.weight(1f)) {
                        EText(
                            text = sessionParams.title,
                            maxLines = 1,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        EText(
                            text = sessionParams.subtitle,
                            maxLines = 1,
                            fontSize = 11.sp,
                            tabular = true,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    // 状态徽章 ● ◐ ○ ▲（§6.3 状态语言；重连路径 ◐n/5，对齐 harmony 徽章语义）
                    EText(
                        text = buildString {
                            append(statusSymbol(uiStatus.status))
                            if (uiStatus.status == TerminalSessionStatus.RECONNECTING && uiStatus.attempt > 0) {
                                append(uiStatus.attempt)
                                append('/')
                                append(TerminalWebBridgeMaxAttempts)
                            }
                        },
                        fontSize = 14.sp,
                        color = statusColorForTerminal(uiStatus.status),
                        modifier = Modifier.padding(horizontal = Dimens.SpacingXs),
                    )
                    // 广播 📢（多会话同步输入）
                    EText(
                        text = "📢",
                        fontSize = 15.sp,
                        color = if (broadcastMode) p.accent else MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier
                            .clip(RoundedCornerShape(Dimens.ButtonRadius))
                            .clickable {
                                bridge?.setBroadcast(sid, !broadcastMode)
                            }
                            .padding(Dimens.SpacingSm),
                    )
                    // 查找
                    IconButton(onClick = { findBarVisible = !findBarVisible }) {
                        Icon(Icons.Filled.Search, contentDescription = stringResource(R.string.terminal_find))
                    }
                    // 菜单 ⋮
                    Box {
                        IconButton(onClick = { menuVisible = true }) {
                            Icon(Icons.Filled.MoreVert, contentDescription = stringResource(R.string.common_more))
                        }
                        DropdownMenu(expanded = menuVisible, onDismissRequest = { menuVisible = false }) {
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.terminal_menu_disconnect), maxLines = 1) },
                                onClick = { menuVisible = false; disconnectConfirm = true },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.terminal_menu_reconnect), maxLines = 1) },
                                onClick = { menuVisible = false; onReconnect(sid); bridge?.reconnect(sid) },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.terminal_menu_copy_mode), maxLines = 1) },
                                onClick = { menuVisible = false }, // 复制模式由 xterm 侧长按选择承载（E2）
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.terminal_menu_clear), maxLines = 1) },
                                onClick = { menuVisible = false; bridge?.clearScreen(sid) },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.terminal_menu_font_plus), maxLines = 1) },
                                onClick = { menuVisible = false; updateFontSize(fontSize + 1f) },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.terminal_menu_font_minus), maxLines = 1) },
                                onClick = { menuVisible = false; updateFontSize(fontSize - 1f) },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.terminal_menu_skin), maxLines = 1) },
                                onClick = { menuVisible = false; skinSheetVisible = true },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.terminal_menu_sftp), maxLines = 1) },
                                onClick = { menuVisible = false; onOpenSftp(sid) },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.terminal_menu_export), maxLines = 1) },
                                onClick = { menuVisible = false; onExportLog(sid) },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                        }
                    }
                }
                // 重连黄条（1/2/4/8/16s 上限 30s，共 5 次；顶栏黄条显示倒计时）
                AnimatedVisibility(visible = uiStatus.status == TerminalSessionStatus.RECONNECTING) {
                    Surface(color = p.warning.copy(alpha = 0.16f)) {
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingXs),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            ETextMetric(
                                text = uiStatus.detail ?: stringResource(R.string.terminal_reconnecting),
                                maxLines = 1,
                                fontSize = 12.sp,
                                color = p.warning,
                                modifier = Modifier.weight(1f),
                            )
                            TextButton(onClick = { onDisconnect(sid) }) {
                                EText(stringResource(R.string.common_cancel), maxLines = 1, color = p.warning)
                            }
                        }
                    }
                }
            }
        }

        // —— 终端区（WebView + xterm.js；手势 E2：双指缩放字号 / 下滑收键盘 / 长按选择复制） ——
        Box(
            modifier = Modifier
                .weight(1f)
                .fillMaxWidth()
                .pointerInput(Unit) {
                    awaitEachGesture {
                        awaitFirstDown(requireUnconsumed = false)
                        var prevDist = 0f
                        while (true) {
                            val event = awaitPointerEvent()
                            val pts = event.changes
                            if (pts.size >= 2) {
                                val d = hypot(
                                    (pts[0].position.x - pts[1].position.x),
                                    (pts[0].position.y - pts[1].position.y),
                                )
                                if (prevDist > 0f && d > 0f) {
                                    val zoom = d / prevDist
                                    if (abs(zoom - 1f) > 0.04f) {
                                        updateFontSize(fontSize * zoom)
                                    }
                                }
                                prevDist = d
                                pts.forEach { it.consume() }
                            }
                            if (pts.isEmpty() || pts.none { it.pressed }) break
                        }
                    }
                }
                .pointerInput(Unit) {
                    detectVerticalDragGestures { change, _ ->
                        // 下滑收起键盘（E2）
                        keyboard?.hide()
                    }
                },
        ) {
            HorizontalPager(
                state = pagerState,
                modifier = Modifier.fillMaxSize(),
            ) { page ->
                val sp = sessions.getOrNull(page) ?: sessionParams
                TerminalWebViewPane(params = sp, bridge = bridge, terminalBg = p.terminalBg)
            }
        }

        // —— 快捷命令 chips 行（默认前 5 条，可收起，横向滚动；用户自定义文本天然兼容四语） ——
        AnimatedVisibility(visible = chipsVisible) {
            LazyRow(
                contentPadding = PaddingValues(horizontal = Dimens.SpacingLg),
                horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm),
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = Dimens.SpacingXs),
            ) {
                items(quickCmds.take(5), key = { it.id }) { cmd ->
                    Surface(
                        shape = RoundedCornerShape(Dimens.PillRadius),
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        modifier = Modifier
                            .clip(RoundedCornerShape(Dimens.PillRadius))
                            .clickable { bridge?.writeToTerminal(sid, cmd.command + "\n") },
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.padding(horizontal = Dimens.SpacingMd, vertical = 6.dp),
                        ) {
                            EText(text = cmd.label, maxLines = 1, fontSize = 12.sp)
                            Spacer(Modifier.width(Dimens.SpacingXs))
                            EText(text = "▸", fontSize = 12.sp, color = p.accent)
                        }
                    }
                }
                item {
                    Surface(
                        shape = RoundedCornerShape(Dimens.PillRadius),
                        color = Color.Transparent,
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
                        modifier = Modifier
                            .clip(RoundedCornerShape(Dimens.PillRadius))
                            .clickable(onClick = onManageQuickCmds),
                    ) {
                        EText(
                            text = stringResource(R.string.terminal_manage_cmds),
                            maxLines = 1,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(horizontal = Dimens.SpacingMd, vertical = 6.dp),
                        )
                    }
                }
            }
        }

        // —— 辅助键条（E1：两页 pager，符号键不参与 i18n；键高 48dp ≥ 44dp 下限） ——
        AssistKeyBar(
            stickyCtrl = stickyCtrl,
            stickyAlt = stickyAlt,
            stickyShift = stickyShift,
            onModifierToggle = { m ->
                when (m) {
                    SpecialKeys.CTRL -> stickyCtrl = !stickyCtrl
                    SpecialKeys.ALT -> stickyAlt = !stickyAlt
                    SpecialKeys.SHIFT -> stickyShift = !stickyShift
                }
            },
            onKey = ::sendKey,
        )

        // —— 可选输入框模式（E10，Termius 式） ——
        AnimatedVisibility(visible = inputBoxMode) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm),
            ) {
                OutlinedTextField(
                    value = draftCmd,
                    onValueChange = { draftCmd = it },
                    singleLine = true,
                    placeholder = {
                        EText(stringResource(R.string.terminal_input_hint), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    },
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(Dimens.PillRadius),
                )
                Spacer(Modifier.width(Dimens.SpacingSm))
                Surface(
                    shape = RoundedCornerShape(Dimens.ButtonRadius),
                    color = p.accent,
                    modifier = Modifier
                        .height(Dimens.BtnPrimaryHeight)
                        .clip(RoundedCornerShape(Dimens.ButtonRadius))
                        .clickable {
                            if (draftCmd.isNotBlank()) {
                                bridge?.writeToTerminal(sid, draftCmd + "\n")
                                draftCmd = ""
                            }
                        },
                ) {
                    Box(
                        contentAlignment = Alignment.Center,
                        modifier = Modifier.padding(horizontal = Dimens.SpacingLg),
                    ) {
                        EText(stringResource(R.string.terminal_send), maxLines = 1, color = Color.White)
                    }
                }
            }
        }

        // —— 查找条（xterm search addon 经桥） ——
        AnimatedVisibility(visible = findBarVisible) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm),
            ) {
                OutlinedTextField(
                    value = findQuery,
                    onValueChange = { findQuery = it },
                    singleLine = true,
                    placeholder = {
                        EText(stringResource(R.string.terminal_find_hint), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    },
                    modifier = Modifier.weight(1f),
                    shape = RoundedCornerShape(Dimens.PillRadius),
                )
                IconButton(onClick = { bridge?.findInPage(sid, findQuery, next = false) }) {
                    Icon(Icons.Filled.KeyboardArrowLeft, contentDescription = stringResource(R.string.common_prev))
                }
                IconButton(onClick = { bridge?.findInPage(sid, findQuery, next = true) }) {
                    Icon(Icons.Filled.KeyboardArrowRight, contentDescription = stringResource(R.string.common_next))
                }
                IconButton(onClick = { findBarVisible = false }) {
                    Icon(Icons.Filled.Close, contentDescription = stringResource(R.string.common_close))
                }
            }
        }

        // —— 底部工具行：chips 开合 / 输入框模式切换 ——
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingXs),
        ) {
            EText(
                text = (if (chipsVisible) "▾ " else "▸ ") + stringResource(R.string.terminal_quick_cmds),
                maxLines = 1,
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier
                    .clip(RoundedCornerShape(Dimens.ButtonRadius))
                    .clickable { chipsVisible = !chipsVisible }
                    .padding(horizontal = Dimens.SpacingSm, vertical = 6.dp),
            )
            Spacer(Modifier.weight(1f))
            EText(
                text = stringResource(R.string.terminal_input_mode),
                maxLines = 1,
                fontSize = 12.sp,
                color = if (inputBoxMode) p.accent else MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier
                    .clip(RoundedCornerShape(Dimens.ButtonRadius))
                    .clickable { inputBoxMode = !inputBoxMode }
                    .padding(horizontal = Dimens.SpacingSm, vertical = 6.dp),
            )
        }
    }

    // —— 会话切换抽屉（▾：活跃会话卡片列表 + 新建连接快捷位） ——
    if (drawerVisible) {
        ModalBottomSheet(
            onDismissRequest = { drawerVisible = false },
            sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        ) {
            LazyColumn(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = Dimens.SpacingLg),
                verticalArrangement = Arrangement.spacedBy(Dimens.SpacingSm),
            ) {
                items(sessions, key = { it.sessionId }) { sp ->
                    val st = bridge?.observeStatus(sp.sessionId)?.collectAsState()?.value
                        ?: TerminalUiStatus(TerminalSessionStatus.DISCONNECTED, null)
                    Surface(
                        shape = RoundedCornerShape(Dimens.CardRadius),
                        color = if (sp.sessionId == sid) p.accent.copy(alpha = 0.12f)
                        else MaterialTheme.colorScheme.surfaceVariant,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(Dimens.CardRadius))
                            .clickable {
                                drawerVisible = false
                                val idx = sessions.indexOfFirst { it.sessionId == sp.sessionId }
                                if (idx >= 0) scope.launch { pagerState.scrollToPage(idx) }
                                onSwitchSession(sp.sessionId)
                            },
                    ) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            modifier = Modifier.padding(Dimens.SpacingMd),
                        ) {
                            EText(
                                text = statusSymbol(st.status),
                                fontSize = 13.sp,
                                color = statusColorForTerminal(st.status),
                            )
                            Spacer(Modifier.width(Dimens.SpacingMd))
                            Column(modifier = Modifier.weight(1f)) {
                                EText(text = sp.title, maxLines = 1, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                                EText(
                                    text = sp.subtitle,
                                    maxLines = 1,
                                    fontSize = 12.sp,
                                    tabular = true,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            ETextMetric(
                                text = "—", // 延迟由 bridge 状态流扩展承载
                                maxLines = 1,
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }
                item {
                    Surface(
                        shape = RoundedCornerShape(Dimens.CardRadius),
                        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outline),
                        color = Color.Transparent,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(Dimens.CardRadius))
                            .clickable { drawerVisible = false; onNewConnection() },
                    ) {
                        EText(
                            text = stringResource(R.string.terminal_new_connection),
                            maxLines = 1,
                            fontSize = 14.sp,
                            color = p.accent,
                            modifier = Modifier.padding(Dimens.SpacingMd),
                        )
                    }
                }
            }
            Spacer(Modifier.height(Dimens.SpacingXl))
        }
    }

    // —— 终端皮肤选择（Windows 同五套：Dracula/纯黑/Solarized/浅色/Matrix） ——
    if (skinSheetVisible) {
        val currentSkin by settings.terminalSkin.collectAsState()
        ModalBottomSheet(onDismissRequest = { skinSheetVisible = false }) {
            Column(modifier = Modifier.padding(horizontal = Dimens.SpacingLg)) {
                EText(
                    stringResource(R.string.terminal_menu_skin),
                    maxLines = 1,
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Spacer(Modifier.height(Dimens.SpacingMd))
                cn.easyssh.app.ui.TerminalSkin.values().forEach { skin ->
                    Surface(
                        shape = RoundedCornerShape(Dimens.ButtonRadius),
                        color = if (currentSkin == skin.skinName) p.accent.copy(alpha = 0.12f)
                        else Color.Transparent,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(Dimens.ButtonRadius))
                            .clickable {
                                scope.launch { settings.setTerminalSkin(skin.skinName) }
                                skinSheetVisible = false
                            },
                    ) {
                        EText(
                            text = skin.skinName,
                            maxLines = 1,
                            fontSize = 14.sp,
                            modifier = Modifier.padding(Dimens.SpacingMd),
                        )
                    }
                    Spacer(Modifier.height(Dimens.SpacingXs))
                }
                Spacer(Modifier.height(Dimens.SpacingXl))
            }
        }
    }

    // —— 断开二次确认（危险操作红字） ——
    if (disconnectConfirm) {
        AlertDialog(
            onDismissRequest = { disconnectConfirm = false },
            title = {
                EText(
                    stringResource(R.string.terminal_disconnect_title),
                    maxLines = 2,
                    fontWeight = FontWeight.SemiBold,
                )
            },
            text = { EText(stringResource(R.string.terminal_disconnect_text, sessionParams.title), maxLines = 4) },
            confirmButton = {
                TextButton(onClick = {
                    disconnectConfirm = false
                    onDisconnect(sid)
                    bridge?.closeSession(sid)
                }) {
                    EText(stringResource(R.string.terminal_menu_disconnect), maxLines = 1, color = p.danger)
                }
            },
            dismissButton = {
                TextButton(onClick = { disconnectConfirm = false }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }
}

private fun statusSymbol(status: TerminalSessionStatus): String = when (status) {
    TerminalSessionStatus.CONNECTED -> "●"
    TerminalSessionStatus.RECONNECTING -> "◐"
    TerminalSessionStatus.FINGERPRINT_WARN -> "▲"
    TerminalSessionStatus.DISCONNECTED -> "○"
}

/** H3 重连总次数（徽章 ◐n/5；与 TerminalWebBridge.RECONNECT_MAX_ATTEMPTS 同值） */
private const val TerminalWebBridgeMaxAttempts = 5

/** WebView 面板：只创建 WebView（底色/图层），loadUrl/settings/jsInterface/webViewClient
 *  全部收敛到 TerminalWebBridge.onWebViewReady 单点——修复双重 loadUrl 导致页面加载两遍、
 *  二遍后 xterm 上下文重建首屏输出丢失的缺陷。 */
@Composable
private fun TerminalWebViewPane(
    params: TerminalSessionParams,
    bridge: TerminalBridge?,
    terminalBg: Color,
) {
    AndroidView(
        modifier = Modifier.fillMaxSize(),
        factory = { ctx ->
            WebView(ctx).apply {
                setLayerType(View.LAYER_TYPE_HARDWARE, null)
                setBackgroundColor(terminalBg.toArgb())
                // 单点接线：桥内完成 settings/webViewClient/addJavascriptInterface/loadUrl 一次
                bridge?.onWebViewReady(params.sessionId, this)
            }
        },
    )
}

/** E1 辅助键条：两页 pager（主键区 + F 区）+ 页指示点；修饰键粘滞高亮 */
@Composable
private fun AssistKeyBar(
    stickyCtrl: Boolean,
    stickyAlt: Boolean,
    stickyShift: Boolean,
    onModifierToggle: (String) -> Unit,
    onKey: (String) -> Unit,
) {
    val p = LocalEasySshPalette.current
    val pagerState = rememberPagerState(pageCount = { 2 })
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .background(MaterialTheme.colorScheme.surface),
    ) {
        HorizontalPager(state = pagerState, modifier = Modifier.fillMaxWidth()) { page ->
            val keys = if (page == 0) SpecialKeys.PAGE_MAIN else SpecialKeys.PAGE_F
            LazyRow(
                contentPadding = PaddingValues(horizontal = Dimens.SpacingSm),
                horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingXs),
                modifier = Modifier.fillMaxWidth(),
            ) {
                items(keys.size) { i ->
                    val k = keys[i]
                    KeyCap(
                        label = displayKeyLabel(k),
                        highlighted = (k == SpecialKeys.CTRL && stickyCtrl) ||
                            (k == SpecialKeys.ALT && stickyAlt) ||
                            (k == SpecialKeys.SHIFT && stickyShift),
                        accent = p.accent,
                        onClick = {
                            when (k) {
                                SpecialKeys.CTRL -> onModifierToggle(SpecialKeys.CTRL)
                                SpecialKeys.ALT -> onModifierToggle(SpecialKeys.ALT)
                                SpecialKeys.SHIFT -> onModifierToggle(SpecialKeys.SHIFT)
                                else -> onKey(k)
                            }
                        },
                    )
                }
            }
        }
        Row(
            horizontalArrangement = Arrangement.Center,
            modifier = Modifier
                .fillMaxWidth()
                .padding(vertical = Dimens.SpacingXs),
        ) {
            repeat(2) { idx ->
                Box(
                    modifier = Modifier
                        .padding(horizontal = Dimens.SpacingXs)
                        .size(6.dp)
                        .clip(CircleShape)
                        .background(
                            if (pagerState.currentPage == idx) p.accent
                            else MaterialTheme.colorScheme.outline
                        ),
                )
            }
        }
    }
}

@Composable
private fun KeyCap(
    label: String,
    highlighted: Boolean,
    accent: Color,
    onClick: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(Dimens.ButtonRadius),
        color = if (highlighted) accent.copy(alpha = 0.28f) else MaterialTheme.colorScheme.surfaceVariant,
        border = if (highlighted) BorderStroke(1.dp, accent) else null,
        modifier = Modifier
            .defaultMinSize(minWidth = Dimens.TouchTargetMin)
            .height(48.dp)
            .clip(RoundedCornerShape(Dimens.ButtonRadius))
            .clickable(onClick = onClick),
    ) {
        Box(
            contentAlignment = Alignment.Center,
            modifier = Modifier.padding(horizontal = Dimens.SpacingSm),
        ) {
            EText(
                text = label,
                maxLines = 1,
                tabular = true,
                fontSize = 12.sp,
                color = if (highlighted) accent else MaterialTheme.colorScheme.onSurface,
            )
        }
    }
}

/** 符号键显示标签（纯符号/专名，不参与 i18n，§5.4.3.5） */
private fun displayKeyLabel(k: String): String = when (k) {
    SpecialKeys.PGUP -> "PgUp"
    SpecialKeys.PGDN -> "PgDn"
    SpecialKeys.HOME -> "Home"
    SpecialKeys.END -> "End"
    "CTRL_C" -> "Ctrl C"
    "CTRL_V" -> "Ctrl V"
    "CTRL_Z" -> "Ctrl Z"
    else -> k
}
