package cn.easyssh.app.ui.pages

import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Slider
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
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
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.easyssh.app.BuildConfig
import cn.easyssh.app.R
import cn.easyssh.app.bridge.OtaError
import cn.easyssh.app.bridge.OtaInstaller
import cn.easyssh.app.bridge.SshBridge
import cn.easyssh.app.ui.Dimens
import cn.easyssh.app.ui.EText
import cn.easyssh.app.ui.ETextMetric
import cn.easyssh.app.ui.LocalEasySshPalette
import cn.easyssh.app.ui.LocalHostStore
import cn.easyssh.app.ui.LocalKnownHostStore
import cn.easyssh.app.ui.LocalLocaleController
import cn.easyssh.app.ui.LocalMacroStore
import cn.easyssh.app.ui.LocalQuickCmdStore
import cn.easyssh.app.ui.LocalPinManager
import cn.easyssh.app.ui.LocalSecretKeyVault
import cn.easyssh.app.ui.LocalSettingsStore
import cn.easyssh.app.ui.LocalTerminalBridge
import cn.easyssh.app.ui.SettingRow
import cn.easyssh.app.ui.SubPageScaffold
import cn.easyssh.app.ui.ThemeMode
import cn.easyssh.app.ui.themeModeFromName
import cn.easyssh.app.ui.OTA_MANIFEST_DEFAULT_URL
import cn.easyssh.app.ui.ota.OtaAutoCheckPolicy
import cn.easyssh.app.ui.toStorageName
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * §6.6 我的（设置）：分组设置列表（安全/连接/外观/语言/升级反馈关于）。
 *
 * 签名固定（ad-found 接线）：
 *   MeScreen(onOpen = { dest -> nav "me/$dest" })   dest ∈ security/gateway/sync/appearance/language/about
 */
@Composable
fun MeScreen(onOpen: (String) -> Unit) {
    val settings = LocalSettingsStore.current
    val scope = rememberCoroutineScope()

    val lockEnabled by settings.lockEnabled.collectAsState()
    val themeModeName by settings.themeMode.collectAsState()
    val language by settings.language.collectAsState()

    LazyColumn(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background),
        contentPadding = PaddingValues(vertical = Dimens.SpacingMd),
    ) {
        // —— 安全 ——
        item { GroupHeader(stringResource(R.string.me_group_security)) }
        item {
            AppLockRow(
                lockEnabled = lockEnabled,
                onToggle = { on ->
                    if (!on) {
                        scope.launch { settings.setLockEnabled(false) }
                    } else {
                        scope.launch { settings.setLockEnabled(true) }
                    }
                },
            )
            HorizontalDivider()
        }
        item {
            SettingRow(
                title = stringResource(R.string.me_key_manager),
                subtitle = stringResource(R.string.me_key_manager_sub),
                onClick = { onOpen("security") },
            )
            HorizontalDivider()
        }
        item {
            SettingRow(
                title = stringResource(R.string.me_known_hosts),
                subtitle = stringResource(R.string.me_known_hosts_sub),
                onClick = { onOpen("security") },
            )
            HorizontalDivider()
        }
        // —— 连接 ——
        item { GroupHeader(stringResource(R.string.me_group_connection)) }
        item {
            SettingRow(
                title = stringResource(R.string.me_gateway),
                onClick = { onOpen("gateway") },
            )
            HorizontalDivider()
        }
        item {
            SettingRow(
                title = stringResource(R.string.me_spa_defaults),
                onClick = { onOpen("gateway") },
            )
            HorizontalDivider()
        }
        item {
            SettingRow(
                title = stringResource(R.string.me_sync),
                subtitle = stringResource(R.string.me_sync_sub),
                onClick = { onOpen("sync") },
            )
            HorizontalDivider()
        }
        // —— 外观 / 语言 ——
        item { GroupHeader(stringResource(R.string.me_group_appearance)) }
        item {
            SettingRow(
                title = stringResource(R.string.me_appearance),
                valueText = stringResource(themeModeLabel(themeModeFromName(themeModeName))),
                onClick = { onOpen("appearance") },
            )
            HorizontalDivider()
        }
        item {
            SettingRow(
                title = stringResource(R.string.me_language),
                valueText = languageDisplay(language),
                onClick = { onOpen("language") },
            )
            HorizontalDivider()
        }
        // —— 升级 / 反馈 / 关于 ——
        item { GroupHeader(stringResource(R.string.me_group_about)) }
        item {
            SettingRow(
                title = stringResource(R.string.me_upgrade),
                onClick = { onOpen("about") },
            )
            HorizontalDivider()
        }
        item {
            // §2.15 反馈/日志：原「反馈」占位行（指向 about）改为真实入口「反馈与建议」→ me/feedback
            SettingRow(
                title = stringResource(R.string.me_feedback_entry),
                subtitle = stringResource(R.string.me_feedback_entry_sub),
                onClick = { onOpen("feedback") },
            )
            HorizontalDivider()
        }
        item {
            SettingRow(
                title = stringResource(R.string.me_about),
                onClick = { onOpen("about") },
            )
            HorizontalDivider()
        }
    }
}

@Composable
private fun GroupHeader(text: String) {
    EText(
        text = text,
        maxLines = 1,
        fontSize = 13.sp,
        fontWeight = FontWeight.SemiBold,
        color = LocalEasySshPalette.current.accent,
        modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm),
    )
}

private fun themeModeLabel(mode: ThemeMode): Int = when (mode) {
    ThemeMode.DARK -> R.string.theme_dark
    ThemeMode.LIGHT -> R.string.theme_light
    ThemeMode.SYSTEM -> R.string.theme_system
}

private fun languageDisplay(tag: String): String = when (tag) {
    "zh-TW" -> "繁體中文"
    "en" -> "English"
    "ko" -> "한국어"
    else -> "简体中文"
}

// ————————————————— 安全子页 —————————————————

/** 安全：启动锁开关 / 生物识别 / known_hosts 指纹列表（删除）/ 密钥生成（E5 keygen） */
@Composable
fun SecurityScreen(onBack: () -> Unit) {
    val settings = LocalSettingsStore.current
    val knownHosts = LocalKnownHostStore.current
    val vault = LocalSecretKeyVault.current
    val pinManager = LocalPinManager.current
    val clipboard = LocalClipboardManager.current
    val scope = rememberCoroutineScope()
    val p = LocalEasySshPalette.current

    val lockEnabled by settings.lockEnabled.collectAsState()
    val lockTimeoutMin by settings.lockTimeoutMin.collectAsState()
    val entries by knownHosts.entries.collectAsState()

    // —— 密钥生成（E5：SshBridge.keyGenerate → PKCS#8 加密 PEM） ——
    var algo by rememberSaveable { mutableStateOf("ed25519") }
    var rsaBits by rememberSaveable { mutableStateOf("3072") }
    var keyPass by rememberSaveable { mutableStateOf("") }
    var keygenBusy by rememberSaveable { mutableStateOf(false) }
    var keygenMsg by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    var genResult by remember { mutableStateOf<org.json.JSONObject?>(null) }
    val savedKeys = remember { mutableStateOf(vault?.list().orEmpty()) }

    fun runKeygen() {
        if (keygenBusy) return
        keygenBusy = true
        genResult = null
        keygenMsg = null
        scope.launch {
            try {
                val out = if (keygenBusy) null else SshBridge.keyGenerate(
                    algo,
                    if (algo == "rsa") rsaBits.toIntOrNull() else null,
                    keyPass.ifBlank { null },
                )
                val j = org.json.JSONObject(out ?: throw IllegalStateException("bridge-not-ready"))
                genResult = j
                keygenMsg = true to "已生成 ${j.optString("algo")} 密钥（" +
                    (if (j.optBoolean("encrypted")) "加密" else "明文") + " PEM）"
            } catch (e: Exception) {
                keygenMsg = false to (e.message ?: e.toString())
            }
            keygenBusy = false
        }
    }

    SubPageScaffold(title = stringResource(R.string.me_security_page), onBack = onBack) {
        Column(modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState())) {
            // —— C-02 主密码（与桌面同源）：启动锁 PIN 与 .esshbak 的根口令 ——
            var masterpwSet by remember { mutableStateOf(pinManager?.hasMasterpw() == true) }
            var masterpwUnlocked by remember { mutableStateOf(pinManager?.isMasterpwUnlocked() == true) }
            var mpPw1 by rememberSaveable { mutableStateOf("") }
            var mpPw2 by rememberSaveable { mutableStateOf("") }
            var mpOldPw by rememberSaveable { mutableStateOf("") }
            var mpNewPw by rememberSaveable { mutableStateOf("") }
            var mpBusy by remember { mutableStateOf(false) }
            var mpMsg by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
            val mpTooShort = stringResource(R.string.me_masterpw_too_short)
            val mpMismatch = stringResource(R.string.me_masterpw_mismatch)
            val mpWrongOld = stringResource(R.string.me_masterpw_wrong_old)
            // onClick / launch 内非组合上下文，须提前取字面量（stringResource 只能在组合期调用）
            val mpDoneText = stringResource(R.string.me_masterpw_done)
            val mpChangedText = stringResource(R.string.me_masterpw_changed)
            val mpLockedText = stringResource(R.string.me_masterpw_locked)

            EText(
                text = stringResource(R.string.me_masterpw_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
                modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingMd),
            )
            Column(modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm)) {
                EText(
                    text = stringResource(R.string.me_masterpw_hint),
                    maxLines = 3,
                    fontSize = 12.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(Dimens.SpacingSm))
                if (!masterpwSet) {
                    OutlinedTextField(
                        value = mpPw1,
                        onValueChange = { mpPw1 = it },
                        singleLine = true,
                        label = { EText(stringResource(R.string.me_masterpw_new), maxLines = 1) },
                        visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(Dimens.SpacingSm))
                    OutlinedTextField(
                        value = mpPw2,
                        onValueChange = { mpPw2 = it },
                        singleLine = true,
                        label = { EText(stringResource(R.string.me_masterpw_confirm), maxLines = 1) },
                        visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(Dimens.SpacingSm))
                    Button(
                        onClick = {
                            if (mpBusy) return@Button
                            if (mpPw1.length < 8) {
                                mpMsg = false to mpTooShort
                            } else if (mpPw1 != mpPw2) {
                                mpMsg = false to mpMismatch
                            } else {
                                mpBusy = true
                                scope.launch {
                                    // Argon2id(64MiB,t=3) 约数百 ms：切 IO 避免卡 UI
                                    val ok = withContext(Dispatchers.IO) {
                                        pinManager?.setMasterpw(mpPw1) == true
                                    }
                                    mpBusy = false
                                    mpMsg = ok to mpDoneText
                                    if (ok) {
                                        masterpwSet = true
                                        masterpwUnlocked = true
                                        mpPw1 = ""
                                        mpPw2 = ""
                                    }
                                }
                            }
                        },
                        enabled = !mpBusy,
                        modifier = Modifier.fillMaxWidth().height(Dimens.BtnPrimaryHeight),
                        shape = RoundedCornerShape(Dimens.ButtonRadius),
                    ) {
                        EText(
                            if (mpBusy) stringResource(R.string.me_masterpw_busy)
                            else stringResource(R.string.me_masterpw_set),
                            maxLines = 1,
                        )
                    }
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        EText(
                            text = stringResource(R.string.me_masterpw_set_done),
                            maxLines = 1,
                            fontSize = 13.sp,
                            color = p.success,
                            modifier = Modifier.weight(1f),
                        )
                        TextButton(
                            onClick = {
                                pinManager?.lockMasterpw()
                                masterpwUnlocked = false
                                mpMsg = true to mpLockedText
                            },
                            modifier = Modifier.height(Dimens.TouchTargetMin),
                        ) {
                            EText(stringResource(R.string.me_masterpw_lock_now), maxLines = 1, color = p.warning)
                        }
                    }
                    Spacer(Modifier.height(Dimens.SpacingSm))
                    OutlinedTextField(
                        value = mpOldPw,
                        onValueChange = { mpOldPw = it },
                        singleLine = true,
                        label = { EText(stringResource(R.string.me_masterpw_old), maxLines = 1) },
                        visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(Dimens.SpacingSm))
                    OutlinedTextField(
                        value = mpNewPw,
                        onValueChange = { mpNewPw = it },
                        singleLine = true,
                        label = { EText(stringResource(R.string.me_masterpw_new), maxLines = 1) },
                        visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(Dimens.SpacingSm))
                    OutlinedButton(
                        onClick = {
                            if (mpBusy) return@OutlinedButton
                            if (mpNewPw.length < 8) {
                                mpMsg = false to mpTooShort
                            } else {
                                mpBusy = true
                                scope.launch {
                                    val ok = withContext(Dispatchers.IO) {
                                        pinManager?.changeMasterpw(mpOldPw, mpNewPw) == true
                                    }
                                    mpBusy = false
                                    if (ok) {
                                        masterpwUnlocked = true
                                        mpOldPw = ""
                                        mpNewPw = ""
                                        mpMsg = true to mpChangedText
                                    } else {
                                        mpMsg = false to mpWrongOld
                                    }
                                }
                            }
                        },
                        enabled = !mpBusy,
                        modifier = Modifier.fillMaxWidth().height(Dimens.BtnPrimaryHeight),
                    ) {
                        EText(stringResource(R.string.me_masterpw_change), maxLines = 1)
                    }
                    if (!masterpwUnlocked) {
                        Spacer(Modifier.height(Dimens.SpacingXs))
                        EText(
                            text = stringResource(R.string.me_masterpw_locked_hint),
                            maxLines = 2,
                            fontSize = 12.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                mpMsg?.let { (ok, msg) ->
                    Spacer(Modifier.height(Dimens.SpacingXs))
                    EText(
                        text = msg,
                        maxLines = 2,
                        fontSize = 12.sp,
                        color = if (ok) p.success else p.danger,
                    )
                }
            }
            HorizontalDivider()

            AppLockRow(
                lockEnabled = lockEnabled,
                onToggle = { on ->
                    scope.launch { settings.setLockEnabled(on) }
                },
            )
            HorizontalDivider()
            SettingRow(
                title = stringResource(R.string.me_lock_timeout),
                valueText = stringResource(R.string.me_lock_timeout_value, lockTimeoutMin),
                onClick = { /* 超时选项由后续设置面板承载 */ },
            )
            HorizontalDivider()

            // —— 密钥生成（ed25519/rsa + PKCS#8；私钥进 EncryptedSharedPreferences） ——
            EText(
                text = stringResource(R.string.me_keygen_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
                modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingMd),
            )
            Column(modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm)) {
                Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                    FilterChip(
                        selected = algo == "ed25519",
                        onClick = { algo = "ed25519" },
                        label = { EText("ed25519", maxLines = 1) },
                    )
                    FilterChip(
                        selected = algo == "rsa",
                        onClick = { algo = "rsa" },
                        label = { EText("RSA", maxLines = 1) },
                    )
                }
                Spacer(Modifier.height(Dimens.SpacingSm))
                Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                    if (algo == "rsa") {
                        OutlinedTextField(
                            value = rsaBits,
                            onValueChange = { rsaBits = it.filter { c -> c.isDigit() }.take(4) },
                            singleLine = true,
                            label = { EText(stringResource(R.string.me_keygen_bits)) },
                            modifier = Modifier.weight(1f),
                        )
                    }
                    OutlinedTextField(
                        value = keyPass,
                        onValueChange = { keyPass = it },
                        singleLine = true,
                        label = { EText(stringResource(R.string.me_keygen_pass)) },
                        visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                        modifier = Modifier.weight(1f),
                    )
                }
                Spacer(Modifier.height(Dimens.SpacingSm))
                Button(
                    onClick = { runKeygen() },
                    enabled = !keygenBusy && vault != null,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(Dimens.BtnPrimaryHeight),
                    shape = RoundedCornerShape(Dimens.ButtonRadius),
                ) {
                    EText(
                        if (keygenBusy) stringResource(R.string.me_keygen_running)
                        else stringResource(R.string.me_keygen_run),
                        maxLines = 1,
                    )
                }
                keygenMsg?.let { (ok, msg) ->
                    Spacer(Modifier.height(Dimens.SpacingXs))
                    EText(
                        text = msg,
                        maxLines = 3,
                        fontSize = 12.sp,
                        color = if (ok) p.success else p.danger,
                    )
                }
                genResult?.let { j ->
                    Spacer(Modifier.height(Dimens.SpacingSm))
                    Surface(
                        shape = RoundedCornerShape(Dimens.CardRadius),
                        color = MaterialTheme.colorScheme.surfaceVariant,
                        modifier = Modifier.fillMaxWidth(),
                    ) {
                        Column(modifier = Modifier.padding(Dimens.SpacingMd)) {
                            ETextMetric(
                                text = j.optString("fingerprint"),
                                maxLines = 1,
                                fontSize = 12.sp,
                                color = p.accent,
                            )
                            Spacer(Modifier.height(Dimens.SpacingXs))
                            EText(
                                text = j.optString("pubLine"),
                                maxLines = 3,
                                fontSize = 11.sp,
                                tabular = true,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Spacer(Modifier.height(Dimens.SpacingSm))
                            Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                                TextButton(onClick = {
                                    clipboard.setText(AnnotatedString(j.optString("pubLine")))
                                }) { EText(stringResource(R.string.me_keygen_copy_pub), maxLines = 1) }
                                TextButton(onClick = {
                                    val id = java.util.UUID.randomUUID().toString()
                                    vault?.save(
                                        id = id,
                                        algo = j.optString("algo"),
                                        bits = j.optInt("bits"),
                                        pem = j.optString("privateKeyPem"),
                                        pubLine = j.optString("pubLine"),
                                        fingerprint = j.optString("fingerprint"),
                                    )
                                    savedKeys.value = vault?.list().orEmpty()
                                    // onClick 非组合上下文，直接用字面量（stringResource 仅限组合期）
                                    keygenMsg = true to "私钥已存入加密存储"
                                }) {
                                    EText(stringResource(R.string.me_keygen_save), maxLines = 1, color = p.accent)
                                }
                            }
                        }
                    }
                }
                if (savedKeys.value.isNotEmpty()) {
                    Spacer(Modifier.height(Dimens.SpacingMd))
                    EText(
                        text = stringResource(R.string.me_keygen_saved_list),
                        maxLines = 1,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    savedKeys.value.forEach { k ->
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Column(modifier = Modifier.weight(1f)) {
                                EText(
                                    text = "${k.algo}${if (k.bits > 0) "-${k.bits}" else ""} · ${k.fingerprint}",
                                    maxLines = 1,
                                    fontSize = 12.sp,
                                    tabular = true,
                                )
                            }
                            TextButton(onClick = {
                                vault?.delete(k.id)
                                savedKeys.value = vault?.list().orEmpty()
                            }) {
                                EText(stringResource(R.string.common_remove), maxLines = 1, color = p.danger)
                            }
                        }
                    }
                }
            }
            HorizontalDivider()

            EText(
                text = stringResource(R.string.me_known_hosts),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
                modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingMd),
            )
            entries.forEach { e ->
                Column(modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm)) {
                    EText(text = e.host, maxLines = 1, fontSize = 13.sp, fontWeight = FontWeight.SemiBold)
                    ETextMetric(
                        text = "SHA256: ${e.fingerprintSha256}",
                        maxLines = 2,
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    TextButton(onClick = { scope.launch { knownHosts.remove(e.id) } }) {
                        EText(stringResource(R.string.common_remove), maxLines = 1, color = p.danger)
                    }
                    HorizontalDivider()
                }
            }
            if (entries.isEmpty()) {
                EText(
                    stringResource(R.string.me_known_hosts_empty),
                    maxLines = 2,
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.fillMaxWidth().padding(Dimens.SpacingXl),
                    textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                )
            }
        }
    }
}

// ————————————————— 网关 / SPA 子页 —————————————————

/** 网关配置（600s JWT → WSS → loopback）+ SPA 默认参数 */
@Composable
fun GatewayScreen(onBack: () -> Unit) {
    val settings = LocalSettingsStore.current
    val scope = rememberCoroutineScope()
    val p = LocalEasySshPalette.current

    val gatewayUrl by settings.gatewayUrl.collectAsState()
    val gatewayToken by settings.gatewayToken.collectAsState()
    val spaPort by settings.spaDefaultPort.collectAsState()
    val spaTimeout by settings.spaDefaultTimeout.collectAsState()

    var urlDraft by rememberSaveable(gatewayUrl) { mutableStateOf(gatewayUrl) }
    var tokenDraft by rememberSaveable(gatewayToken) { mutableStateOf(gatewayToken) }
    var spaPortDraft by rememberSaveable(spaPort) { mutableStateOf(spaPort.toString()) }
    var spaTimeoutDraft by rememberSaveable(spaTimeout) { mutableStateOf(spaTimeout.toString()) }

    SubPageScaffold(title = stringResource(R.string.me_gateway_page), onBack = onBack) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            EText(
                stringResource(R.string.me_gateway_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            OutlinedTextField(
                value = urlDraft,
                onValueChange = { urlDraft = it },
                singleLine = true,
                label = { EText(stringResource(R.string.field_gateway_url)) },
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = tokenDraft,
                onValueChange = { tokenDraft = it },
                singleLine = true,
                label = { EText(stringResource(R.string.field_gateway_token)) },
                modifier = Modifier.fillMaxWidth(),
            )
            EText(
                stringResource(R.string.me_spa_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            OutlinedTextField(
                value = spaPortDraft,
                onValueChange = { spaPortDraft = it.filter { c -> c.isDigit() }.take(5) },
                singleLine = true,
                label = { EText(stringResource(R.string.field_spa_port)) },
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = spaTimeoutDraft,
                onValueChange = { spaTimeoutDraft = it.filter { c -> c.isDigit() }.take(3) },
                singleLine = true,
                label = { EText(stringResource(R.string.field_spa_timeout)) },
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedButton(
                onClick = {
                    scope.launch {
                        settings.setGatewayUrl(urlDraft.trim())
                        settings.setGatewayToken(tokenDraft.trim())
                        spaPortDraft.toIntOrNull()?.let { settings.setSpaDefaultPort(it) }
                        spaTimeoutDraft.toIntOrNull()?.let { settings.setSpaDefaultTimeout(it) }
                    }
                },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(Dimens.BtnPrimaryHeight),
                shape = RoundedCornerShape(Dimens.ButtonRadius),
            ) {
                EText(stringResource(R.string.common_save), maxLines = 1)
            }
        }
    }
}

// ————————————————— 同步子页 —————————————————

/** C-03：一条会话冲突（同一 host:port:user 两端都改过，且本地 mtime 更新） */
private data class SyncHostConflict(
    val key: String,
    val name: String,
    val localId: String,
    val localAt: Long,
    val remoteAt: Long,
    val remoteDevice: String,
    val remote: org.json.JSONObject,
)

/** C-03：payload 会话条目 → SshHost（敏感字段由本机保留，不从备份包恢复） */
private fun hostFromJson(o: org.json.JSONObject, id: String): cn.easyssh.app.ui.SshHost {
    val host = o.optString("host")
    return cn.easyssh.app.ui.SshHost(
        id = id,
        name = o.optString("name", host),
        host = host,
        port = o.optInt("port", 22),
        username = o.optString("username", "root"),
        groupName = o.optString("groupName"),
        encoding = o.optString("encoding", "UTF-8"),
        startupCommand = o.optString("startupCommand"),
        updatedAt = o.optLong("updatedAt", 0),
    )
}

/** C-03：mtime → 可读时间（冲突提示用） */
private fun fmtMtime(ms: Long): String {
    if (ms <= 0) return "—"
    return java.text.SimpleDateFormat("MM-dd HH:mm", java.util.Locale.getDefault()).format(java.util.Date(ms))
}
/**
 * WebDAV 备份同步（§7 E4：与 Windows 同一通道双向同步）。
 * 接线（ad-int）：SshBridge.webdavPush/webdavPull（.esshbak 信封与桌面版逐字节互通）；
 * payload 由本页组装（会话不含密码/网关 token——桌面 strip_gateway_secrets 同语义剥离），
 * 拉取按 mtime + 设备名合并（C-03：远端新覆盖、本地新登记冲突逐项裁决、相等跳过）。
 */
@Composable
fun SyncBackupScreen(onBack: () -> Unit) {
    val settings = LocalSettingsStore.current
    val hostStore = LocalHostStore.current
    val knownHosts = LocalKnownHostStore.current
    val quickCmds = LocalQuickCmdStore.current
    val macroStore = LocalMacroStore.current
    val vault = LocalSecretKeyVault.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()

    val webdavUrl by settings.webdavUrl.collectAsState()
    val webdavUser by settings.webdavUser.collectAsState()
    var urlDraft by rememberSaveable(webdavUrl) { mutableStateOf(webdavUrl) }
    var userDraft by rememberSaveable(webdavUser) { mutableStateOf(webdavUser) }
    var passDraft by rememberSaveable(vault?.webdavPass() ?: "") { mutableStateOf(vault?.webdavPass() ?: "") }
    var bakPass by rememberSaveable { mutableStateOf("") }
    var busy by rememberSaveable { mutableStateOf(false) }
    var resultMsg by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    var confirmPush by remember { mutableStateOf(false) }
    var confirmPull by remember { mutableStateOf(false) }
    // C-03：拉取合并产生的会话冲突（逐项裁决）
    var hostConflicts by remember { mutableStateOf<List<SyncHostConflict>>(emptyList()) }

    // —— 推送 payload 组装（会话剥离密码/网关 token；桌面同语义） ——
    // 注意：doPush/doPull 在 onClick 内执行（非组合上下文），提示文本用字面量而非 stringResource。
    suspend fun buildPayload(): String {
        val hosts = hostStore.hosts.value
        val sessions = org.json.JSONArray()
        for (h in hosts) {
            sessions.put(org.json.JSONObject().apply {
                put("name", h.name)
                put("host", h.host)
                put("port", h.port)
                put("username", h.username)
                put("groupName", h.groupName)
                put("encoding", h.encoding)
                put("startupCommand", h.startupCommand)
                put("updatedAt", h.updatedAt)  // C-03：跨端 mtime
                // secretRef/网关 token 有意不打包（迁移敏感面，桌面版同策略）
            })
        }
        val kh = org.json.JSONObject()
        for (e in knownHosts.entries.value) kh.put(e.host, e.fingerprintSha256)
        val qc = org.json.JSONArray()
        for (c in quickCmds.commands.value) {
            qc.put(org.json.JSONObject().apply {
                put("id", c.id); put("label", c.label); put("command", c.command); put("order", c.order)
            })
        }
        val macros = org.json.JSONArray()
        for (m in macroStore.macros.value) {
            val steps = org.json.JSONArray()
            for (s in m.steps) steps.put(org.json.JSONObject().apply {
                put("type", s.type.name); put("payload", s.payload); put("waitMs", s.waitMs)
            })
            macros.put(org.json.JSONObject().apply {
                put("id", m.id); put("name", m.name); put("steps", steps)
            })
        }
        return org.json.JSONObject().apply {
            put("version", 1)
            put("createdAt", System.currentTimeMillis() / 1000)
            put("app", "easyssh")
            put("device", "Android")  // C-03：冲突提示显示设备名
            put("data", org.json.JSONObject().apply {
                put("config", org.json.JSONObject().apply {
                    put("sessions", sessions)
                    put("quickCommands", qc)
                    put("macros", macros)
                })
                put("knownHosts", kh)
            })
        }.toString()
    }

    fun doPush() {
        if (busy) return
        busy = true
        scope.launch {
            try {
                settings.setWebdavUrl(urlDraft.trim())
                settings.setWebdavUser(userDraft.trim())
                vault?.setWebdavPass(passDraft)
                val cfg = org.json.JSONObject().apply {
                    put("url", urlDraft.trim())
                    put("username", userDraft.trim())
                    put("password", passDraft)
                    put("filename", "easyssh-backup.esshbak")
                    put("passphrase", bakPass)
                    put("data", buildPayload())
                }
                val out = SshBridge.webdavPush(cfg.toString())
                val j = org.json.JSONObject(out)
                resultMsg = true to "已推送 ${j.optLong("bytes")} 字节 → ${j.optString("filename")}"
            } catch (e: Exception) {
                resultMsg = false to ("失败：" + (e.message ?: e.toString()))
            }
            busy = false
        }
    }

    fun doPull() {
        if (busy) return
        busy = true
        scope.launch {
            try {
                settings.setWebdavUrl(urlDraft.trim())
                settings.setWebdavUser(userDraft.trim())
                vault?.setWebdavPass(passDraft)
                val cfg = org.json.JSONObject().apply {
                    put("url", urlDraft.trim())
                    put("username", userDraft.trim())
                    put("password", passDraft)
                    put("filename", "easyssh-backup.esshbak")
                    put("passphrase", bakPass)
                }
                val payload = SshBridge.webdavPull(cfg.toString())
                val root = org.json.JSONObject(payload)
                val data = root.optJSONObject("data")
                val config = data?.optJSONObject("config")
                // C-03：按 mtime + 设备名合并（方案 §7 E4）
                //   远端独有 → 新增；远端更新 → 覆盖可迁移字段；本地更新 → 登记冲突待裁决；相等 → 跳过
                val remoteDevice = root.optString("device").ifBlank { "—" }
                val existing = hostStore.hosts.value
                var addedHosts = 0
                var updatedHosts = 0
                var addedKh = 0
                var addedQc = 0
                var addedMacros = 0
                val conflicts = mutableListOf<SyncHostConflict>()
                config?.optJSONArray("sessions")?.let { arr ->
                    for (i in 0 until arr.length()) {
                        val o = arr.getJSONObject(i)
                        val host = o.optString("host")
                        if (host.isEmpty()) continue
                        val port = o.optInt("port", 22)
                        val user = o.optString("username", "root")
                        val rAt = o.optLong("updatedAt", 0)
                        val local = existing.firstOrNull {
                            it.host == host && it.port == port && it.username == user
                        }
                        if (local == null) {
                            hostStore.upsert(hostFromJson(o, java.util.UUID.randomUUID().toString()))
                            addedHosts += 1
                        } else if (rAt > local.updatedAt) {
                            // 远端更新：只覆盖可迁移字段，本机凭据/在线状态保留
                            hostStore.upsert(
                                hostFromJson(o, local.id).copy(
                                    authMode = local.authMode,
                                    secretRef = local.secretRef,
                                    latencyMs = local.latencyMs,
                                    status = local.status,
                                    updatedAt = rAt,
                                ),
                            )
                            updatedHosts += 1
                        } else if (rAt < local.updatedAt) {
                            conflicts += SyncHostConflict(
                                key = "$host:$port:$user",
                                name = local.name,
                                localId = local.id,
                                localAt = local.updatedAt,
                                remoteAt = rAt,
                                remoteDevice = remoteDevice,
                                remote = o,
                            )
                        }
                    }
                }
                hostConflicts = conflicts
                data?.optJSONObject("knownHosts")?.let { kh ->
                    val keys = kh.keys()
                    while (keys.hasNext()) {
                        val host = keys.next()
                        knownHosts.accept(host, kh.optString(host))
                        addedKh += 1
                    }
                }
                val qcIds = quickCmds.commands.value.map { it.id }.toSet()
                config?.optJSONArray("quickCommands")?.let { arr ->
                    for (i in 0 until arr.length()) {
                        val o = arr.getJSONObject(i)
                        val id = o.optString("id")
                        if (id.isNotEmpty() && id !in qcIds) {
                            quickCmds.upsert(
                                cn.easyssh.app.ui.QuickCommand(
                                    id = id, label = o.optString("label"),
                                    command = o.optString("command"), order = o.optInt("order"),
                                ),
                            )
                            addedQc += 1
                        }
                    }
                }
                val macroIds = macroStore.macros.value.map { it.id }.toSet()
                config?.optJSONArray("macros")?.let { arr ->
                    for (i in 0 until arr.length()) {
                        val o = arr.getJSONObject(i)
                        val id = o.optString("id")
                        if (id.isNotEmpty() && id !in macroIds) {
                            val steps = mutableListOf<cn.easyssh.app.ui.MacroStep>()
                            o.optJSONArray("steps")?.let { sa ->
                                for (j in 0 until sa.length()) {
                                    val so = sa.getJSONObject(j)
                                    steps.add(
                                        cn.easyssh.app.ui.MacroStep(
                                            type = cn.easyssh.app.ui.MacroStepType.entries
                                                .firstOrNull { it.name == so.optString("type") }
                                                ?: cn.easyssh.app.ui.MacroStepType.SEND,
                                            payload = so.optString("payload"),
                                            waitMs = so.optLong("waitMs"),
                                        ),
                                    )
                                }
                            }
                            macroStore.upsert(cn.easyssh.app.ui.MacroSequence(id, o.optString("name"), steps))
                            addedMacros += 1
                        }
                    }
                }
                resultMsg = true to "已合并：新增主机 $addedHosts · 更新 $updatedHosts · 冲突 ${conflicts.size} · known_hosts $addedKh · 快捷命令 $addedQc · 宏 $addedMacros"
            } catch (e: Exception) {
                resultMsg = false to ("失败：" + (e.message ?: e.toString()))
            }
            busy = false
        }
    }

        // C-03：冲突裁决弹层（逐项选「保留本机 / 用远端覆盖」）
    if (hostConflicts.isNotEmpty()) {
        AlertDialog(
            onDismissRequest = { hostConflicts = emptyList() },
            title = {
                EText(
                    stringResource(R.string.me_sync_conflict_title, hostConflicts.size),
                    maxLines = 2,
                    fontWeight = FontWeight.SemiBold,
                )
            },
            text = {
                Column(modifier = Modifier.verticalScroll(rememberScrollState())) {
                    EText(
                        stringResource(R.string.me_sync_conflict_sub),
                        maxLines = 3,
                        fontSize = 11.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.padding(bottom = Dimens.SpacingSm),
                    )
                    hostConflicts.forEach { c ->
                        Column(modifier = Modifier.padding(bottom = Dimens.SpacingMd)) {
                            EText(c.name, maxLines = 1, fontSize = 14.sp, fontWeight = FontWeight.SemiBold)
                            ETextMetric(
                                text = c.key,
                                maxLines = 1,
                                fontSize = 11.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            EText(
                                stringResource(R.string.me_sync_conflict_local, fmtMtime(c.localAt)),
                                maxLines = 1,
                                fontSize = 11.sp,
                                color = p.accent,
                            )
                            EText(
                                stringResource(R.string.me_sync_conflict_remote, c.remoteDevice, fmtMtime(c.remoteAt)),
                                maxLines = 1,
                                fontSize = 11.sp,
                                color = p.warning,
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.End,
                            ) {
                                TextButton(onClick = {
                                    // 保留本机：打新 mtime，避免下次拉取再次判为冲突
                                    scope.launch {
                                        hostStore.hosts.value.firstOrNull { it.id == c.localId }?.let {
                                            hostStore.upsert(it.copy(updatedAt = System.currentTimeMillis()))
                                        }
                                        hostConflicts = hostConflicts.filterNot { it.key == c.key }
                                    }
                                }) {
                                    EText(stringResource(R.string.me_sync_keep_local), maxLines = 1)
                                }
                                TextButton(onClick = {
                                    // 用远端覆盖：只替换可迁移字段，本机凭据/状态保留
                                    scope.launch {
                                        hostStore.hosts.value.firstOrNull { it.id == c.localId }?.let { cur ->
                                            hostStore.upsert(
                                                hostFromJson(c.remote, cur.id).copy(
                                                    authMode = cur.authMode,
                                                    secretRef = cur.secretRef,
                                                    latencyMs = cur.latencyMs,
                                                    status = cur.status,
                                                    updatedAt = if (c.remoteAt > 0) c.remoteAt else System.currentTimeMillis(),
                                                ),
                                            )
                                        }
                                        hostConflicts = hostConflicts.filterNot { it.key == c.key }
                                    }
                                }) {
                                    EText(stringResource(R.string.me_sync_use_remote), maxLines = 1, color = p.accent)
                                }
                            }
                        }
                        HorizontalDivider()
                    }
                }
            },
            confirmButton = {
                TextButton(onClick = { hostConflicts = emptyList() }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }
SubPageScaffold(title = stringResource(R.string.me_sync_page), onBack = onBack) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            EText(
                stringResource(R.string.me_sync_hint),
                maxLines = 4,
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            OutlinedTextField(
                value = urlDraft,
                onValueChange = { urlDraft = it },
                singleLine = true,
                label = { EText(stringResource(R.string.field_webdav_url)) },
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = userDraft,
                onValueChange = { userDraft = it },
                singleLine = true,
                label = { EText(stringResource(R.string.field_webdav_user)) },
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = passDraft,
                onValueChange = { passDraft = it },
                singleLine = true,
                label = { EText(stringResource(R.string.me_sync_pass)) },
                visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                modifier = Modifier.fillMaxWidth(),
            )
            OutlinedTextField(
                value = bakPass,
                onValueChange = { bakPass = it },
                singleLine = true,
                label = { EText(stringResource(R.string.me_sync_bak_pass)) },
                visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                modifier = Modifier.fillMaxWidth(),
            )
            Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingMd)) {
                OutlinedButton(
                    onClick = {
                        scope.launch {
                            settings.setWebdavUrl(urlDraft.trim())
                            settings.setWebdavUser(userDraft.trim())
                            vault?.setWebdavPass(passDraft)
                            resultMsg = true to "WebDAV 配置已保存"
                        }
                    },
                    modifier = Modifier
                        .weight(1f)
                        .height(Dimens.BtnPrimaryHeight),
                    enabled = !busy,
                ) {
                    EText(stringResource(R.string.common_save), maxLines = 1)
                }
                OutlinedButton(
                    onClick = { confirmPush = true },
                    modifier = Modifier
                        .weight(1f)
                        .height(Dimens.BtnPrimaryHeight),
                    enabled = !busy && urlDraft.isNotBlank() && bakPass.length >= 8,
                ) {
                    EText(stringResource(R.string.sync_push), maxLines = 1)
                }
                OutlinedButton(
                    onClick = { confirmPull = true },
                    modifier = Modifier
                        .weight(1f)
                        .height(Dimens.BtnPrimaryHeight),
                    enabled = !busy && urlDraft.isNotBlank() && bakPass.length >= 8,
                ) {
                    EText(stringResource(R.string.sync_pull), maxLines = 1)
                }
            }
            resultMsg?.let { (ok, msg) ->
                EText(
                    text = msg,
                    maxLines = 4,
                    fontSize = 12.sp,
                    color = if (ok) p.success else p.danger,
                )
            }
            EText(
                stringResource(R.string.me_sync_conflict_hint),
                maxLines = 3,
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }

    // —— 覆盖写确认（push）/合并确认（pull） ——
    if (confirmPush) {
        AlertDialog(
            onDismissRequest = { confirmPush = false },
            title = { EText(stringResource(R.string.sync_push), maxLines = 1) },
            text = { EText(stringResource(R.string.me_sync_push_confirm, "easyssh-backup.esshbak"), maxLines = 4, color = p.warning) },
            confirmButton = {
                TextButton(onClick = { confirmPush = false; doPush() }) {
                    EText(stringResource(R.string.common_confirm), maxLines = 1, color = p.accent)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmPush = false }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }
    if (confirmPull) {
        AlertDialog(
            onDismissRequest = { confirmPull = false },
            title = { EText(stringResource(R.string.sync_pull), maxLines = 1) },
            text = { EText(stringResource(R.string.me_sync_pull_confirm), maxLines = 4) },
            confirmButton = {
                TextButton(onClick = { confirmPull = false; doPull() }) {
                    EText(stringResource(R.string.common_confirm), maxLines = 1, color = p.accent)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmPull = false }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }
}

// ————————————————— 外观子页 —————————————————

/** 外观：界面主题（暗/浅/跟随系统）+ 终端皮肤五套 + 字号 */
@Composable
fun AppearanceScreen(onBack: () -> Unit) {
    val settings = LocalSettingsStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()

    val themeModeName by settings.themeMode.collectAsState()
    val terminalSkin by settings.terminalSkin.collectAsState()
    val fontSize by settings.terminalFontSize.collectAsState()

    SubPageScaffold(title = stringResource(R.string.me_appearance_page), onBack = onBack) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            EText(
                stringResource(R.string.me_theme_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            listOf(
                ThemeMode.DARK to R.string.theme_dark,
                ThemeMode.LIGHT to R.string.theme_light,
                ThemeMode.SYSTEM to R.string.theme_system,
            ).forEach { (mode, label) ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(Dimens.ButtonRadius))
                        .clickable { scope.launch { settings.setThemeMode(mode.toStorageName()) } }
                        .padding(vertical = Dimens.SpacingXs),
                ) {
                    RadioButton(
                        selected = themeModeFromName(themeModeName) == mode,
                        onClick = { scope.launch { settings.setThemeMode(mode.toStorageName()) } },
                    )
                    EText(stringResource(label), maxLines = 1, fontSize = 14.sp)
                }
            }

            EText(
                stringResource(R.string.me_skin_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            cn.easyssh.app.ui.TerminalSkin.values().forEach { skin ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(Dimens.ButtonRadius))
                        .clickable { scope.launch { settings.setTerminalSkin(skin.skinName) } }
                        .padding(vertical = Dimens.SpacingXs),
                ) {
                    RadioButton(
                        selected = terminalSkin == skin.skinName,
                        onClick = { scope.launch { settings.setTerminalSkin(skin.skinName) } },
                    )
                    EText(skin.skinName, maxLines = 1, fontSize = 14.sp)
                }
            }

            EText(
                stringResource(R.string.me_font_size_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                Slider(
                    value = fontSize,
                    onValueChange = { v ->
                        val clamped = v.coerceIn(8f, 32f)
                        scope.launch { settings.setTerminalFontSize(clamped) }
                    },
                    valueRange = 8f..32f,
                    steps = 23,
                    modifier = Modifier.weight(1f),
                )
                Spacer(Modifier.width(Dimens.SpacingMd))
                ETextMetric(
                    text = "${fontSize.toInt()}sp",
                    maxLines = 1,
                    fontSize = 13.sp,
                )
            }
        }
    }
}

// ————————————————— 语言子页 —————————————————

/** 语言四选：简体中文（默认）/ 繁體中文 / English / 한국어，切换即生效不重启（§5.4.2） */
@Composable
fun LanguageScreen(onBack: () -> Unit) {
    val settings = LocalSettingsStore.current
    val localeController = LocalLocaleController.current
    val scope = rememberCoroutineScope()
    val p = LocalEasySshPalette.current

    val language by settings.language.collectAsState()
    val options = listOf(
        "zh-CN" to "简体中文",
        "zh-TW" to "繁體中文",
        "en" to "English",
        "ko" to "한국어",
    )

    SubPageScaffold(title = stringResource(R.string.me_language_page), onBack = onBack) {
        Column(modifier = Modifier.fillMaxSize().padding(Dimens.SpacingLg)) {
            options.forEach { (tag, label) ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(Dimens.ButtonRadius))
                        .clickable {
                            scope.launch {
                                settings.setLanguage(tag)
                                localeController.setLocale(tag) // 立即生效（AppCompatDelegate 接线）
                            }
                        }
                        .padding(vertical = Dimens.SpacingXs),
                ) {
                    RadioButton(
                        selected = language == tag,
                        onClick = {
                            scope.launch {
                                settings.setLanguage(tag)
                                localeController.setLocale(tag)
                            }
                        },
                    )
                    EText(label, maxLines = 1, fontSize = 14.sp)
                }
            }
            Spacer(Modifier.height(Dimens.SpacingMd))
            EText(
                stringResource(R.string.me_language_hint),
                maxLines = 3,
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

// ————————————————— 关于子页 —————————————————

/**
 * OTA 统一 mobile 清单已验签内容（`SshBridge.otaCheckMobile` 回包 JSON 的 Kotlin 视图）。
 * 字段名与 `crates/easyssh-android/src/ota.rs::check_mobile` 的 JSON 对齐
 * （`url` / `size` / `publishedAt` 等；版本与灰度判定见 `updateAvailable` / `rolloutExcluded`）。
 */
private data class OtaInfo(
    val version: String,
    val versionCode: Long,
    val apkUrl: String,
    val sha256: String,
    val size: Long,
    val notes: String,
    val releaseDate: String,
    val signatureVerified: Boolean,
    val pubkeyFingerprint: String,
)

/**
 * 关于：版本 / OTA 更新通道 / 自动检查与 Beta 渠道 / 官网手动下载 / 反馈 / 开源许可。
 *
 * OTA 全链路（统一 mobile 清单，地址固定为 [OTA_MANIFEST_DEFAULT_URL]，不再允许用户编辑）：
 *   1) `SshBridge.otaCheckMobile(OTA_MANIFEST_DEFAULT_URL, VERSION_NAME, VERSION_CODE,
 *      otaInstallId, otaChannel, SUPPORTED_ABIS, SDK_INT)` → 拉清单 + 验签 + 渠道/ABI/minSdk 选择 +
 *      **版本与灰度判定**：同版/旧版或灰度未命中均成功返回 `updateAvailable:false`
 *      （灰度未命中另带 `rolloutExcluded:true`），不再走异常；
 *   2) `updateAvailable:true` 时用清单 `url`/`sha256`/`size`/`notes`/`publishedAt` 构造 [OtaInfo]
 *      → 新版本对话框（大小直接取清单 `size`，不再 HEAD 探测）；
 *   3) `SshBridge.otaDownloadMobile(apkUrl, sha256, size, filesDir/ota, onProgress)`
 *      → 流式下载 + SHA-256/长度校验；失败保留弹窗并内联展示错误，可「重试」；
 *   4) `OtaInstaller.install` → FileProvider → 系统安装器（未授予「安装未知应用」则先引导授权）。
 *
 * 错误统一按 Rust 的 `OTA_*` 前缀分类提示（[OtaError]）；验签/摘要失败绝不回落放行。
 */
@Composable
fun AboutScreen(onBack: () -> Unit) {
    val p = LocalEasySshPalette.current
    val ctx = LocalContext.current
    val settings = LocalSettingsStore.current
    val scope = rememberCoroutineScope()

    val autoCheckPolicy by settings.otaAutoCheckPolicy.collectAsState()
    val otaChannel by settings.otaChannel.collectAsState()

    var checking by remember { mutableStateOf(false) }
    var downloading by remember { mutableStateOf(false) }
    var updateInfo by remember { mutableStateOf<OtaInfo?>(null) }
    /** 下载失败原因：保留新版本弹窗并内联展示，确认按钮转为「重试」 */
    var downloadError by remember { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    var downloadedPath by remember { mutableStateOf<String?>(null) }
    var downloadedVersionCode by remember { mutableStateOf(0L) }
    var permissionPrompt by remember { mutableStateOf(false) }
    // 进度从 Rust spawn_blocking 线程回调：只写 StateFlow（线程安全），UI 侧 collectAsState
    val progressFlow = remember { MutableStateFlow<Float?>(null) }
    val progress by progressFlow.collectAsState()

    /** 错误分类 → 本地化标题 + Rust 原始说明（去掉 uniffi/OTA_* 包装） */
    fun classify(raw: String?): String {
        val head = when (OtaError.code(raw)) {
            OtaError.ARG -> ctx.getString(R.string.ota_err_arg)
            OtaError.PUBKEY -> ctx.getString(R.string.ota_err_pubkey)
            OtaError.NET -> ctx.getString(R.string.ota_err_net)
            OtaError.FORMAT -> ctx.getString(R.string.ota_err_format)
            OtaError.SIG -> ctx.getString(R.string.ota_err_sig)
            OtaError.VERSION -> ctx.getString(R.string.ota_err_version)
            OtaError.HASH -> ctx.getString(R.string.ota_err_hash)
            OtaError.IO -> ctx.getString(R.string.ota_err_io)
            else -> ctx.getString(R.string.ota_err_unknown)
        }
        val detail = OtaError.detail(raw)
        return if (detail.isBlank()) head else "$head · $detail"
    }

    /** 拉起系统安装器；统一处理「需要授权未知来源」分支 */
    fun installApk(path: String, expectedVersionCode: Long) {
        when (val err = OtaInstaller.install(ctx, path, expectedVersionCode)) {
            null -> notice = true to ctx.getString(R.string.me_ota_dl_done)
            OtaInstaller.ERR_PERMISSION -> permissionPrompt = true
            else -> notice = false to ctx.getString(R.string.me_ota_install_fail, err)
        }
    }

    fun checkUpdate() {
        if (checking || downloading) return
        checking = true
        notice = null
        updateInfo = null
        downloadError = null
        progressFlow.value = null
        scope.launch {
            try {
                // 统一 mobile 清单：地址固定官方源；当前版本/安装 ID/渠道/ABI/minSdk 均由 Kotlin 传入
                val o = org.json.JSONObject(
                    SshBridge.otaCheckMobile(
                        OTA_MANIFEST_DEFAULT_URL,
                        BuildConfig.VERSION_NAME,
                        BuildConfig.VERSION_CODE.toLong(),
                        settings.otaInstallId(),
                        settings.otaChannel.value,
                        Build.SUPPORTED_ABIS.joinToString(","),
                        Build.VERSION.SDK_INT,
                    ),
                )
                if (!o.optBoolean("signatureVerified", false)) {
                    // fail closed：Rust 只在验签通过后回包；这里再兜一层，异常清单绝不进安装链路
                    notice = false to ctx.getString(R.string.ota_err_sig)
                } else if (!o.optBoolean("updateAvailable", false)) {
                    // 同版/旧版或灰度未命中均为成功结果（不再作为异常处理）
                    notice = if (o.optBoolean("rolloutExcluded", false)) {
                        true to ctx.getString(R.string.me_ota_rollout_excluded)
                    } else {
                        true to ctx.getString(R.string.me_ota_latest, BuildConfig.VERSION_NAME)
                    }
                } else {
                    val info = OtaInfo(
                        version = o.optString("version"),
                        versionCode = o.optLong("versionCode", 0L),
                        apkUrl = o.optString("url"),
                        sha256 = o.optString("sha256"),
                        size = o.optLong("size", 0L),
                        notes = o.optString("notes"),
                        releaseDate = o.optString("publishedAt"),
                        signatureVerified = true,
                        pubkeyFingerprint = o.optString("pubkeyFingerprint"),
                    )
                    if (info.versionCode <= BuildConfig.VERSION_CODE.toLong()) {
                        // 兜底：Rust 已按 updateAvailable 判定；保留一层纯 Kotlin 复核，防调用链被改动后静默放行。
                        notice = true to ctx.getString(R.string.me_ota_latest, BuildConfig.VERSION_NAME)
                    } else {
                        // 安装包大小直接取已验签清单的 size（不再 HEAD 探测，不参与完整性判断）
                        updateInfo = info
                    }
                }
            } catch (e: Exception) {
                notice = false to classify(e.message)
            }
            checking = false
        }
    }

    fun startDownload() {
        val info = updateInfo ?: return
        if (downloading) return
        downloading = true
        downloadError = null
        progressFlow.value = 0f
        scope.launch {
            try {
                val dir = OtaInstaller.destDir(ctx) // filesDir/ota，与 file_paths.xml 一致
                val path = SshBridge.otaDownloadMobile(
                    info.apkUrl,
                    info.sha256,
                    info.size,
                    dir,
                ) { got, total ->
                    progressFlow.value =
                        if (total > 0L) (got.toDouble() / total.toDouble()).toFloat() else null
                }
                downloadedVersionCode = info.versionCode
                downloadedPath = path
                progressFlow.value = 1f
                downloadError = null
                updateInfo = null
                installApk(path, info.versionCode) // 摘要/长度校验已过 → 预检后拉起安装器
            } catch (e: Exception) {
                // 失败不关闭弹窗：错误内联展示，确认按钮变为「重试」
                progressFlow.value = null
                downloadError = classify(e.message)
            }
            downloading = false
        }
    }

    SubPageScaffold(title = stringResource(R.string.me_about_page), onBack = onBack) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            SettingRow(
                title = stringResource(R.string.me_version),
                valueText = "v${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})",
            )
            HorizontalDivider()

            // —— OTA 更新通道（统一 mobile 清单，地址固定官方源，不再提供用户可编辑的地址框） ——
            EText(
                stringResource(R.string.me_ota_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            EText(
                stringResource(R.string.me_ota_official_source, OTA_MANIFEST_DEFAULT_URL),
                maxLines = 2,
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Button(
                onClick = { checkUpdate() },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(Dimens.BtnPrimaryHeight),
                shape = RoundedCornerShape(Dimens.ButtonRadius),
                enabled = !checking && !downloading,
            ) {
                EText(
                    if (checking) stringResource(R.string.me_checking)
                    else stringResource(R.string.me_check_update),
                    maxLines = 1,
                )
            }
            notice?.let { (ok, msg) ->
                EText(
                    text = msg,
                    maxLines = 6,
                    fontSize = 12.sp,
                    color = if (ok) p.success else p.danger,
                )
            }
            downloadedPath?.let { path ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    EText(
                        text = stringResource(R.string.me_ota_downloaded),
                        maxLines = 1,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = { installApk(path, downloadedVersionCode) }) {
                        EText(stringResource(R.string.me_ota_install), maxLines = 1, color = p.accent)
                    }
                }
            }

            // —— 自动检查频率（启动 / 每天 / 每周 / 关闭） ——
            EText(
                stringResource(R.string.me_ota_auto_check_title),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            EText(
                stringResource(R.string.me_ota_auto_check_desc),
                maxLines = 3,
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Row(
                modifier = Modifier.horizontalScroll(rememberScrollState()),
                horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm),
            ) {
                OtaAutoCheckPolicy.values().forEach { policy ->
                    val label = when (policy) {
                        OtaAutoCheckPolicy.Startup -> stringResource(R.string.me_ota_auto_startup)
                        OtaAutoCheckPolicy.Daily -> stringResource(R.string.me_ota_auto_daily)
                        OtaAutoCheckPolicy.Weekly -> stringResource(R.string.me_ota_auto_weekly)
                        OtaAutoCheckPolicy.Off -> stringResource(R.string.me_ota_auto_off)
                    }
                    FilterChip(
                        selected = autoCheckPolicy == policy.key,
                        onClick = { scope.launch { settings.setOtaAutoCheckPolicy(policy.key) } },
                        label = { EText(label, maxLines = 1) },
                    )
                }
            }
            // —— beta 发布渠道 ——
            SettingRow(
                title = stringResource(R.string.me_ota_beta_channel),
                subtitle = stringResource(R.string.me_ota_beta_channel_desc),
                checked = otaChannel == "beta",
                onCheckedChange = { on ->
                    scope.launch { settings.setOtaChannel(if (on) "beta" else "stable") }
                },
            )
            // —— 官网手动下载 ——
            OutlinedButton(
                onClick = {
                    try {
                        ctx.startActivity(
                            Intent(Intent.ACTION_VIEW, Uri.parse("https://easyssh.cn/download.html"))
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        )
                    } catch (t: Throwable) {
                        notice = false to ctx.getString(
                            R.string.me_ota_manual_download_fail,
                            "https://easyssh.cn/download.html",
                        )
                    }
                },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(Dimens.BtnPrimaryHeight),
            ) {
                EText(stringResource(R.string.me_ota_manual_download), maxLines = 1)
            }
            HorizontalDivider()

            SettingRow(
                title = stringResource(R.string.me_feedback),
                subtitle = stringResource(R.string.me_feedback_sub),
                onClick = { /* 系统相册选图反馈：core 接线 */ },
            )
            HorizontalDivider()
            EText(
                stringResource(R.string.me_license_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            EText(
                stringResource(R.string.me_license_text),
                maxLines = 6,
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }

    // —— 新版本对话框：版本 / 说明 / 大小 / 公钥指纹 + 下载进度 ——
    updateInfo?.let { info ->
        AlertDialog(
            onDismissRequest = { if (!downloading) updateInfo = null },
            title = { EText(stringResource(R.string.me_ota_new_version, info.version), maxLines = 2) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                    EText(
                        text = stringResource(
                            R.string.me_ota_meta,
                            info.versionCode,
                            info.releaseDate.ifBlank { "-" },
                            OtaInstaller.formatSize(info.size)
                                ?: stringResource(R.string.me_ota_size_unknown),
                        ),
                        maxLines = 3,
                        fontSize = 12.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (info.notes.isNotBlank()) {
                        EText(text = info.notes, maxLines = 8, fontSize = 13.sp)
                    }
                    if (info.pubkeyFingerprint.isNotBlank()) {
                        EText(
                            text = stringResource(R.string.me_ota_fingerprint, info.pubkeyFingerprint),
                            maxLines = 2,
                            fontSize = 11.sp,
                            tabular = true,
                            color = p.success,
                        )
                    }
                    downloadError?.let { err ->
                        EText(
                            text = err,
                            maxLines = 4,
                            fontSize = 12.sp,
                            color = p.danger,
                        )
                    }
                    if (downloading) {
                        val pr = progress
                        if (pr == null) {
                            LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                        } else {
                            LinearProgressIndicator(
                                progress = { pr.coerceIn(0f, 1f) },
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                        EText(
                            text = stringResource(R.string.me_ota_downloading, ((pr ?: 0f) * 100).toInt()),
                            maxLines = 1,
                            fontSize = 12.sp,
                        )
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        downloadError = null
                        startDownload()
                    },
                    enabled = !downloading,
                ) {
                    EText(
                        when {
                            downloading -> stringResource(R.string.me_ota_downloading_btn)
                            downloadError != null -> stringResource(R.string.me_ota_retry)
                            else -> stringResource(R.string.me_ota_download)
                        },
                        maxLines = 1,
                        color = p.accent,
                    )
                }
            },
            dismissButton = {
                TextButton(onClick = { if (!downloading) updateInfo = null }, enabled = !downloading) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }

    // —— 「安装未知应用」授权引导（Android 8.0+ 应用级开关） ——
    if (permissionPrompt) {
        AlertDialog(
            onDismissRequest = { permissionPrompt = false },
            title = { EText(stringResource(R.string.me_ota_perm_title), maxLines = 2) },
            text = { EText(stringResource(R.string.me_ota_perm_text), maxLines = 5) },
            confirmButton = {
                TextButton(onClick = {
                    permissionPrompt = false
                    if (!OtaInstaller.openInstallPermissionSettings(ctx)) {
                        notice = false to ctx.getString(R.string.me_ota_perm_open_fail)
                    }
                }) {
                    EText(stringResource(R.string.me_ota_perm_action), maxLines = 1, color = p.accent)
                }
            },
            dismissButton = {
                TextButton(onClick = { permissionPrompt = false }) {
                    EText(stringResource(R.string.common_cancel), maxLines = 1)
                }
            },
        )
    }
}

// ————————————————— 启动锁 PIN 通道（rev-review B2） —————————————————

/**
 * 启动锁开关行（E3 fail-closed 修复）：开启时若无 PIN 先弹设置对话框，
 * 避免「锁已启用但校验恒败」导致应用永久锁死（StubPinVerifier 时代的缺陷）。
 */
/**
 * 启动锁开关行（E3 fail-closed 修复）：开启时若无 PIN 先弹设置对话框，
 * 避免「锁已启用但校验恒败」导致应用永久锁死（StubPinVerifier 时代的缺陷）。
 *
 * C-02：PIN 由主密码派生（同一 DEK 再包一层），因此无主密码时拒绝设置 PIN，
 * 先引导用户建立主密码（文案 me_masterpw_required）。
 */
@Composable
private fun AppLockRow(lockEnabled: Boolean, onToggle: (Boolean) -> Unit) {
    val pinManager = LocalPinManager.current
    var pinDialog by remember { mutableStateOf(false) }
    var needMasterpw by remember { mutableStateOf(false) }
    SettingRow(
        title = stringResource(R.string.me_app_lock),
        subtitle = stringResource(R.string.me_app_lock_sub),
        checked = lockEnabled,
        onCheckedChange = { on ->
            if (!on) {
                onToggle(false)
            } else if (pinManager?.hasPin() == true) {
                onToggle(true)
            } else if (pinManager?.hasMasterpw() != true) {
                needMasterpw = true
            } else {
                pinDialog = true
            }
        },
    )
    if (needMasterpw) {
        AlertDialog(
            onDismissRequest = { needMasterpw = false },
            title = { EText(stringResource(R.string.me_app_lock), maxLines = 1) },
            text = {
                EText(
                    text = stringResource(R.string.me_masterpw_required),
                    maxLines = 4,
                    fontSize = 13.sp,
                )
            },
            confirmButton = {
                TextButton(onClick = { needMasterpw = false }) {
                    EText(stringResource(R.string.common_ok), maxLines = 1)
                }
            },
        )
    }
    if (pinDialog) {
        PinSetupDialog(
            onDismiss = { pinDialog = false },
            onSaved = {
                pinDialog = false
                onToggle(true)
            },
        )
    }
}

/** PIN 设置对话框：6 位数字两遍确认 → SecurePinVerifier.setPin（有主密码时落 lock.pin.wrap） */
@Composable
private fun PinSetupDialog(onDismiss: () -> Unit, onSaved: () -> Unit) {
    val pinManager = LocalPinManager.current
    val p = LocalEasySshPalette.current
    var pin1 by rememberSaveable { mutableStateOf("") }
    var pin2 by rememberSaveable { mutableStateOf("") }
    var err by rememberSaveable { mutableStateOf("") }
    val errInvalid = stringResource(R.string.me_lock_pin_invalid)
    val errMismatch = stringResource(R.string.me_lock_pin_mismatch)
    val errNoMasterpw = stringResource(R.string.me_masterpw_required)

    fun confirm() {
        // C-02 前置校验：PIN 由主密码派生，无主密码不得设置
        if (pinManager?.hasMasterpw() != true) {
            err = errNoMasterpw
            return
        }
        if (!pin1.matches(Regex("\\d{6}"))) {
            err = errInvalid
            return
        }
        if (pin1 != pin2) {
            err = errMismatch
            return
        }
        pinManager?.setPin(pin1)
        onSaved()
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { EText(stringResource(R.string.me_lock_pin_dialog_title), maxLines = 1) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                OutlinedTextField(
                    value = pin1,
                    onValueChange = { pin1 = it.filter { c -> c.isDigit() }.take(6) },
                    singleLine = true,
                    label = { EText(stringResource(R.string.me_lock_pin_new), maxLines = 1) },
                    visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                )
                OutlinedTextField(
                    value = pin2,
                    onValueChange = { pin2 = it.filter { c -> c.isDigit() }.take(6) },
                    singleLine = true,
                    label = { EText(stringResource(R.string.me_lock_pin_confirm), maxLines = 1) },
                    visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                )
                if (err.isNotEmpty()) {
                    EText(text = err, maxLines = 2, fontSize = 12.sp, color = p.danger)
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { confirm() }) {
                EText(stringResource(R.string.common_confirm), maxLines = 1)
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                EText(stringResource(R.string.common_cancel), maxLines = 1)
            }
        },
    )
}
