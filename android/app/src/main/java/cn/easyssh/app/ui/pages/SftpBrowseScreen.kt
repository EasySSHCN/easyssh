package cn.easyssh.app.ui.pages

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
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
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.easyssh.app.R
import cn.easyssh.app.ui.Dimens
import cn.easyssh.app.ui.EText
import cn.easyssh.app.ui.ETextMetric
import cn.easyssh.app.ui.FileEntry
import cn.easyssh.app.ui.LocalEasySshPalette
import cn.easyssh.app.ui.LocalHostStore
import cn.easyssh.app.ui.LocalSftpBridge
import cn.easyssh.app.ui.LocalTransferStore
import cn.easyssh.app.ui.TransferState
import cn.easyssh.app.ui.formatBytes
import cn.easyssh.app.ui.formatSpeed
import kotlinx.coroutines.launch

/**
 * §6.4 传输：本地⇄远程 上下双面板 + 常驻队列条 + 长按动作面板。
 *
 * 签名固定（ad-found 接线）：
 *   SftpBrowseScreen(onOpenQueue = { nav transferQueue }, onNeedSession = { switchTab(hosts) })
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SftpBrowseScreen(
    onOpenQueue: () -> Unit,
    onNeedSession: () -> Unit = {},
) {
    val store = LocalHostStore.current
    val sftp = LocalSftpBridge.current
    val transferStore = LocalTransferStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()

    val hosts by store.hosts.collectAsState()
    val tasks by transferStore.tasks.collectAsState()
    // 活跃会话双保险：HostStore.status 回写有异步时差（且可能被吞），registry 是连接事实权威源。
    // registry 变化不驱动 compose，用 1.5s 轻量 tick 合并（SFTP 页轮询成本可忽略）。
    var registryTick by remember { mutableStateOf(0) }
    LaunchedEffect(Unit) {
        while (true) {
            kotlinx.coroutines.delay(1500)
            registryTick++
        }
    }
    val activeIds = remember(registryTick) { cn.easyssh.app.bridge.SshBridge.activeSessionIds() }
    val activeSessions = hosts.filter {
        it.status == cn.easyssh.app.ui.HostStatus.CONNECTED || it.id in activeIds
    }

    var sessionId by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(activeSessions, registryTick) {
        if (sessionId == null || activeSessions.none { it.id == sessionId }) {
            sessionId = activeSessions.firstOrNull()?.id
        }
    }

    var localDir by rememberSaveable { mutableStateOf("/") }
    var remoteDir by rememberSaveable { mutableStateOf("/") }
    val localEntries by sftp.observeLocal(localDir).collectAsState()
    val remoteEntries by sftp.observeRemote(sessionId ?: "", remoteDir).collectAsState()

    // —— 动作对话框状态 ——
    var menuEntry by remember { mutableStateOf<Pair<FileEntry, Boolean>?>(null) } // entry to isLocal
    var renameTarget by remember { mutableStateOf<Pair<FileEntry, Boolean>?>(null) }
    var deleteTarget by remember { mutableStateOf<Pair<FileEntry, Boolean>?>(null) }
    var deleteRecursive by remember { mutableStateOf(false) }
    var propTarget by remember { mutableStateOf<FileEntry?>(null) }
    var propStat by remember { mutableStateOf<String?>(null) }
    var sftpError by remember { mutableStateOf<String?>(null) }
    var mkdirDialog by remember { mutableStateOf(false) }
    var newName by rememberSaveable { mutableStateOf("") }
    var mkdirName by rememberSaveable { mutableStateOf("") }

    fun runCatchingSftp(block: suspend () -> Unit) {
        scope.launch {
            try {
                block()
            } catch (e: Exception) {
                // C-01：暂停/取消（TRANSFER_CANCELED）不是故障——任务在队列页显示「已暂停」，
                // `.part` 保留可续传，这里不弹错误遮屏。
                if (cn.easyssh.app.bridge.SshBridge.isTransferCanceled(e)) {
                    android.util.Log.i("easyssh-ssh", "sftp transfer paused: ${e.message}")
                } else {
                    sftpError = e.message ?: e.toString()
                }
            }
        }
    }

    val sid = sessionId
    LaunchedEffect(sid, remoteDir) {
        if (sid != null) {
            // 远端列目录失败不再静默（空列表无提示难排查）：错误进 sftpError 弹窗
            android.util.Log.d("easyssh-ssh", "sftp auto-list sid=$sid dir=$remoteDir")
            try {
                sftp.listRemote(sid, remoteDir)
            } catch (e: Exception) {
                android.util.Log.w("easyssh-ssh", "sftp auto-list FAILED sid=$sid: ${e.message}")
                sftpError = e.message ?: e.toString()
            }
        }
    }

    Column(modifier = Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        // 顶栏：标题 + 当前会话选择
        Surface(color = MaterialTheme.colorScheme.surface) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(Dimens.BtnPrimaryHeight)
                    .padding(horizontal = Dimens.SpacingLg),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                EText(
                    text = stringResource(R.string.tab_transfer),
                    maxLines = 1,
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f),
                )
                SessionPicker(
                    sessions = activeSessions,
                    selectedId = sid,
                    onSelect = { sessionId = it },
                    onNeedSession = onNeedSession,
                )
            }
        }

        if (sid == null) {
            // 未连接提示（§4.1：先选择会话并引导主机 Tab）
            Surface(
                shape = RoundedCornerShape(Dimens.CardRadius),
                color = MaterialTheme.colorScheme.surfaceVariant,
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(Dimens.SpacingLg),
            ) {
                Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(Dimens.SpacingMd)) {
                    EText(
                        text = stringResource(R.string.sftp_need_session),
                        maxLines = 2,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                    OutlinedButton(
                        onClick = onNeedSession,
                        modifier = Modifier.height(Dimens.TouchTargetMin),
                    ) {
                        EText(stringResource(R.string.sftp_go_hosts), maxLines = 1)
                    }
                }
            }
        }

        // —— 上面板：本地（手机） ——
        FilePanel(
            title = stringResource(R.string.sftp_local),
            path = localDir,
            entries = localEntries,
            enabled = true,
            isLocal = true,
            onOpenDir = { localDir = joinPath(localDir, it) },
            onAction = { entry -> menuEntry = entry to true },
            onUp = { localDir = parentPath(localDir) },
            trailing = {
                TextButton(onClick = { sftp.refreshLocal(localDir) }) {
                    EText("🔄", maxLines = 1, fontSize = 14.sp)
                }
            },
        )

        // —— 下面板：远程 ——
        FilePanel(
            title = stringResource(R.string.sftp_remote),
            path = remoteDir,
            entries = remoteEntries,
            enabled = sid != null,
            isLocal = false,
            onOpenDir = { remoteDir = joinPath(remoteDir, it) },
            onAction = { entry -> menuEntry = entry to false },
            onUp = { remoteDir = parentPath(remoteDir) },
            trailing = {
                Row {
                    TextButton(onClick = {
                        if (sid != null) runCatchingSftp { sftp.listRemote(sid, remoteDir) }
                        else android.util.Log.w("easyssh-ssh", "sftp refresh clicked with no active session")
                    }) {
                        EText("🔄", maxLines = 1, fontSize = 14.sp)
                    }
                    TextButton(onClick = { mkdirDialog = true }) {
                        Icon(Icons.Filled.Add, contentDescription = stringResource(R.string.sftp_mkdir))
                    }
                }
            },
        )

        Spacer(Modifier.height(Dimens.SpacingSm))

        // —— 常驻队列条：[队列 n] ↑速率 ▓▓▓ 64% → 点击进队列页 ——
        val running = tasks.filter { it.state == TransferState.RUNNING || it.state == TransferState.PAUSED }
        val totalBytes = running.sumOf { it.totalBytes }.coerceAtLeast(1L)
        val doneBytes = running.sumOf { it.transferredBytes }
        val progress = (doneBytes.toDouble() / totalBytes).toFloat().coerceIn(0f, 1f)
        val speed = running.sumOf { it.speedBps }
        Surface(
            color = MaterialTheme.colorScheme.surface,
            shadowElevation = 8.dp,
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(topStart = Dimens.CardRadius, topEnd = Dimens.CardRadius))
                .clickable(onClick = onOpenQueue),
        ) {
            Column(modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    ETextMetric(
                        text = stringResource(R.string.sftp_queue_count, running.size),
                        maxLines = 1,
                        fontSize = 13.sp,
                        color = p.accent,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Spacer(Modifier.width(Dimens.SpacingMd))
                    ETextMetric(
                        text = formatSpeed(speed),
                        maxLines = 1,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Spacer(Modifier.weight(1f))
                    ETextMetric(
                        text = "${(progress * 100).toInt()}%",
                        maxLines = 1,
                        fontSize = 12.sp,
                        tabular = true,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Spacer(Modifier.height(Dimens.SpacingXs))
                LinearProgressIndicator(
                    progress = { progress },
                    modifier = Modifier.fillMaxWidth().height(4.dp),
                )
            }
        }
    }

    // —— 长按动作面板（本地/远程差异条目） ——
    val action = menuEntry
    if (action != null) {
        val (entry, isLocal) = action
        DropdownMenu(expanded = true, onDismissRequest = { menuEntry = null }) {
            if (isLocal) {
                DropdownMenuItem(
                    text = { EText(stringResource(R.string.sftp_upload), maxLines = 1) },
                    onClick = {
                        menuEntry = null
                        if (sid != null) runCatchingSftp { sftp.upload(sid, joinPath(localDir, entry.name), remoteDir) }
                    },
                    modifier = Modifier.height(Dimens.ActionItemHeight),
                )
            } else {
                DropdownMenuItem(
                    text = { EText(stringResource(R.string.sftp_download), maxLines = 1) },
                    onClick = {
                        menuEntry = null
                        if (sid != null) runCatchingSftp { sftp.download(sid, joinPath(remoteDir, entry.name), localDir) }
                    },
                    modifier = Modifier.height(Dimens.ActionItemHeight),
                )
                if (entry.isDir) {
                    DropdownMenuItem(
                        text = { EText(stringResource(R.string.sftp_dir_download), maxLines = 1) },
                        onClick = {
                            menuEntry = null
                            if (sid != null) runCatchingSftp { sftp.downloadDir(sid, joinPath(remoteDir, entry.name), localDir) }
                        },
                        modifier = Modifier.height(Dimens.ActionItemHeight),
                    )
                }
            }
            DropdownMenuItem(
                text = { EText(stringResource(R.string.sftp_rename), maxLines = 1) },
                onClick = { renameTarget = entry to isLocal; newName = entry.name; menuEntry = null },
                modifier = Modifier.height(Dimens.ActionItemHeight),
            )
            DropdownMenuItem(
                text = {
                    EText(
                        stringResource(R.string.sftp_delete),
                        maxLines = 1,
                        color = p.danger,
                    )
                },
                onClick = { deleteRecursive = false; deleteTarget = entry to isLocal; menuEntry = null },
                modifier = Modifier.height(Dimens.ActionItemHeight),
            )
            DropdownMenuItem(
                text = { EText(stringResource(R.string.sftp_properties), maxLines = 1) },
                onClick = {
                    menuEntry = null
                    propTarget = entry
                    propStat = null
                    val psid = sid
                    if (!isLocal && psid != null) {
                        runCatchingSftp { propStat = sftp.statRemote(psid, joinPath(remoteDir, entry.name)) }
                    }
                },
                modifier = Modifier.height(Dimens.ActionItemHeight),
            )
        }
    }

    // 重命名对话框
    val rename = renameTarget
    if (rename != null) {
        AlertDialog(
            onDismissRequest = { renameTarget = null },
            title = { EText(stringResource(R.string.sftp_rename), maxLines = 1) },
            text = {
                OutlinedTextField(
                    value = newName,
                    onValueChange = { newName = it },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    runCatchingSftp {
                        if (rename.second) {
                            sftp.renameLocal(joinPath(localDir, rename.first.name),
                                joinPath(localDir, newName))
                        } else if (sid != null) {
                            sftp.renameRemote(sid, joinPath(remoteDir, rename.first.name), joinPath(remoteDir, newName))
                        }
                    }
                    renameTarget = null
                }) { EText(stringResource(R.string.common_confirm), maxLines = 1) }
            },
            dismissButton = {
                TextButton(onClick = { renameTarget = null }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }

    // 删除红字确认（目录可选递归；缺省只删空目录——桌面 sftp:remove 同语义）
    val del = deleteTarget
    if (del != null) {
        AlertDialog(
            onDismissRequest = { deleteTarget = null },
            title = { EText(stringResource(R.string.sftp_delete_title), maxLines = 2, fontWeight = FontWeight.SemiBold) },
            text = {
                Column {
                    EText(stringResource(R.string.sftp_delete_text, del.first.name), maxLines = 4, color = p.danger)
                    if (del.first.isDir) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(checked = deleteRecursive, onCheckedChange = { deleteRecursive = it })
                            EText(
                                stringResource(R.string.sftp_delete_recursive),
                                maxLines = 2,
                                fontSize = 12.sp,
                                color = p.danger,
                            )
                        }
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    runCatchingSftp {
                        if (del.second) sftp.removeLocal(joinPath(localDir, del.first.name))
                        else if (sid != null) sftp.removeRemote(sid, joinPath(remoteDir, del.first.name), deleteRecursive)
                    }
                    deleteTarget = null
                }) { EText(stringResource(R.string.action_delete), maxLines = 1, color = p.danger) }
            },
            dismissButton = {
                TextButton(onClick = { deleteTarget = null }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }

    // 属性对话框（远程条目带 sftpStat 的 perms/uid/gid 增强）
    val prop = propTarget
    if (prop != null) {
        val statJson = propStat?.let {
            try { org.json.JSONObject(it) } catch (_: Exception) { null }
        }
        AlertDialog(
            onDismissRequest = { propTarget = null },
            title = { EText(prop.name, maxLines = 2, fontWeight = FontWeight.SemiBold) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(Dimens.SpacingXs)) {
                    ETextMetric(stringResource(R.string.sftp_size) + ": " + formatBytes(
                        statJson?.optLong("size") ?: prop.sizeBytes,
                    ), fontSize = 13.sp)
                    EText(
                        stringResource(R.string.sftp_perms) + ": " +
                            (statJson?.optString("permsOctal")?.ifBlank { null } ?: prop.permissions.ifBlank { "—" }),
                        maxLines = 1, fontSize = 13.sp,
                    )
                    ETextMetric(
                        stringResource(R.string.sftp_mtime) + ": " +
                            java.text.SimpleDateFormat("yyyy-MM-dd HH:mm", java.util.Locale.US)
                                .format(java.util.Date(
                                    (statJson?.optLong("mtime")?.takeIf { it > 0 } ?: prop.mtimeMs).let {
                                        if (it in 1..99999999999L) it * 1000L else it
                                    },
                                )),
                        fontSize = 13.sp,
                    )
                    statJson?.let {
                        ETextMetric("uid/gid: ${it.optInt("uid")}/${it.optInt("gid")}", fontSize = 12.sp)
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { propTarget = null }) {
                    EText(stringResource(R.string.common_confirm), maxLines = 1)
                }
            },
        )
    }

    // 新建目录对话框
    if (mkdirDialog) {
        AlertDialog(
            onDismissRequest = { mkdirDialog = false },
            title = { EText(stringResource(R.string.sftp_mkdir), maxLines = 1) },
            text = {
                OutlinedTextField(
                    value = mkdirName,
                    onValueChange = { mkdirName = it },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
            },
            confirmButton = {
                TextButton(onClick = {
                    if (sid != null && mkdirName.isNotBlank()) {
                        runCatchingSftp { sftp.mkdirRemote(sid, joinPath(remoteDir, mkdirName)) }
                    }
                    mkdirDialog = false
                    mkdirName = ""
                }) { EText(stringResource(R.string.common_confirm), maxLines = 1) }
            },
            dismissButton = {
                TextButton(onClick = { mkdirDialog = false }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }

    // —— SFTP 错误提示（真桥错误 toast 条） ——
    sftpError?.let { err ->
        AlertDialog(
            onDismissRequest = { sftpError = null },
            title = { EText(stringResource(R.string.sftp_error_title), maxLines = 1, color = p.danger) },
            text = { EText(err, maxLines = 6, fontSize = 12.sp) },
            confirmButton = {
                TextButton(onClick = { sftpError = null }) {
                    EText(stringResource(R.string.common_confirm), maxLines = 1)
                }
            },
        )
    }
}

/** 单个文件面板（本地/远程复用） */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FilePanel(
    title: String,
    path: String,
    entries: List<FileEntry>,
    enabled: Boolean,
    isLocal: Boolean,
    onOpenDir: (String) -> Unit,
    onAction: (FileEntry) -> Unit,
    onUp: () -> Unit,
    trailing: @Composable androidx.compose.foundation.layout.RowScope.() -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(Dimens.CardRadius),
        color = MaterialTheme.colorScheme.surfaceVariant,
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm),
    ) {
        Column(modifier = Modifier.height(180.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.padding(horizontal = Dimens.SpacingMd, vertical = Dimens.SpacingXs),
            ) {
                EText(
                    text = title,
                    maxLines = 1,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = cn.easyssh.app.ui.LocalEasySshPalette.current.accent,
                )
                EText(
                    text = path,
                    maxLines = 1,
                    fontSize = 11.sp,
                    tabular = true,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier
                        .weight(1f)
                        .padding(horizontal = Dimens.SpacingSm)
                        .clickable(enabled = path != "/", onClick = onUp),
                )
                trailing()
            }
            LazyColumn(modifier = Modifier.fillMaxSize()) {
                items(entries, key = { it.name }) { entry ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .combinedClickable(
                                enabled = enabled,
                                onClick = { if (entry.isDir) onOpenDir(entry.name) },
                                onLongClick = { onAction(entry) },
                            )
                            .padding(horizontal = Dimens.SpacingMd, vertical = 6.dp),
                    ) {
                        EText(
                            text = if (entry.isDir) "📁" else "📄",
                            maxLines = 1,
                            fontSize = 14.sp,
                        )
                        Spacer(Modifier.width(Dimens.SpacingSm))
                        EText(
                            text = entry.name,
                            maxLines = 1,
                            fontSize = 13.sp,
                            modifier = Modifier.weight(1f),
                        )
                        ETextMetric(
                            text = if (entry.isDir) "—" else formatBytes(entry.sizeBytes),
                            maxLines = 1,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Spacer(Modifier.width(Dimens.SpacingMd))
                        EText(
                            text = if (entry.isDir) "" else if (isLocal) "↑" else "↓",
                            maxLines = 1,
                            fontSize = 13.sp,
                            color = cn.easyssh.app.ui.LocalEasySshPalette.current.accent,
                        )
                    }
                }
                if (entries.isEmpty()) {
                    item {
                        EText(
                            text = stringResource(R.string.sftp_empty),
                            maxLines = 1,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier
                                .fillMaxWidth()
                                .padding(Dimens.SpacingLg),
                            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                        )
                    }
                }
            }
        }
    }
}

/** 会话选择器（传输页顶栏 ▾） */
@Composable
private fun SessionPicker(
    sessions: List<cn.easyssh.app.ui.SshHost>,
    selectedId: String?,
    onSelect: (String) -> Unit,
    onNeedSession: () -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    val selected = sessions.firstOrNull { it.id == selectedId }
    Box {
        EText(
            text = selected?.name ?: stringResource(R.string.sftp_pick_session),
            maxLines = 1,
            fontSize = 13.sp,
            color = cn.easyssh.app.ui.LocalEasySshPalette.current.accent,
            modifier = Modifier
                .clip(RoundedCornerShape(Dimens.ButtonRadius))
                .clickable(enabled = sessions.isNotEmpty()) { expanded = true }
                .padding(horizontal = Dimens.SpacingSm, vertical = Dimens.SpacingXs),
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            sessions.forEach { h ->
                DropdownMenuItem(
                    text = { EText(h.name, maxLines = 1) },
                    onClick = { onSelect(h.id); expanded = false },
                    modifier = Modifier.height(Dimens.ActionItemHeight),
                )
            }
        }
    }
}

private fun joinPath(dir: String, name: String): String =
    if (dir.endsWith("/")) dir + name else "$dir/$name"

private fun parentPath(dir: String): String {
    if (dir == "/") return "/"
    val trimmed = dir.trimEnd('/')
    val idx = trimmed.lastIndexOf('/')
    return if (idx <= 0) "/" else trimmed.substring(0, idx + 1)
}
