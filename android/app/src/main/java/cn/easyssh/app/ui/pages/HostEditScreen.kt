package cn.easyssh.app.ui.pages

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDropDown
import androidx.compose.material3.Button
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.easyssh.app.R
import cn.easyssh.app.ui.AuthMode
import cn.easyssh.app.ui.Dimens
import cn.easyssh.app.ui.EText
import cn.easyssh.app.ui.ETextMetric
import cn.easyssh.app.ui.ExpandableSection
import cn.easyssh.app.ui.GatewayOption
import cn.easyssh.app.ui.LabelPalette
import cn.easyssh.app.ui.LocalConnectionTester
import cn.easyssh.app.ui.LocalEasySshPalette
import cn.easyssh.app.ui.LocalHostStore
import cn.easyssh.app.ui.LocalKnownHostStore
import cn.easyssh.app.ui.SshHost
import cn.easyssh.app.ui.TestResult
import cn.easyssh.app.ui.formatLatency
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * §6.2 新建/编辑连接：四个折叠分组（基础/认证三选/高级/网关）
 * + 底部固定「测试连接 + 保存」操作条 + known_hosts 指纹确认 AlertDialog。
 *
 * 签名固定（ad-found 接线）：
 *   HostEditScreen(hostId = navArg, onSave = { host, connectNow -> if (connectNow) nav terminal/host.id else popBack },
 *                  onCancel = popBack)
 *   onSave 仅在「保存后立即连接」时调用；普通保存由页面直接写 HostStore。
 */
@Composable
fun HostEditScreen(
    hostId: String?,
    onSave: (SshHost, Boolean) -> Unit,
    onCancel: () -> Unit = {},
) {
    val store = LocalHostStore.current
    val tester = LocalConnectionTester.current
    val knownHosts = LocalKnownHostStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()
    val snackbar = remember { SnackbarHostState() }
    val savedText = stringResource(R.string.host_saved)
    val connectNowText = stringResource(R.string.connect_now)

    // —— 表单状态 ——
    var name by rememberSaveable { mutableStateOf("") }
    var host by rememberSaveable { mutableStateOf("") }
    var port by rememberSaveable { mutableStateOf("22") }
    var username by rememberSaveable { mutableStateOf("root") }
    var comment by rememberSaveable { mutableStateOf("") }
    var labelIndex by rememberSaveable { mutableStateOf(-1) }
    var groupName by rememberSaveable { mutableStateOf("") }
    var authMode by rememberSaveable { mutableStateOf(AuthMode.PASSWORD) }
    var password by rememberSaveable { mutableStateOf("") }
    var privateKey by rememberSaveable { mutableStateOf("") }
    var ppkPayload by rememberSaveable { mutableStateOf("") }
    var showPassword by rememberSaveable { mutableStateOf(false) }
    var autoKnock by rememberSaveable { mutableStateOf(false) }
    var encoding by rememberSaveable { mutableStateOf("UTF-8") }
    var startupCmd by rememberSaveable { mutableStateOf("") }
    var keepaliveSec by rememberSaveable { mutableStateOf("30") }
    var gatewayMode by rememberSaveable { mutableStateOf(false) }
    var gatewayResourceId by rememberSaveable { mutableStateOf("") }

    // —— §6.2 私钥「从文件导入」：SAF OpenDocument（text/* + application/octet-stream） ——
    // 读到的文本直接灌进既有 privateKey 状态 → buildHost() 的 secretRef → store.upsert()
    // → EncryptedHostStore（SecretKeyVault 加密的 EncryptedSharedPreferences），不新增存储。
    val context = LocalContext.current
    val keyFileLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri: Uri? ->
        // 用户在系统选择器里取消：静默返回，不打扰
        if (uri != null) {
            scope.launch {
                val res = withContext(Dispatchers.IO) { readKeyFile(context, uri) }
                val msg = when (res) {
                    is KeyFileRead.Ok -> context.getString(
                        R.string.key_import_ok, res.displayName, res.bytes,
                    )
                    KeyFileRead.TooLarge -> context.getString(
                        R.string.key_import_too_large, KEY_FILE_MAX_BYTES / 1024,
                    )
                    KeyFileRead.Empty -> context.getString(R.string.key_import_empty)
                    KeyFileRead.NotAKey -> context.getString(R.string.key_import_not_private_key)
                    is KeyFileRead.Failed -> context.getString(
                        R.string.key_import_failed, res.detail,
                    )
                }
                if (res is KeyFileRead.Ok) privateKey = res.text
                snackbar.showSnackbar(msg) // 行内可读错误（Snackbar），不崩溃
            }
        }
    }

    // —— 折叠分组展开态（§6.2 四分组） ——
    var secBasic by rememberSaveable { mutableStateOf(true) }
    var secAuth by rememberSaveable { mutableStateOf(true) }
    var secAdvanced by rememberSaveable { mutableStateOf(false) }
    var secGateway by rememberSaveable { mutableStateOf(false) }

    var nameError by rememberSaveable { mutableStateOf(false) }
    var hostError by rememberSaveable { mutableStateOf(false) }

    // —— 测试连接 / 指纹 ——
    var testing by remember { mutableStateOf(false) }
    var testResult by remember { mutableStateOf<TestResult?>(null) }
    var fingerprintPending by remember { mutableStateOf<Pair<SshHost, String>?>(null) }
    var editingHost by remember { mutableStateOf<SshHost?>(null) }

    val allHosts by store.hosts.collectAsState()
    val groups = remember(allHosts) { allHosts.map { it.groupName }.filter { it.isNotBlank() }.distinct() }

    // 编辑模式：加载既有会话
    //
    // P1-3（与 F-35 同型缺陷）：handoff 导入是"先 upsert、再 navigate"，hosts 流可能比导航晚一拍，
    // 原实现只读一次快照、取不到就 `return` → 竞态命中时页面是一片全空表单（用户以为导入失败）。
    // 现在与 TerminalDestination 的 F-35 解法对齐：
    //   ① 按 `collectAsState()` 的实时列表派生（不再只读一次快照）；
    //   ② 取不到时最多等 2s，每 100ms 复查一次；
    //   ③ 超时仍取不到才判定主键不存在，并给可读提示（不再静默空白）。
    val hostMissingText = stringResource(R.string.host_edit_load_failed)
    LaunchedEffect(hostId, allHosts) {
        if (hostId == null) return@LaunchedEffect
        // 已加载过同一主键：不再用 store 快照覆盖用户正在编辑的内容
        if (editingHost?.id == hostId) return@LaunchedEffect
        var h = allHosts.firstOrNull { it.id == hostId }
        if (h == null) {
            var waitedMs = 0
            while (waitedMs < 2000 && store.hosts.value.none { it.id == hostId }) {
                delay(100)
                waitedMs += 100
            }
            h = store.hosts.value.firstOrNull { it.id == hostId }
        }
        if (h == null) {
            // 表单保持为空，但给出可观测反馈（不是静默失效）
            snackbar.showSnackbar(hostMissingText)
            return@LaunchedEffect
        }
        editingHost = h
        name = h.name
        host = h.host
        port = h.port.toString()
        username = h.username
        comment = h.comment
        labelIndex = h.labelColorIndex
        groupName = h.groupName
        authMode = h.authMode
        autoKnock = h.autoKnock
        encoding = h.encoding
        startupCmd = h.startupCommand
        keepaliveSec = h.keepaliveSec.toString()
        gatewayMode = h.gatewayMode
        gatewayResourceId = h.gatewayResourceId
    }

    fun buildHost(): SshHost = SshHost(
        id = editingHost?.id ?: java.util.UUID.randomUUID().toString(),
        name = name.trim(),
        host = host.trim(),
        port = port.toIntOrNull()?.coerceIn(1, 65535) ?: 22,
        username = username.trim(),
        comment = comment.trim(),
        labelColorIndex = labelIndex,
        groupName = groupName.trim(),
        authMode = authMode,
        secretRef = when (authMode) {
            AuthMode.PASSWORD -> password
            AuthMode.PRIVATE_KEY -> privateKey
            AuthMode.PPK -> ppkPayload
        },
        autoKnock = autoKnock,
        encoding = encoding,
        startupCommand = startupCmd,
        keepaliveSec = keepaliveSec.toIntOrNull()?.coerceIn(0, 3600) ?: 30,
        gatewayMode = gatewayMode,
        gatewayResourceId = gatewayResourceId,
        latencyMs = editingHost?.latencyMs,
        status = editingHost?.status ?: cn.easyssh.app.ui.HostStatus.OFFLINE,
    )

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        snackbarHost = { SnackbarHost(snackbar) },
        bottomBar = {
            // F-34（真机取证：编辑页「保存」bounds [806,2238][892,2256]，屏高 2376，距底仅 129px →
            // 触摸被系统底部手势区吞掉）：整个底部操作条作为 Surface 撑到窗口底，
            // 内部用 navigationBarsPadding() 吃掉导航栏 inset，再额外留 24dp 手势安全间距，
            // 保证最底部可点按钮距屏底 ≥160px；imePadding() 兜住软键盘弹出遮挡（adjustResize 之外的保险）。
            Surface(
                color = MaterialTheme.colorScheme.surface,
                shadowElevation = 8.dp,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .navigationBarsPadding()
                        .imePadding()
                        .padding(
                            start = Dimens.SpacingLg,
                            end = Dimens.SpacingLg,
                            top = Dimens.SpacingMd,
                            // 底部 = 常规间距 + 24dp 手势区安全距离（F-34，见文件末 BottomBarGestureSafeGap）
                            bottom = Dimens.SpacingMd + BottomBarGestureSafeGap,
                        ),
                    verticalArrangement = Arrangement.spacedBy(Dimens.SpacingSm),
                ) {
                    // 次要操作行：保存（outlined）+ 测试连接（outlined）
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        OutlinedButton(
                            onClick = {
                                val h = buildHost()
                                nameError = h.name.isBlank()
                                hostError = h.host.isBlank()
                                if (nameError || hostError) return@OutlinedButton
                                scope.launch {
                                    store.upsert(h)
                                    val action = snackbar.showSnackbar(
                                        message = savedText,
                                        actionLabel = connectNowText,
                                        duration = androidx.compose.material3.SnackbarDuration.Long,
                                    )
                                    if (action == androidx.compose.material3.SnackbarResult.ActionPerformed) {
                                        onSave(h, true) // 保存并立即连接
                                    }
                                }
                            },
                            modifier = Modifier
                                .weight(1f)
                                .height(Dimens.BtnPrimaryHeight),
                            shape = RoundedCornerShape(Dimens.ButtonRadius),
                        ) {
                            EText(text = stringResource(R.string.btn_save), maxLines = 1)
                        }
                        OutlinedButton(
                            onClick = {
                                val h = buildHost()
                                if (h.name.isBlank() || h.host.isBlank()) {
                                    nameError = h.name.isBlank()
                                    hostError = h.host.isBlank()
                                    return@OutlinedButton
                                }
                                scope.launch {
                                    testing = true
                                    val r = tester.test(h)
                                    testing = false
                                    if (r.isNewFingerprint && r.fingerprintSha256 != null) {
                                        fingerprintPending = h to r.fingerprintSha256
                                    } else {
                                        testResult = r
                                    }
                                }
                            },
                            enabled = !testing,
                            modifier = Modifier
                                .weight(1f)
                                .height(Dimens.BtnPrimaryHeight),
                            shape = RoundedCornerShape(Dimens.ButtonRadius),
                        ) {
                            if (testing) {
                                CircularProgressIndicator(modifier = Modifier.size(18.dp), strokeWidth = 2.dp)
                                Spacer(Modifier.width(Dimens.SpacingSm))
                            }
                            EText(
                                text = stringResource(R.string.btn_test_connection),
                                maxLines = 1,
                            )
                        }
                    }
                    // 主操作：保存并连接（主色实心，全宽；对应 §6.2「保存后立即连接」）
                    Button(
                        onClick = {
                            val h = buildHost()
                            nameError = h.name.isBlank()
                            hostError = h.host.isBlank()
                            if (nameError || hostError) return@Button
                            scope.launch {
                                store.upsert(h)
                                onSave(h, true) // 保存后立即连接（宿主接线决定是否跳终端）
                                // 可观测状态变化：宿主未跳转时仍给出「已保存」反馈
                                snackbar.showSnackbar(savedText)
                            }
                        },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(Dimens.BtnPrimaryHeight),
                        shape = RoundedCornerShape(Dimens.ButtonRadius),
                    ) {
                        EText(text = stringResource(R.string.btn_save_and_connect), maxLines = 1)
                    }
                }
            }
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .padding(innerPadding)
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            // —— 1. 基础 ——
            ExpandableSection(
                title = stringResource(R.string.section_basic),
                expanded = secBasic,
                onToggle = { secBasic = !secBasic },
            ) {
                FormLabel(stringResource(R.string.field_name))
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it; nameError = false },
                    singleLine = true,
                    isError = nameError,
                    supportingText = if (nameError) {
                        { EText(stringResource(R.string.error_name_required), maxLines = 1, color = p.danger) }
                    } else null,
                    modifier = Modifier.fillMaxWidth(),
                )
                FormLabel(stringResource(R.string.field_host))
                OutlinedTextField(
                    value = host,
                    onValueChange = { host = it; hostError = false },
                    singleLine = true,
                    isError = hostError,
                    supportingText = if (hostError) {
                        { EText(stringResource(R.string.error_host_required), maxLines = 1, color = p.danger) }
                    } else null,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingMd)) {
                    Column(modifier = Modifier.weight(1f)) {
                        FormLabel(stringResource(R.string.field_port))
                        OutlinedTextField(
                            value = port,
                            onValueChange = { port = it.filter { c -> c.isDigit() }.take(5) },
                            singleLine = true,
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    Column(modifier = Modifier.weight(1f)) {
                        FormLabel(stringResource(R.string.field_username))
                        OutlinedTextField(
                            value = username,
                            onValueChange = { username = it },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
                FormLabel(stringResource(R.string.field_comment))
                OutlinedTextField(
                    value = comment,
                    onValueChange = { comment = it },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                FormLabel(stringResource(R.string.field_group))
                GroupPicker(
                    value = groupName,
                    suggestions = groups,
                    onValueChange = { groupName = it },
                )
                FormLabel(stringResource(R.string.field_label_color))
                Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingMd)) {
                    LabelPalette.colors.forEachIndexed { idx, color ->
                        Box(
                            modifier = Modifier
                                .size(32.dp)
                                .clip(CircleShape)
                                .clickable { labelIndex = if (labelIndex == idx) -1 else idx }
                                .padding(4.dp)
                                .clip(CircleShape)
                                .background(color)
                                .then(
                                    if (labelIndex == idx) {
                                        Modifier.border(2.dp, p.accent, CircleShape)
                                    } else Modifier
                                ),
                        )
                    }
                }
            }

            // —— 2. 认证（三选一） ——
            ExpandableSection(
                title = stringResource(R.string.section_auth),
                expanded = secAuth,
                onToggle = { secAuth = !secAuth },
            ) {
                // 认证三选：chips 横滚防 en/ko 超宽溢出（§5.5）
                androidx.compose.foundation.lazy.LazyRow(
                    horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm),
                ) {
                    item {
                        FilterChip(
                            selected = authMode == AuthMode.PASSWORD,
                            onClick = { authMode = AuthMode.PASSWORD },
                            label = { EText(stringResource(R.string.auth_password), maxLines = 1) },
                        )
                    }
                    item {
                        FilterChip(
                            selected = authMode == AuthMode.PRIVATE_KEY,
                            onClick = { authMode = AuthMode.PRIVATE_KEY },
                            label = { EText(stringResource(R.string.auth_private_key), maxLines = 1) },
                        )
                    }
                    item {
                        FilterChip(
                            selected = authMode == AuthMode.PPK,
                            onClick = { authMode = AuthMode.PPK },
                            label = { EText(stringResource(R.string.auth_ppk), maxLines = 1) },
                        )
                    }
                }
                when (authMode) {
                    AuthMode.PASSWORD -> {
                        FormLabel(stringResource(R.string.field_password))
                        OutlinedTextField(
                            value = password,
                            onValueChange = { password = it },
                            singleLine = true,
                            visualTransformation =
                                if (showPassword) VisualTransformation.None else PasswordVisualTransformation(),
                            trailingIcon = {
                                TextButton(onClick = { showPassword = !showPassword }) {
                                    EText(
                                        stringResource(
                                            if (showPassword) R.string.hide_password else R.string.show_password
                                        ),
                                        maxLines = 1,
                                        fontSize = 12.sp,
                                    )
                                }
                            },
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    AuthMode.PRIVATE_KEY -> {
                        Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                            // 从文件导入：SAF 选文件（text/* + octet-stream），读入后校验并填 privateKey
                            TextButton(
                                onClick = {
                                    keyFileLauncher.launch(
                                        arrayOf("text/*", "application/octet-stream"),
                                    )
                                },
                            ) {
                                EText(stringResource(R.string.key_import_from_file), maxLines = 1)
                            }
                            TextButton(onClick = { /* 粘贴：聚焦下方输入框 */ }) {
                                EText(stringResource(R.string.key_paste), maxLines = 1)
                            }
                            TextButton(onClick = { /* 扫码导入（E6） */ }) {
                                EText(stringResource(R.string.key_scan), maxLines = 1)
                            }
                        }
                        FormLabel(stringResource(R.string.field_private_key))
                        OutlinedTextField(
                            value = privateKey,
                            onValueChange = { privateKey = it },
                            minLines = 3,
                            maxLines = 6,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                    AuthMode.PPK -> {
                        Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                            TextButton(onClick = { /* PPK 文件导入 */ }) {
                                EText(stringResource(R.string.key_file_import), maxLines = 1)
                            }
                            TextButton(onClick = { /* 扫码导入（E6） */ }) {
                                EText(stringResource(R.string.key_scan), maxLines = 1)
                            }
                        }
                        FormLabel(stringResource(R.string.field_ppk))
                        OutlinedTextField(
                            value = ppkPayload,
                            onValueChange = { ppkPayload = it },
                            minLines = 3,
                            maxLines = 6,
                            modifier = Modifier.fillMaxWidth(),
                        )
                    }
                }
            }

            // —— 3. 高级 ——
            ExpandableSection(
                title = stringResource(R.string.section_advanced),
                expanded = secAdvanced,
                onToggle = { secAdvanced = !secAdvanced },
            ) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(modifier = Modifier.weight(1f)) {
                        EText(stringResource(R.string.field_auto_knock), maxLines = 1, fontSize = 15.sp)
                        EText(
                            stringResource(R.string.field_auto_knock_hint),
                            maxLines = 1,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Switch(checked = autoKnock, onCheckedChange = { autoKnock = it })
                }
                FormLabel(stringResource(R.string.field_encoding))
                EncodingPicker(value = encoding, onValueChange = { encoding = it })
                FormLabel(stringResource(R.string.field_startup_cmd))
                OutlinedTextField(
                    value = startupCmd,
                    onValueChange = { startupCmd = it },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                FormLabel(stringResource(R.string.field_keepalive))
                OutlinedTextField(
                    value = keepaliveSec,
                    onValueChange = { keepaliveSec = it.filter { c -> c.isDigit() }.take(4) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    modifier = Modifier.fillMaxWidth(),
                )
            }

            // —— 4. 网关 ——
            ExpandableSection(
                title = stringResource(R.string.section_gateway),
                expanded = secGateway,
                onToggle = { secGateway = !secGateway },
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                    FilterChip(
                        selected = !gatewayMode,
                        onClick = { gatewayMode = false },
                        label = { EText(stringResource(R.string.gateway_direct), maxLines = 1) },
                    )
                    FilterChip(
                        selected = gatewayMode,
                        onClick = { gatewayMode = true },
                        label = { EText(stringResource(R.string.gateway_via), maxLines = 1) },
                    )
                }
                AnimatedVisibility(visible = gatewayMode) {
                    Column {
                        FormLabel(stringResource(R.string.gateway_resource))
                        GatewayPicker(
                            selectedId = gatewayResourceId,
                            options = DEMO_GATEWAY_OPTIONS,
                            onSelected = { gatewayResourceId = it },
                        )
                        EText(
                            stringResource(R.string.gateway_config_hint),
                            maxLines = 2,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }

            // —— 测试结果条 ——
            testResult?.let { r ->
                Surface(
                    shape = RoundedCornerShape(Dimens.CardRadius),
                    color = if (r.success) p.success.copy(alpha = 0.12f) else p.danger.copy(alpha = 0.12f),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    ETextMetric(
                        text = (if (r.success) {
                            stringResource(R.string.test_ok, formatLatency(r.latencyMs))
                        } else {
                            stringResource(R.string.test_fail, r.message ?: "")
                        }),
                        maxLines = 2,
                        fontSize = 13.sp,
                        color = if (r.success) p.success else p.danger,
                        modifier = Modifier.padding(Dimens.SpacingMd),
                    )
                }
            }
            Spacer(Modifier.height(Dimens.SpacingLg))
        }
    }

    // —— known_hosts 首连指纹确认（同 Windows 安全语义） ——
    val fp = fingerprintPending
    if (fp != null) {
        AlertDialog(
            onDismissRequest = { fingerprintPending = null },
            title = { EText(stringResource(R.string.fingerprint_title), maxLines = 2, fontWeight = FontWeight.SemiBold) },
            text = {
                Column {
                    EText(stringResource(R.string.fingerprint_text), maxLines = 4, fontSize = 13.sp)
                    Spacer(Modifier.height(Dimens.SpacingMd))
                    ETextMetric(
                        text = "SHA256: ${fp.second}",
                        maxLines = 3,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                }
            },
            confirmButton = {
                // §5.5 对话框按钮组超宽 → Column 堆叠
                Column(modifier = Modifier.fillMaxWidth()) {
                    TextButton(
                        onClick = {
                            scope.launch {
                                knownHosts.accept(fp.first.host, fp.second)
                                testResult = TestResult(success = true, latencyMs = null, fingerprintSha256 = fp.second)
                            }
                            fingerprintPending = null
                        },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(Dimens.ActionItemHeight),
                    ) {
                        EText(stringResource(R.string.fingerprint_accept), color = p.accent, maxLines = 1)
                    }
                    TextButton(
                        onClick = {
                            testResult = TestResult(success = false, message = "fingerprint-rejected")
                            fingerprintPending = null
                        },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(Dimens.ActionItemHeight),
                    ) {
                        EText(stringResource(R.string.fingerprint_reject), color = p.danger, maxLines = 1)
                    }
                }
            },
        )
    }
}

private val DEMO_GATEWAY_OPTIONS = listOf(
    GatewayOption("gw-1", "gateway-01"),
    GatewayOption("gw-2", "gateway-02"),
)

/**
 * F-34：底部操作条的手势区安全距离。
 * 原「保存」距屏底仅 129px（屏高 2376）→ 落在系统底部手势区，连点无效。
 * 现在底部条 = navigationBarsPadding()（导航栏 inset）+ SpacingMd(12dp) + 本常量(24dp)，
 * 实测基准 129px + 24dp×(density 3.0)=201px、×2.0=177px，均 ≥160px 要求。
 */
private val BottomBarGestureSafeGap: Dp = 24.dp

/* ==================== §6.2 私钥文件导入（SAF 读取 + 校验） ==================== */

/** 私钥文件读取上限：64KB（超出即拒绝，绝不把大文件塞进表单/存储） */
private const val KEY_FILE_MAX_BYTES = 64 * 1024

/** 文件导入结果（全部为可读错误，调用侧一律转 Snackbar，不抛异常） */
private sealed interface KeyFileRead {
    /** 成功：已收敛为 UTF-8 文本；displayName/bytes 仅用于提示 */
    class Ok(val text: String, val displayName: String, val bytes: Int) : KeyFileRead
    object TooLarge : KeyFileRead
    object Empty : KeyFileRead
    /** 既不含 "-----BEGIN" 也不含 "PuTTY-User-Key-File"，或含二进制 NUL */
    object NotAKey : KeyFileRead
    class Failed(val detail: String) : KeyFileRead
}

/** 取 SAF 文档显示名（查询失败时退回 Uri 末段，绝不抛） */
private fun keyFileDisplayName(resolver: ContentResolver, uri: Uri): String = try {
    resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
        val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
        if (c.moveToFirst() && idx >= 0) c.getString(idx) else null
    } ?: uri.lastPathSegment ?: "private-key"
} catch (e: Exception) {
    uri.lastPathSegment ?: "private-key"
}

/**
 * 读取并校验用户选中的私钥文件：
 * - 长度 ≤ 64KB（边读边计数，超限立即停读）；
 * - 含 "-----BEGIN"（OpenSSH/PEM）或 "PuTTY-User-Key-File"（PPK）之一；
 * - 含 NUL / 空白 → 判定非私钥文本。
 */
private fun readKeyFile(context: Context, uri: Uri): KeyFileRead {
    val resolver = context.contentResolver
    val displayName = keyFileDisplayName(resolver, uri)

    val stream = try {
        resolver.openInputStream(uri)
    } catch (e: Exception) {
        return KeyFileRead.Failed(e.message ?: e.javaClass.simpleName)
    } ?: return KeyFileRead.Failed("openInputStream=null")

    var bytes: ByteArray? = null
    try {
        stream.use { input ->
            val out = java.io.ByteArrayOutputStream()
            val buf = ByteArray(8 * 1024)
            var total = 0
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                total += n
                // 超限：不再继续读，直接由 use 的 finally 关闭流
                if (total > KEY_FILE_MAX_BYTES) return KeyFileRead.TooLarge
                out.write(buf, 0, n)
            }
            bytes = out.toByteArray()
        }
    } catch (e: Exception) {
        return KeyFileRead.Failed(e.message ?: e.javaClass.simpleName)
    }

    val raw = bytes ?: return KeyFileRead.Failed("stream=null")
    if (raw.isEmpty()) return KeyFileRead.Empty
    if (raw.any { it == 0.toByte() }) return KeyFileRead.NotAKey

    val text = String(raw, Charsets.UTF_8)
    if (text.isBlank()) return KeyFileRead.Empty
    val looksLikeKey = text.contains("-----BEGIN") || text.contains("PuTTY-User-Key-File")
    if (!looksLikeKey) return KeyFileRead.NotAKey
    // 统一收尾为单个换行，避免双击导入拼出两把连体密钥
    return KeyFileRead.Ok(text.trimEnd() + "\n", displayName, raw.size)
}

/** 表单 label：独立一行（§5.5 表单规则） */
@Composable
private fun FormLabel(text: String) {
    EText(
        text = text,
        maxLines = 1,
        fontSize = 13.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(top = Dimens.SpacingXs),
    )
}

/** 分组输入 + 建议下拉 */
@Composable
private fun GroupPicker(
    value: String,
    suggestions: List<String>,
    onValueChange: (String) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    Column {
        OutlinedTextField(
            value = value,
            onValueChange = onValueChange,
            singleLine = true,
            trailingIcon = {
                Box {
                    Icon(
                        Icons.Filled.ArrowDropDown,
                        contentDescription = null,
                        modifier = Modifier.clickable(enabled = suggestions.isNotEmpty()) { expanded = true },
                    )
                    DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
                        suggestions.forEach { g ->
                            DropdownMenuItem(
                                text = { EText(g, maxLines = 1) },
                                onClick = { onValueChange(g); expanded = false },
                                modifier = Modifier.height(Dimens.ActionItemHeight),
                            )
                        }
                    }
                }
            },
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

private val ENCODINGS = listOf("UTF-8", "GBK", "BIG5", "EUC-KR", "Shift_JIS")

@Composable
private fun EncodingPicker(value: String, onValueChange: (String) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Column {
        OutlinedTextField(
            value = value,
            onValueChange = { },
            readOnly = true,
            singleLine = true,
            trailingIcon = {
                Icon(
                    Icons.Filled.ArrowDropDown,
                    contentDescription = null,
                    modifier = Modifier.clickable { expanded = true },
                )
            },
            modifier = Modifier.fillMaxWidth(),
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            ENCODINGS.forEach { enc ->
                DropdownMenuItem(
                    text = { EText(enc, maxLines = 1, tabular = true) },
                    onClick = { onValueChange(enc); expanded = false },
                    modifier = Modifier.height(Dimens.ActionItemHeight),
                )
            }
        }
    }
}

@Composable
private fun GatewayPicker(
    selectedId: String,
    options: List<GatewayOption>,
    onSelected: (String) -> Unit,
) {
    var expanded by remember { mutableStateOf(false) }
    val selectedLabel = options.firstOrNull { it.id == selectedId }?.label
    Column {
        OutlinedTextField(
            value = selectedLabel ?: "",
            onValueChange = { },
            readOnly = true,
            singleLine = true,
            placeholder = { EText(stringResource(R.string.gateway_pick_resource), color = MaterialTheme.colorScheme.onSurfaceVariant) },
            trailingIcon = {
                Icon(
                    Icons.Filled.ArrowDropDown,
                    contentDescription = null,
                    modifier = Modifier.clickable(enabled = options.isNotEmpty()) { expanded = true },
                )
            },
            modifier = Modifier.fillMaxWidth(),
        )
        DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
            options.forEach { opt ->
                DropdownMenuItem(
                    text = { EText(opt.label, maxLines = 1) },
                    onClick = { onSelected(opt.id); expanded = false },
                    modifier = Modifier.height(Dimens.ActionItemHeight),
                )
            }
        }
    }
}
