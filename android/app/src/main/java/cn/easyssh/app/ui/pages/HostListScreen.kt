package cn.easyssh.app.ui.pages

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Edit
import androidx.compose.material.icons.filled.Place
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.ui.platform.LocalContext
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.easyssh.app.R
import cn.easyssh.app.ui.ConfirmDialog
import cn.easyssh.app.ui.Dimens
import cn.easyssh.app.ui.EText
import cn.easyssh.app.ui.LabelPalette
import cn.easyssh.app.ui.LocalEasySshPalette
import cn.easyssh.app.ui.LocalHostStore
import cn.easyssh.app.ui.LocalSettingsStore
import cn.easyssh.app.ui.SshHost
import cn.easyssh.app.ui.StatusDot
import cn.easyssh.app.ui.formatLatency
import cn.easyssh.app.ui.statusColor
import cn.easyssh.app.ui.viewmodel.HostListViewModel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext

/**
 * §6.1 主机列表（首页）：顶栏（搜索/扫码接力/新建）+ 分组胶囊横滚 +
 * 会话卡片（3dp 颜色条/三行文本/延迟徽章固定宽/状态点）+ 长按动作面板 + FAB。
 *
 * 签名固定（ad-found 接线）：
 *   HostListScreen(onConnect = { id -> nav terminal/id },
 *                  onEdit = { id -> nav hostEdit?hostId=id })
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun HostListScreen(
    onConnect: (String) -> Unit,
    onEdit: (String?) -> Unit,
    onScanImport: () -> Unit = {},
    onQueryLocation: (String) -> Unit = {},
) {
    val store = LocalHostStore.current
    val settings = LocalSettingsStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()
    val vm = remember { HostListViewModel(store) }

    val hosts by vm.filtered.collectAsState()
    val groups by vm.groups.collectAsState()
    val selectedGroup by vm.selectedGroup.collectAsState()
    val query by vm.query.collectAsState()
    val latencyBadgeEnabled by settings.latencyBadgeEnabled.collectAsState()
    // §6.1 下拉刷新=批量测活开关（默认 false，来自既有 settings store）
    val pullToRefreshEnabled by settings.pullToRefreshEnabled.collectAsState()

    var searchOpen by rememberSaveable { mutableStateOf(false) }
    var menuForHost by remember { mutableStateOf<SshHost?>(null) }
    var deleteTarget by remember { mutableStateOf<SshHost?>(null) }

    // —— §6.1 下拉刷新批量测活：结果只落在 UI 本地 Map（不新增持久化字段、不改存储层） ——
    var refreshing by remember { mutableStateOf(false) }
    var probeResults by remember { mutableStateOf<Map<String, Int>>(emptyMap()) }

    fun runProbe() {
        // 关闭时（默认）：下拉仅 UI 回弹，不发任何探测
        if (!pullToRefreshEnabled || refreshing) return
        refreshing = true
        scope.launch {
            probeResults = probeHostsBatch(hosts)
            refreshing = false
        }
    }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                title = {
                    EText(text = "EasySSH", fontSize = 18.sp, fontWeight = FontWeight.Bold, maxLines = 1)
                },
                actions = {
                    IconButton(onClick = { searchOpen = !searchOpen }) {
                        Icon(Icons.Filled.Search, contentDescription = stringResource(R.string.common_search))
                    }
                    IconButton(onClick = onScanImport) {
                        Icon(Icons.Filled.Refresh, contentDescription = stringResource(R.string.host_scan_import))
                    }
                    IconButton(onClick = { onEdit(null) }) {
                        Icon(Icons.Filled.Add, contentDescription = stringResource(R.string.host_new))
                    }
                },
            )
        },
        floatingActionButton = {
            FloatingActionButton(
                onClick = { onEdit(null) },
                containerColor = p.accent,
            ) {
                Icon(Icons.Filled.Add, contentDescription = stringResource(R.string.host_new))
            }
        },
    ) { innerPadding ->
        Column(modifier = Modifier.padding(innerPadding)) {
            // 搜索框（主机/名称/备注模糊匹配）
            androidx.compose.animation.AnimatedVisibility(visible = searchOpen) {
                OutlinedTextField(
                    value = query,
                    onValueChange = vm::setQuery,
                    singleLine = true,
                    placeholder = {
                        EText(stringResource(R.string.host_search_hint), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    },
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingXs),
                    shape = RoundedCornerShape(Dimens.PillRadius),
                )
            }

            // 分组胶囊横滚（宽度由内容撑开，§5.5 禁止预设中文 4 字宽）
            LazyRow(
                contentPadding = PaddingValues(horizontal = Dimens.SpacingLg),
                horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm),
                modifier = Modifier.padding(vertical = Dimens.SpacingSm),
            ) {
                item {
                    cn.easyssh.app.ui.GroupPill(
                        label = stringResource(R.string.common_all),
                        selected = selectedGroup == null,
                        onClick = { vm.selectGroup(null) },
                    )
                }
                items(groups) { g ->
                    cn.easyssh.app.ui.GroupPill(
                        label = g,
                        selected = selectedGroup == g,
                        onClick = { vm.selectGroup(if (selectedGroup == g) null else g) },
                    )
                }
            }

            // 测活提示行（探测中 / 上次结果计数），不占列表交互区
            val probedCount = probeResults.size
            val onlineCount = probeResults.count { it.value > 0 }
            if (refreshing || probedCount > 0) {
                EText(
                    text = if (refreshing) {
                        stringResource(R.string.hostlist_refresh_probing)
                    } else {
                        stringResource(R.string.hostlist_refresh_done, probedCount, onlineCount)
                    },
                    maxLines = 1,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingXs),
                )
            }

            // 会话卡片列表（下拉刷新 = 批量测活，默认关；关闭时手势仅回弹不探测）
            PullToRefreshBox(
                isRefreshing = refreshing,
                onRefresh = { runProbe() },
                modifier = Modifier.fillMaxSize(),
            ) {
                LazyColumn(
                    modifier = Modifier.fillMaxSize(),
                    contentPadding = PaddingValues(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm),
                    verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
                ) {
                    items(hosts, key = { it.id }) { host ->
                        HostCard(
                            host = host,
                            latencyBadgeEnabled = latencyBadgeEnabled,
                            latencyOverride = probeResults[host.id],
                            onClick = { onConnect(host.id) },
                            onLongClick = { menuForHost = host },
                        )
                    }
                    if (hosts.isEmpty()) {
                        item {
                            EText(
                                text = stringResource(R.string.host_empty),
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .padding(Dimens.SpacingXl),
                                textAlign = TextAlign.Center,
                            )
                        }
                    }
                }
            }
        }
    }

    // 长按动作面板：连接 · 克隆 · 编辑 · 归属地 · 删除（条目 ≥48vp，图标列 24vp）
    val actionHost = menuForHost
    if (actionHost != null) {
        DropdownMenu(
            expanded = true,
            onDismissRequest = { menuForHost = null },
        ) {
            DropdownMenuItem(
                text = { EText(stringResource(R.string.action_connect), maxLines = 1) },
                leadingIcon = {
                    Icon(Icons.Filled.PlayArrow, contentDescription = null, modifier = Modifier.size(Dimens.ActionIconColumn))
                },
                onClick = { menuForHost = null; onConnect(actionHost.id) },
                modifier = Modifier.height(Dimens.ActionItemHeight),
            )
            DropdownMenuItem(
                text = { EText(stringResource(R.string.action_clone), maxLines = 1) },
                leadingIcon = {
                    Icon(Icons.Filled.Refresh, contentDescription = null, modifier = Modifier.size(Dimens.ActionIconColumn))
                },
                onClick = {
                    menuForHost = null
                    scope.launch { vm.clone(actionHost.id) }
                },
                modifier = Modifier.height(Dimens.ActionItemHeight),
            )
            DropdownMenuItem(
                text = { EText(stringResource(R.string.action_edit), maxLines = 1) },
                leadingIcon = {
                    Icon(Icons.Filled.Edit, contentDescription = null, modifier = Modifier.size(Dimens.ActionIconColumn))
                },
                onClick = { menuForHost = null; onEdit(actionHost.id) },
                modifier = Modifier.height(Dimens.ActionItemHeight),
            )
            DropdownMenuItem(
                text = { EText(stringResource(R.string.action_lookup_location), maxLines = 1) },
                leadingIcon = {
                    Icon(Icons.Filled.Place, contentDescription = null, modifier = Modifier.size(Dimens.ActionIconColumn))
                },
                onClick = { menuForHost = null; onQueryLocation(actionHost.id) },
                modifier = Modifier.height(Dimens.ActionItemHeight),
            )
            DropdownMenuItem(
                text = {
                    EText(
                        stringResource(R.string.action_delete),
                        maxLines = 1,
                        color = p.danger,
                    )
                },
                leadingIcon = {
                    Icon(
                        Icons.Filled.Delete,
                        contentDescription = null,
                        tint = p.danger,
                        modifier = Modifier.size(Dimens.ActionIconColumn),
                    )
                },
                onClick = { menuForHost = null; deleteTarget = actionHost },
                modifier = Modifier.height(Dimens.ActionItemHeight),
            )
        }
    }

    // 删除红字二次确认（§6.7 危险操作）
    val delTarget = deleteTarget
    if (delTarget != null) {
        ConfirmDialog(
            title = stringResource(R.string.host_delete_title),
            text = stringResource(R.string.host_delete_text, delTarget.name),
            confirmText = stringResource(R.string.action_delete),
            dismissText = stringResource(R.string.common_cancel),
            onConfirm = {
                deleteTarget = null
                scope.launch { vm.delete(delTarget.id) }
            },
            onDismiss = { deleteTarget = null },
            danger = true,
        )
    }
}

/** 会话卡片：3dp 颜色条 / 三行独立文本各 maxLines=1 / 右侧延迟徽章固定宽 / 状态点 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun HostCard(
    host: SshHost,
    latencyBadgeEnabled: Boolean,
    /** 下拉刷新测活结果（本地 Map，-1 = 探测失败；null = 本次未探测，回退 host.latencyMs） */
    latencyOverride: Int? = null,
    onClick: () -> Unit,
    onLongClick: () -> Unit,
) {
    val p = LocalEasySshPalette.current
    val labelColor = LabelPalette.colorAt(host.labelColorIndex)
    Surface(
        shape = RoundedCornerShape(Dimens.CardRadius),
        color = MaterialTheme.colorScheme.surfaceVariant,
        shadowElevation = 1.dp,
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(Dimens.CardRadius))
            .combinedClickable(onClick = onClick, onLongClick = onLongClick),
    ) {
        Row(modifier = Modifier.height(IntrinsicSize.Min)) {
            // 左侧 3dp 颜色标签条（Windows 六色标签盘）
            Box(
                modifier = Modifier
                    .width(Dimens.ColorBarWidth)
                    .fillMaxHeight()
                    .background(labelColor ?: Color.Transparent),
            )
            Column(
                modifier = Modifier
                    .weight(1f)
                    .padding(horizontal = Dimens.SpacingMd, vertical = Dimens.SpacingMd),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    EText(
                        text = host.name,
                        modifier = Modifier.weight(1f),
                        maxLines = 1,
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Spacer(Modifier.width(Dimens.SpacingSm))
                    StatusDot(color = statusColor(host.status))
                }
                Spacer(Modifier.height(2.dp))
                EText(
                    text = "${host.username}@${host.host}:${host.port}",
                    maxLines = 1,
                    fontSize = 13.sp,
                    tabular = true,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (host.comment.isNotBlank()) {
                    Spacer(Modifier.height(2.dp))
                    EText(
                        text = stringResource(R.string.host_comment_prefix) + host.comment,
                        maxLines = 1,
                        fontSize = 12.sp,
                        color = p.textMuted,
                    )
                }
            }
            // 右侧延迟徽章：固定宽 + 垂直居中，不与文本抢位（§5.5）
            if (latencyBadgeEnabled) {
                // 测活结果优先（-1 = 失败 → 显示未测态 + 危险色），否则回退存储层 latencyMs
                val shownLatency: Int? = when {
                    latencyOverride == null -> host.latencyMs
                    latencyOverride < 0 -> null
                    else -> latencyOverride
                }
                Box(
                    modifier = Modifier
                        .align(Alignment.CenterVertically)
                        .padding(Dimens.SpacingMd),
                ) {
                    cn.easyssh.app.ui.FixedBadge(
                        text = formatLatency(shownLatency),
                        color = when {
                            latencyOverride != null && latencyOverride < 0 -> p.danger
                            shownLatency == null -> p.textMuted
                            shownLatency < 100 -> p.success
                            shownLatency < 300 -> p.warning
                            else -> p.danger
                        },
                    )
                }
            }
        }
    }
}

/**
 * E6 扫码接力导入弹层：粘贴 `easyssh://handoff?...`（或由外部扫码器写入剪贴板）→ 解析 → 保存并连接。
 * 说明：二维码里不含密码（设计 §2.2.3），保存后仍需首次连接时输入凭据。
 *
 * P1-4：
 * - 弹层全部文案走 `R.string.handoff_*`（四语），原先 7 处硬编码中文；
 * - 回调改为回传**整份 [cn.easyssh.app.bridge.Handoff.Draft]**，不再只挑 5 个字符串
 *   （原签名丢了 `auth` / `hasToken` → 二维码里 auth=key 的用户导入后静默变口令认证）。
 * - 按钮「保存并连接」由宿主接线到 `Routes.terminalHost(...)`，真的建立连接。
 */
@Composable
fun HandoffImportDialog(
    onDismiss: () -> Unit,
    onImported: (cn.easyssh.app.bridge.Handoff.Draft) -> Unit,
) {
    val ctx = LocalContext.current
    val clipboard = ctx.getSystemService(android.content.ClipboardManager::class.java)
    var text by remember { mutableStateOf("") }
    var msg by remember { mutableStateOf("") }
    var draft by remember { mutableStateOf<cn.easyssh.app.bridge.Handoff.Draft?>(null) }

    // 文案在组合期一次性取好（parseNow 是普通函数，不能再调 stringResource）
    val parsedText = stringResource(R.string.handoff_parsed)
    val parsedWithTokenText = stringResource(R.string.handoff_parsed_with_token)
    val errEmptyText = stringResource(R.string.handoff_err_empty)
    val errSchemeText = stringResource(R.string.handoff_err_scheme)
    val errActionText = stringResource(R.string.handoff_err_action)
    val errHostText = stringResource(R.string.handoff_err_host)

    fun parseNow(v: String) {
        when (val r = cn.easyssh.app.bridge.Handoff.parse(v)) {
            is cn.easyssh.app.bridge.Handoff.HandoffResult.Ok -> {
                draft = r.draft
                msg = if (r.draft.hasToken) parsedWithTokenText else parsedText
            }
            is cn.easyssh.app.bridge.Handoff.HandoffResult.Bad -> {
                draft = null
                msg = when (r.reason) {
                    "empty" -> errEmptyText
                    "scheme" -> errSchemeText
                    "action" -> errActionText
                    else -> errHostText
                }
            }
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { EText(stringResource(R.string.host_scan_import)) },
        text = {
            Column(Modifier.fillMaxWidth()) {
                OutlinedTextField(
                    value = text,
                    onValueChange = { text = it },
                    modifier = Modifier.fillMaxWidth(),
                    // 协议示例串，不翻译
                    label = { EText("easyssh://handoff?…", maxLines = 1) },
                    maxLines = 3,
                )
                Spacer(Modifier.height(Dimens.SpacingXs))
                Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingXs)) {
                    SmallAction(stringResource(R.string.handoff_btn_paste)) {
                        val clip = clipboard?.primaryClip
                        val s = if (clip != null && clip.itemCount > 0) {
                            clip.getItemAt(0).coerceToText(ctx).toString()
                        } else {
                            ""
                        }
                        text = s
                        parseNow(s)
                    }
                    SmallAction(stringResource(R.string.handoff_btn_parse)) { parseNow(text) }
                }
                val d = draft
                if (d != null) {
                    Spacer(Modifier.height(Dimens.SpacingXs))
                    EText("${d.name}  ${d.user}@${d.host}:${d.port}", maxLines = 1)
                    if (d.fingerprint.isNotEmpty()) {
                        EText(stringResource(R.string.handoff_fingerprint, d.fingerprint), maxLines = 1)
                    }
                }
                if (msg.isNotEmpty()) {
                    Spacer(Modifier.height(Dimens.SpacingXs))
                    EText(msg, maxLines = 2)
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = draft != null,
                onClick = {
                    val d = draft ?: return@TextButton
                    onImported(d)
                },
            ) { EText(stringResource(R.string.handoff_btn_save_and_connect), maxLines = 1) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { EText(stringResource(R.string.common_cancel), maxLines = 1) }
        },
    )
}

@Composable
private fun SmallAction(label: String, onClick: () -> Unit) {
    TextButton(onClick = onClick) { EText(label, maxLines = 1) }
}

// ————————————————— §6.1 下拉刷新 = 批量测活（默认关，省流量） —————————————————

/** 单批最多同时进行的 TCP connect 数量（有界并发上限） */
internal const val PROBE_MAX_CONCURRENCY = 8

/** 单台探测超时（ms） */
internal const val PROBE_TIMEOUT_MS = 3000

/** 单批最多探测台数：只测当前列表前 N 台，避免长列表一次性扫全网 */
internal const val PROBE_MAX_HOSTS = 20

/**
 * 单台主机连通性探测：只做 TCP connect（不发凭据、不做协议握手，等价 nc -z）。
 * 成功返回握手耗时 ms；失败/超时/解析失败返回 -1。
 */
internal suspend fun probeTcpLatency(
    host: String,
    port: Int,
    timeoutMs: Int = PROBE_TIMEOUT_MS,
): Int = withContext(Dispatchers.IO) {
    val startedAt = System.currentTimeMillis()
    try {
        java.net.Socket().use { socket ->
            socket.connect(java.net.InetSocketAddress(host, port), timeoutMs)
        }
        (System.currentTimeMillis() - startedAt).toInt()
    } catch (cancel: CancellationException) {
        throw cancel
    } catch (e: Exception) {
        -1
    }
}

/**
 * 批量探测（并行 + 有界并发）：取当前列表前 [PROBE_MAX_HOSTS] 台，
 * 最多 [PROBE_MAX_CONCURRENCY] 条 connect 同时在跑。返回 hostId → 延迟 ms（失败 -1）。
 */
internal suspend fun probeHostsBatch(hosts: List<SshHost>): Map<String, Int> {
    val batch = hosts.take(PROBE_MAX_HOSTS)
    if (batch.isEmpty()) return emptyMap()
    val gate = Semaphore(PROBE_MAX_CONCURRENCY)
    return coroutineScope {
        batch.map { h ->
            async { h.id to gate.withPermit { probeTcpLatency(h.host, h.port) } }
        }.awaitAll().toMap()
    }
}
