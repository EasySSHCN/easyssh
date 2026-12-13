package cn.easyssh.app.ui.pages

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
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
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.easyssh.app.R
import cn.easyssh.app.ui.Dimens
import cn.easyssh.app.ui.EText
import cn.easyssh.app.ui.ETextMetric
import cn.easyssh.app.ui.GatewayOption
import cn.easyssh.app.ui.HostStatus
import cn.easyssh.app.ui.KnockResult
import cn.easyssh.app.ui.KnockTarget
import cn.easyssh.app.ui.LocalEasySshPalette
import cn.easyssh.app.ui.LocalForwardStore
import cn.easyssh.app.ui.LocalHostStore
import cn.easyssh.app.ui.LocalKnockStore
import cn.easyssh.app.ui.LocalTerminalBridge
import cn.easyssh.app.ui.LocalMacroStore
import cn.easyssh.app.ui.LocalQuickCmdStore
import cn.easyssh.app.ui.LocalSettingsStore
import cn.easyssh.app.ui.MacroSequence
import cn.easyssh.app.ui.MacroStep
import cn.easyssh.app.ui.MacroStepType
import cn.easyssh.app.ui.PortForwardRule
import cn.easyssh.app.ui.QuickCommand
import cn.easyssh.app.ui.SubPageScaffold
import cn.easyssh.app.ui.formatLatency
import kotlinx.coroutines.launch

/**
 * §6.5 工具聚合页：六卡片宫格（端口转发/SPA敲门/宏序列/快捷命令/批量广播/延迟监控）。
 *
 * 签名固定（ad-found 接线）：六个 onOpen* 各自 nav 到子页路由。
 */
@Composable
fun ToolsScreen(
    onOpenForward: () -> Unit,
    onOpenKnock: () -> Unit,
    onOpenMacro: () -> Unit,
    onOpenQuickCmd: () -> Unit,
    onOpenBroadcast: () -> Unit,
    onOpenPing: () -> Unit,
) {
    val p = LocalEasySshPalette.current

    data class ToolCard(val title: Int, val subtitle: Int, val icon: String, val onClick: () -> Unit)

    val cards = listOf(
        ToolCard(R.string.tools_forward, R.string.tools_forward_sub, "⇄", onOpenForward),
        ToolCard(R.string.tools_knock, R.string.tools_knock_sub, "✊", onOpenKnock),
        ToolCard(R.string.tools_macro, R.string.tools_macro_sub, "⚙", onOpenMacro),
        ToolCard(R.string.tools_quickcmd, R.string.tools_quickcmd_sub, "⌘", onOpenQuickCmd),
        ToolCard(R.string.tools_broadcast, R.string.tools_broadcast_sub, "📢", onOpenBroadcast),
        ToolCard(R.string.tools_ping, R.string.tools_ping_sub, "📈", onOpenPing),
    )

    Column(modifier = Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background)) {
        EText(
            text = stringResource(R.string.tab_tools),
            maxLines = 1,
            fontSize = 17.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingMd),
        )
        LazyVerticalGrid(
            columns = GridCells.Fixed(2),
            contentPadding = PaddingValues(Dimens.SpacingLg),
            horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
            modifier = Modifier.fillMaxSize(),
        ) {
            items(cards) { card ->
                Surface(
                    shape = RoundedCornerShape(Dimens.CardRadius),
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier
                        .height(110.dp)
                        .clip(RoundedCornerShape(Dimens.CardRadius))
                        .clickable(onClick = card.onClick),
                ) {
                    Column(modifier = Modifier.padding(Dimens.SpacingMd)) {
                        EText(text = card.icon, maxLines = 1, fontSize = 22.sp, color = p.accent)
                        Spacer(Modifier.height(Dimens.SpacingSm))
                        EText(
                            text = stringResource(card.title),
                            maxLines = 1,
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        EText(
                            text = stringResource(card.subtitle),
                            maxLines = 2,
                            fontSize = 11.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
    }
}

// ————————————————— 端口转发 —————————————————

/** 端口转发列表（本地端口→目标:端口，每条启停开关） */
@Composable
fun ForwardListScreen(onBack: () -> Unit) {
    val store = LocalForwardStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()
    val rules by store.rules.collectAsState()
    var showAdd by remember { mutableStateOf(false) }

    SubPageScaffold(
        title = stringResource(R.string.tools_forward),
        onBack = onBack,
        actions = {
            Icon(
                Icons.Filled.Add,
                contentDescription = stringResource(R.string.tools_forward_add),
                modifier = Modifier
                    .padding(horizontal = Dimens.SpacingLg)
                    .clip(RoundedCornerShape(Dimens.ButtonRadius))
                    .clickable { showAdd = true },
            )
        },
    ) {
        LazyColumn(
            contentPadding = PaddingValues(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            items(rules, key = { it.id }) { rule ->
                Surface(
                    shape = RoundedCornerShape(Dimens.CardRadius),
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.padding(Dimens.SpacingMd),
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            EText(text = rule.name, maxLines = 1, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                            ETextMetric(
                                text = "127.0.0.1:${rule.localPort} → ${rule.targetHost}:${rule.targetPort}",
                                maxLines = 1,
                                fontSize = 12.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Switch(
                            checked = rule.enabled,
                            onCheckedChange = { enabled -> scope.launch { store.setEnabled(rule.id, enabled) } },
                        )
                        TextButton(onClick = { scope.launch { store.delete(rule.id) } }) {
                            EText(stringResource(R.string.action_delete), maxLines = 1, color = p.danger)
                        }
                    }
                }
            }
            if (rules.isEmpty()) {
                item {
                    EText(
                        stringResource(R.string.tools_forward_empty),
                        maxLines = 2,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.fillMaxWidth().padding(Dimens.SpacingXl),
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }

    if (showAdd) {
        ForwardEditDialog(
            onDismiss = { showAdd = false },
            onSave = { rule ->
                scope.launch { store.upsert(rule) }
                showAdd = false
            },
        )
    }
}

@Composable
private fun ForwardEditDialog(onDismiss: () -> Unit, onSave: (PortForwardRule) -> Unit) {
    var name by rememberSaveable { mutableStateOf("") }
    var localPort by rememberSaveable { mutableStateOf("") }
    var targetHost by rememberSaveable { mutableStateOf("") }
    var targetPort by rememberSaveable { mutableStateOf("") }
    val p = LocalEasySshPalette.current
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { EText(stringResource(R.string.tools_forward_add), maxLines = 1) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    singleLine = true,
                    label = { EText(stringResource(R.string.field_name)) },
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = localPort,
                    onValueChange = { localPort = it.filter { c -> c.isDigit() }.take(5) },
                    singleLine = true,
                    label = { EText(stringResource(R.string.field_local_port)) },
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = targetHost,
                    onValueChange = { targetHost = it },
                    singleLine = true,
                    label = { EText(stringResource(R.string.field_target_host)) },
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = targetPort,
                    onValueChange = { targetPort = it.filter { c -> c.isDigit() }.take(5) },
                    singleLine = true,
                    label = { EText(stringResource(R.string.field_target_port)) },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        },
        confirmButton = {
            TextButton(onClick = {
                val lp = localPort.toIntOrNull() ?: return@TextButton
                val tp = targetPort.toIntOrNull() ?: return@TextButton
                if (name.isBlank() || targetHost.isBlank()) return@TextButton
                onSave(
                    PortForwardRule(
                        id = java.util.UUID.randomUUID().toString(),
                        name = name.trim(),
                        localPort = lp,
                        targetHost = targetHost.trim(),
                        targetPort = tp,
                        enabled = false,
                    )
                )
            }) { EText(stringResource(R.string.common_save), maxLines = 1, color = p.accent) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { EText(stringResource(R.string.common_cancel), maxLines = 1) }
        },
    )
}

// ————————————————— SPA 敲门 —————————————————

/** 敲门目标编辑态（编辑/新建共用；SPA 密钥单独走 EncryptedSharedPreferences 通道） */
private data class KnockDraft(
    val id: String,
    val name: String,
    val host: String,
    val kind: String,
    val sshPort: String,
    val spaPort: String,
    val ports: String,
    val protocol: String,
    val key: String,
    val hmacKey: String,
    val openPorts: String,
)

/** SPA/序列敲门卡片：一键敲门 → libfko SPA 真实发包 → 成功后提示可直连（E5/E7） */
@Composable
fun KnockScreen(onBack: () -> Unit) {
    val store = LocalKnockStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()
    val targets by store.targets.collectAsState()
    var lastResult by remember { mutableStateOf<Pair<String, KnockResult>?>(null) }
    var busyId by remember { mutableStateOf<String?>(null) }
    var draft by remember { mutableStateOf<KnockDraft?>(null) }

    SubPageScaffold(
        title = stringResource(R.string.tools_knock),
        onBack = onBack,
        actions = {
            Icon(
                Icons.Filled.Add,
                contentDescription = stringResource(R.string.tools_knock_add),
                modifier = Modifier
                    .padding(horizontal = Dimens.SpacingLg)
                    .clip(RoundedCornerShape(Dimens.ButtonRadius))
                    .clickable {
                        draft = KnockDraft(
                            id = java.util.UUID.randomUUID().toString(),
                            name = "", host = "", kind = "spa",
                            sshPort = "22", spaPort = "62201", ports = "",
                            protocol = "udp", key = "", hmacKey = "", openPorts = "tcp/22",
                        )
                    },
            )
        },
    ) {
        LazyColumn(
            contentPadding = PaddingValues(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            items(targets, key = { it.id }) { t ->
                Surface(
                    shape = RoundedCornerShape(Dimens.CardRadius),
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(modifier = Modifier.padding(Dimens.SpacingMd)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            EText(
                                text = "${if (t.kind == "spa") "🔒" else "🔓"} ${t.name}",
                                maxLines = 1,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.weight(1f),
                            )
                            if (t.boundHostId != null) {
                                EText(
                                    text = stringResource(R.string.tools_knock_bound),
                                    maxLines = 1,
                                    fontSize = 11.sp,
                                    color = p.accent,
                                )
                            }
                            EText(
                                text = "✏️",
                                maxLines = 1,
                                fontSize = 13.sp,
                                modifier = Modifier
                                    .clip(RoundedCornerShape(Dimens.ButtonRadius))
                                    .clickable {
                                        val sec = store.secret(t.id)
                                        draft = KnockDraft(
                                            id = t.id, name = t.name, host = t.host, kind = t.kind,
                                            sshPort = t.sshPort.toString(), spaPort = t.port.toString(),
                                            ports = t.sequencePorts.joinToString(","),
                                            protocol = t.protocol,
                                            key = sec.first, hmacKey = sec.second, openPorts = t.openPorts,
                                        )
                                    }
                                    .padding(Dimens.SpacingXs),
                            )
                        }
                        ETextMetric(
                            text = if (t.kind == "spa") "SPA ${t.host}:${t.port} → ssh:${t.sshPort}"
                            else "seq(${t.protocol}) ${t.sequencePorts.joinToString("→")} → ssh:${t.sshPort}",
                            maxLines = 1,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Spacer(Modifier.height(Dimens.SpacingSm))
                        Button(
                            onClick = {
                                busyId = t.id
                                scope.launch {
                                    lastResult = t.id to store.knock(t.id)
                                    busyId = null
                                }
                            },
                            enabled = busyId == null,
                            modifier = Modifier.height(Dimens.BtnPrimaryHeight),
                            shape = RoundedCornerShape(Dimens.ButtonRadius),
                        ) {
                            EText(
                                if (busyId == t.id) "…" else stringResource(R.string.tools_knock_once),
                                maxLines = 1,
                            )
                        }
                        lastResult?.let { (id, r) ->
                            if (id == t.id) {
                                Spacer(Modifier.height(Dimens.SpacingXs))
                                EText(
                                    text = if (r.success) stringResource(R.string.tools_knock_ok)
                                    else stringResource(R.string.tools_knock_fail, r.message ?: ""),
                                    maxLines = 3,
                                    fontSize = 12.sp,
                                    color = if (r.success) p.success else p.danger,
                                )
                            }
                        }
                    }
                }
            }
            if (targets.isEmpty()) {
                item {
                    EText(
                        stringResource(R.string.tools_knock_empty),
                        maxLines = 2,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.fillMaxWidth().padding(Dimens.SpacingXl),
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }

    // —— 目标编辑对话框（含 SPA 密钥；保存即持久化 + 密钥入加密存储） ——
    val d = draft
    if (d != null) {
        AlertDialog(
            onDismissRequest = { draft = null },
            title = { EText(stringResource(R.string.tools_knock_edit), maxLines = 1) },
            text = {
                Column(
                    verticalArrangement = Arrangement.spacedBy(Dimens.SpacingSm),
                    modifier = Modifier.verticalScroll(rememberScrollState()),
                ) {
                    OutlinedTextField(
                        value = d.name, onValueChange = { draft = d.copy(name = it) },
                        singleLine = true, label = { EText(stringResource(R.string.field_name)) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    OutlinedTextField(
                        value = d.host, onValueChange = { draft = d.copy(host = it) },
                        singleLine = true, label = { EText(stringResource(R.string.tools_knock_host)) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                        FilterChip(
                            selected = d.kind == "spa",
                            onClick = { draft = d.copy(kind = "spa") },
                            label = { EText("SPA", maxLines = 1) },
                        )
                        FilterChip(
                            selected = d.kind == "sequence",
                            onClick = { draft = d.copy(kind = "sequence") },
                            label = { EText(stringResource(R.string.tools_knock_seq), maxLines = 1) },
                        )
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                        OutlinedTextField(
                            value = d.sshPort,
                            onValueChange = { draft = d.copy(sshPort = it.filter { c -> c.isDigit() }.take(5)) },
                            singleLine = true,
                            label = { EText(stringResource(R.string.tools_knock_ssh_port)) },
                            modifier = Modifier.weight(1f),
                        )
                        OutlinedTextField(
                            value = d.spaPort,
                            onValueChange = { draft = d.copy(spaPort = it.filter { c -> c.isDigit() }.take(5)) },
                            singleLine = true,
                            label = { EText(stringResource(R.string.field_spa_port)) },
                            modifier = Modifier.weight(1f),
                        )
                    }
                    if (d.kind == "sequence") {
                        OutlinedTextField(
                            value = d.ports,
                            onValueChange = { draft = d.copy(ports = it) },
                            singleLine = true,
                            label = { EText(stringResource(R.string.tools_knock_ports)) },
                            supportingText = { EText(stringResource(R.string.tools_knock_ports_hint), maxLines = 1, fontSize = 11.sp) },
                            modifier = Modifier.fillMaxWidth(),
                        )
                    } else {
                        OutlinedTextField(
                            value = d.key,
                            onValueChange = { draft = d.copy(key = it) },
                            singleLine = true,
                            label = { EText(stringResource(R.string.tools_knock_key)) },
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = d.hmacKey,
                            onValueChange = { draft = d.copy(hmacKey = it) },
                            singleLine = true,
                            label = { EText(stringResource(R.string.tools_knock_hmac)) },
                            modifier = Modifier.fillMaxWidth(),
                        )
                        OutlinedTextField(
                            value = d.openPorts,
                            onValueChange = { draft = d.copy(openPorts = it) },
                            singleLine = true,
                            label = { EText(stringResource(R.string.tools_knock_open_ports)) },
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    if (d.name.isNotBlank() && d.host.isNotBlank()) {
                        scope.launch {
                            store.upsert(
                                KnockTarget(
                                    id = d.id,
                                    name = d.name.trim(),
                                    host = d.host.trim(),
                                    port = d.spaPort.toIntOrNull() ?: 62201,
                                    kind = d.kind,
                                    sshPort = d.sshPort.toIntOrNull() ?: 22,
                                    sequencePorts = d.ports.split(',', ' ')
                                        .mapNotNull { it.trim().toIntOrNull() },
                                    protocol = d.protocol,
                                    openPorts = d.openPorts.trim().ifBlank { "tcp/22" },
                                ),
                            )
                            if (d.kind == "spa" && (d.key.isNotEmpty() || d.hmacKey.isNotEmpty())) {
                                store.setSecret(d.id, d.key.trim(), d.hmacKey.trim())
                            }
                        }
                    }
                    draft = null
                }) { EText(stringResource(R.string.common_save), maxLines = 1, color = p.accent) }
            },
            dismissButton = {
                TextButton(onClick = { draft = null }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }
}

// ————————————————— 宏序列 —————————————————

/** 宏列表：步骤链预览 + 长按编辑 */
@Composable
fun MacroListScreen(onBack: () -> Unit, onEditMacro: (String?) -> Unit) {
    val store = LocalMacroStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()
    val macros by store.macros.collectAsState()

    SubPageScaffold(
        title = stringResource(R.string.tools_macro),
        onBack = onBack,
        actions = {
            Icon(
                Icons.Filled.Add,
                contentDescription = stringResource(R.string.tools_macro_new),
                modifier = Modifier
                    .padding(horizontal = Dimens.SpacingLg)
                    .clip(RoundedCornerShape(Dimens.ButtonRadius))
                    .clickable { onEditMacro(null) },
            )
        },
    ) {
        LazyColumn(
            contentPadding = PaddingValues(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            items(macros, key = { it.id }) { m ->
                Surface(
                    shape = RoundedCornerShape(Dimens.CardRadius),
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(Dimens.CardRadius))
                        .clickable { onEditMacro(m.id) },
                ) {
                    Column(modifier = Modifier.padding(Dimens.SpacingMd)) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            EText(
                                text = m.name,
                                maxLines = 1,
                                fontSize = 14.sp,
                                fontWeight = FontWeight.SemiBold,
                                modifier = Modifier.weight(1f),
                            )
                            EText(
                                text = stringResource(R.string.tools_macro_step_count, m.steps.size),
                                maxLines = 1,
                                fontSize = 11.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Spacer(Modifier.height(Dimens.SpacingXs))
                        LazyRow(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingXs)) {
                            items(m.steps.size) { i ->
                                val s = m.steps[i]
                                EText(
                                    text = stepBadge(s, i),
                                    maxLines = 1,
                                    fontSize = 11.sp,
                                    tabular = true,
                                    color = if (s.type == MacroStepType.CONFIRM) p.warning
                                    else MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier
                                        .background(MaterialTheme.colorScheme.surface, RoundedCornerShape(Dimens.PillRadius))
                                        .padding(horizontal = Dimens.SpacingSm, vertical = 2.dp),
                                )
                            }
                        }
                        TextButton(onClick = { scope.launch { store.delete(m.id) } }) {
                            EText(stringResource(R.string.action_delete), maxLines = 1, color = p.danger)
                        }
                    }
                }
            }
            if (macros.isEmpty()) {
                item {
                    EText(
                        stringResource(R.string.tools_macro_empty),
                        maxLines = 2,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.fillMaxWidth().padding(Dimens.SpacingXl),
                        textAlign = TextAlign.Center,
                    )
                }
            }
        }
    }
}

private fun stepBadge(s: MacroStep, index: Int): String = when (s.type) {
    MacroStepType.SEND -> "${index + 1}.> ${s.payload.take(10)}"
    MacroStepType.WAIT -> "${index + 1}.~ ${s.waitMs}ms"
    MacroStepType.CONFIRM -> "${index + 1}.? ${s.payload.take(8)}"
}

/** 宏编辑：名称 + 步骤列表（发送/等待/确认三型）增删；返回即保存 */
@Composable
fun MacroEditScreen(macroId: String?, onBack: () -> Unit) {
    val store = LocalMacroStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()

    var name by rememberSaveable { mutableStateOf("") }
    var loaded by rememberSaveable { mutableStateOf(false) }
    var steps by remember { mutableStateOf(listOf<MacroStep>()) }
    var addType by rememberSaveable { mutableStateOf(MacroStepType.SEND) }
    var addPayload by rememberSaveable { mutableStateOf("") }
    var addWait by rememberSaveable { mutableStateOf("") }

    LaunchedEffect(macroId) {
        if (macroId != null && !loaded) {
            val m = store.macros.value.firstOrNull { it.id == macroId }
            if (m != null) {
                name = m.name
                steps = m.steps
                loaded = true
            }
        }
    }

    fun persistAndBack() {
        val id = macroId ?: java.util.UUID.randomUUID().toString()
        scope.launch {
            store.upsert(MacroSequence(id = id, name = name.ifBlank { "macro" }, steps = steps))
        }
        onBack()
    }

    SubPageScaffold(title = stringResource(R.string.tools_macro_edit), onBack = { persistAndBack() }) {
        // F-34 同类（G1）：底部「添加步骤」按钮常驻屏底，SubPageScaffold 不带导航栏 inset →
        // 同 HostEditScreen 底部条修法：navigationBarsPadding() + imePadding() +
        // 额外 gesture 安全间距；只动容器修饰符，步骤增删逻辑不变。
        Column(
            modifier = Modifier
                .fillMaxSize()
                .navigationBarsPadding()
                .imePadding()
                .padding(
                    start = Dimens.SpacingLg,
                    end = Dimens.SpacingLg,
                    top = Dimens.SpacingLg,
                    bottom = Dimens.SpacingLg + ToolsBottomBarGestureSafeGap,
                ),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            OutlinedTextField(
                value = name,
                onValueChange = { name = it },
                singleLine = true,
                label = { EText(stringResource(R.string.field_name)) },
                modifier = Modifier.fillMaxWidth(),
            )
            LazyColumn(
                verticalArrangement = Arrangement.spacedBy(Dimens.SpacingXs),
                modifier = Modifier.weight(1f),
            ) {
                items(steps.size) { i ->
                    val s = steps[i]
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        EText(
                            text = stepBadge(s, i),
                            maxLines = 1,
                            fontSize = 13.sp,
                            tabular = true,
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(onClick = { steps = steps.filterIndexed { idx, _ -> idx != i } }) {
                            EText(stringResource(R.string.common_remove), maxLines = 1, color = p.danger)
                        }
                    }
                }
            }
            // 添加步骤：类型三选（§6.5 发送/等待/确认）
            LazyRow(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                items(MacroStepType.values().toList()) { t ->
                    FilterChip(
                        selected = addType == t,
                        onClick = { addType = t },
                        label = {
                            EText(
                                stringResource(
                                    when (t) {
                                        MacroStepType.SEND -> R.string.macro_type_send
                                        MacroStepType.WAIT -> R.string.macro_type_wait
                                        MacroStepType.CONFIRM -> R.string.macro_type_confirm
                                    }
                                ),
                                maxLines = 1,
                            )
                        },
                    )
                }
            }
            if (addType == MacroStepType.WAIT) {
                OutlinedTextField(
                    value = addWait,
                    onValueChange = { addWait = it.filter { c -> c.isDigit() }.take(6) },
                    singleLine = true,
                    label = { EText(stringResource(R.string.macro_wait_ms)) },
                    modifier = Modifier.fillMaxWidth(),
                )
            } else {
                OutlinedTextField(
                    value = addPayload,
                    onValueChange = { addPayload = it },
                    singleLine = true,
                    label = {
                        EText(
                            stringResource(
                                if (addType == MacroStepType.CONFIRM) R.string.macro_confirm_text
                                else R.string.macro_send_text
                            )
                        )
                    },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
            OutlinedButton(
                onClick = {
                    steps = steps + when (addType) {
                        MacroStepType.WAIT -> MacroStep(MacroStepType.WAIT, "", addWait.toLongOrNull() ?: 500L)
                        MacroStepType.CONFIRM -> MacroStep(MacroStepType.CONFIRM, addPayload)
                        MacroStepType.SEND -> MacroStep(MacroStepType.SEND, addPayload)
                    }
                    addPayload = ""
                    addWait = ""
                },
                modifier = Modifier.height(Dimens.TouchTargetMin),
            ) {
                EText(stringResource(R.string.macro_add_step), maxLines = 1)
            }
        }
    }
}

// ————————————————— 快捷命令管理 —————————————————

/** quickbar 条目管理：点按编辑 / 长按菜单（上移/删除） */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun QuickCmdManageScreen(onBack: () -> Unit) {
    val store = LocalQuickCmdStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()
    val cmds by store.commands.collectAsState()
    var showDialog by remember { mutableStateOf(false) }
    var editLabel by rememberSaveable { mutableStateOf("") }
    var editCmd by rememberSaveable { mutableStateOf("") }

    SubPageScaffold(
        title = stringResource(R.string.tools_quickcmd),
        onBack = onBack,
        actions = {
            Icon(
                Icons.Filled.Add,
                contentDescription = stringResource(R.string.tools_quickcmd_add),
                modifier = Modifier
                    .padding(horizontal = Dimens.SpacingLg)
                    .clip(RoundedCornerShape(Dimens.ButtonRadius))
                    .clickable { editLabel = ""; editCmd = ""; showDialog = true },
            )
        },
    ) {
        LazyColumn(
            contentPadding = PaddingValues(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingXs),
        ) {
            items(cmds, key = { it.id }) { c ->
                var menuOpen by remember { mutableStateOf(false) }
                Surface(
                    shape = RoundedCornerShape(Dimens.ButtonRadius),
                    color = MaterialTheme.colorScheme.surfaceVariant,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(Dimens.ButtonRadius))
                        .combinedClickable(
                            onClick = { editLabel = c.label; editCmd = c.command; showDialog = true },
                            onLongClick = { menuOpen = true },
                        ),
                ) {
                    Box {
                        Column(modifier = Modifier.padding(Dimens.SpacingMd)) {
                            EText(text = c.label, maxLines = 1, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                            EText(
                                text = c.command,
                                maxLines = 1,
                                fontSize = 12.sp,
                                tabular = true,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.tools_quickcmd_move_up), maxLines = 1) },
                                onClick = {
                                    menuOpen = false
                                    val idx = cmds.indexOfFirst { it.id == c.id }
                                    if (idx > 0) scope.launch {
                                        store.upsert(c.copy(order = cmds[idx - 1].order))
                                        store.upsert(cmds[idx - 1].copy(order = c.order))
                                    }
                                },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                            DropdownMenuItem(
                                text = { EText(stringResource(R.string.action_delete), maxLines = 1, color = p.danger) },
                                onClick = {
                                    menuOpen = false
                                    scope.launch { store.delete(c.id) }
                                },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                        }
                    }
                }
            }
        }
    }

    if (showDialog) {
        AlertDialog(
            onDismissRequest = { showDialog = false },
            title = { EText(stringResource(R.string.tools_quickcmd_add), maxLines = 1) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                    OutlinedTextField(
                        value = editLabel,
                        onValueChange = { editLabel = it },
                        singleLine = true,
                        label = { EText(stringResource(R.string.field_label)) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                    OutlinedTextField(
                        value = editCmd,
                        onValueChange = { editCmd = it },
                        singleLine = true,
                        label = { EText(stringResource(R.string.field_command)) },
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    if (editLabel.isNotBlank() && editCmd.isNotBlank()) {
                        scope.launch {
                            store.upsert(
                                QuickCommand(
                                    id = java.util.UUID.randomUUID().toString(),
                                    label = editLabel.trim(),
                                    command = editCmd.trim(),
                                    order = cmds.size,
                                )
                            )
                        }
                    }
                    showDialog = false
                }) { EText(stringResource(R.string.common_save), maxLines = 1, color = p.accent) }
            },
            dismissButton = {
                TextButton(onClick = { showDialog = false }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }
}

// ————————————————— 批量广播 —————————————————

/** 选择多个活跃会话 → 进入广播模式（终端页 📢 高亮） */
@Composable
fun BroadcastScreen(onBack: () -> Unit, onEnterBroadcast: (List<String>) -> Unit) {
    val store = LocalHostStore.current
    val bridge = LocalTerminalBridge.current
    val hosts by store.hosts.collectAsState()
    val broadcastSet = bridge?.observeBroadcast()?.collectAsState()?.value ?: emptySet()
    val active = hosts.filter { it.status == HostStatus.CONNECTED }
    val selected = remember { mutableStateOf(setOf<String>()) }

    SubPageScaffold(
        title = stringResource(R.string.tools_broadcast),
        onBack = onBack,
    ) {
        // F-34 同类（G1）：本页底部「进入广播」是固定贴屏底的整宽主按钮，而 SubPageScaffold
        // 只给标题行、不给导航栏 inset → 补 navigationBarsPadding() 吃掉导航栏、imePadding()
        // 兜住软键盘，再在底部多留 ToolsBottomBarGestureSafeGap(24dp)，避免触摸被系统手势区吞掉。
        Column(
            modifier = Modifier
                .fillMaxSize()
                .navigationBarsPadding()
                .imePadding()
                .padding(
                    start = Dimens.SpacingLg,
                    end = Dimens.SpacingLg,
                    top = Dimens.SpacingLg,
                    bottom = Dimens.SpacingLg + ToolsBottomBarGestureSafeGap,
                ),
        ) {
            LazyColumn(
                modifier = Modifier.weight(1f),
                verticalArrangement = Arrangement.spacedBy(Dimens.SpacingXs),
            ) {
                items(active, key = { it.id }) { h ->
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(
                            checked = h.id in selected.value,
                            onCheckedChange = { on ->
                                selected.value = if (on) selected.value + h.id else selected.value - h.id
                            },
                        )
                        Column(modifier = Modifier.weight(1f)) {
                            EText(text = h.name, maxLines = 1, fontSize = 14.sp)
                            EText(
                                text = "${h.username}@${h.host}:${h.port}",
                                maxLines = 1,
                                fontSize = 12.sp,
                                tabular = true,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        // 已在广播组（终端页 📢 开启）的会话打点提示
                        if (h.id in broadcastSet) {
                            EText(text = "📢", maxLines = 1, fontSize = 13.sp)
                        }
                    }
                }
                if (active.isEmpty()) {
                    item {
                        EText(
                            stringResource(R.string.sftp_need_session),
                            maxLines = 2,
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.fillMaxWidth().padding(Dimens.SpacingXl),
                            textAlign = TextAlign.Center,
                        )
                    }
                }
            }
            Button(
                onClick = {
                    // 真实生效：勾选的会话全部加入广播组，未勾选的活跃会话移出
                    active.forEach { h -> bridge?.setBroadcast(h.id, h.id in selected.value) }
                    onEnterBroadcast(selected.value.toList())
                },
                enabled = selected.value.isNotEmpty(),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(Dimens.BtnPrimaryHeight),
                shape = RoundedCornerShape(Dimens.ButtonRadius),
            ) {
                EText(stringResource(R.string.tools_broadcast_enter, selected.value.size), maxLines = 1)
            }
        }
    }
}

// ————————————————— 延迟监控 —————————————————

/** 已保存主机批量 ping + 延迟条形图（可开关，默认关，§10.5） */
@Composable
fun PingPanelScreen(onBack: () -> Unit) {
    val store = LocalHostStore.current
    val settings = LocalSettingsStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()
    val hosts by store.hosts.collectAsState()
    val latencyBadge by settings.latencyBadgeEnabled.collectAsState()
    val pullToRefresh by settings.pullToRefreshEnabled.collectAsState()
    var results by remember { mutableStateOf<Map<String, Int?>>(emptyMap()) }
    var pinging by remember { mutableStateOf(false) }

    SubPageScaffold(
        title = stringResource(R.string.tools_ping),
        onBack = onBack,
        actions = {
            TextButton(
                onClick = {
                    scope.launch {
                        pinging = true
                        results = store.pingAll()
                        pinging = false
                    }
                },
                enabled = !pinging && hosts.isNotEmpty(),
            ) {
                EText(stringResource(R.string.tools_ping_run), maxLines = 1)
            }
        },
    ) {
        Column(modifier = Modifier.fillMaxSize().padding(Dimens.SpacingLg)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                EText(
                    stringResource(R.string.tools_ping_badge_switch),
                    maxLines = 1,
                    fontSize = 14.sp,
                    modifier = Modifier.weight(1f),
                )
                Switch(
                    checked = latencyBadge,
                    onCheckedChange = { scope.launch { settings.setLatencyBadgeEnabled(it) } },
                )
            }
            // §6.1 主机页下拉刷新 = 批量测活总开关（默认关，省流量）
            Row(verticalAlignment = Alignment.CenterVertically) {
                EText(
                    stringResource(R.string.hostlist_refresh_switch),
                    maxLines = 2,
                    fontSize = 14.sp,
                    modifier = Modifier.weight(1f),
                )
                Switch(
                    checked = pullToRefresh,
                    onCheckedChange = { scope.launch { settings.setPullToRefreshEnabled(it) } },
                )
            }
            Spacer(Modifier.height(Dimens.SpacingMd))
            LazyColumn(verticalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                items(hosts, key = { it.id }) { h ->
                    val latency = results[h.id] ?: h.latencyMs
                    Column {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            EText(text = h.name, maxLines = 1, fontSize = 13.sp, modifier = Modifier.weight(1f))
                            ETextMetric(
                                text = formatLatency(latency),
                                maxLines = 1,
                                fontSize = 12.sp,
                                color = when {
                                    latency == null -> MaterialTheme.colorScheme.onSurfaceVariant
                                    latency < 100 -> p.success
                                    latency < 300 -> p.warning
                                    else -> p.danger
                                },
                            )
                        }
                        Spacer(Modifier.height(Dimens.SpacingXs))
                        val frac = latency?.let { (it.coerceAtMost(1000) / 1000f) } ?: 0f
                        Box(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(4.dp)
                                .background(MaterialTheme.colorScheme.surfaceVariant, RoundedCornerShape(2.dp)),
                        ) {
                            Box(
                                modifier = Modifier
                                    .fillMaxWidth(frac)
                                    .height(4.dp)
                                    .background(
                                        when {
                                            latency == null -> MaterialTheme.colorScheme.outline
                                            latency < 100 -> p.success
                                            latency < 300 -> p.warning
                                            else -> p.danger
                                        },
                                        RoundedCornerShape(2.dp),
                                    ),
                            )
                        }
                    }
                }
            }
        }
    }
}

/**
 * F-34（同类，G1 门禁）：本文件两个页面底部常驻按钮的手势区安全距离。
 * - `BroadcastScreen`「进入广播」（整宽主按钮）、`MacroEditScreen`「添加步骤」都钉在屏底；
 *   `SubPageScaffold` 只是 Column+标题行，**不会**替你加导航栏 inset —— 真机上按钮落在
 *   系统底部手势区，连点无效（与 HostEditScreen「保存」距屏底 129px 同源）。
 * - 加法与已真机验证过的 HostEditScreen.kt 底部条一致：
 *   navigationBarsPadding()（导航栏 inset）+ SpacingLg(16dp) + 本常量(24dp)，
 *   density 3.0 下额外 ~72px、2.0 下 ~48px，确保最底部可点控件距屏底 ≥160px。
 */
private val ToolsBottomBarGestureSafeGap: Dp = 24.dp
