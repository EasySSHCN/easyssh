package cn.easyssh.app.ui.pages

import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.fragment.app.FragmentActivity
import cn.easyssh.app.R
import cn.easyssh.app.ui.Dimens
import cn.easyssh.app.ui.EText
import cn.easyssh.app.ui.ETextMetric
import cn.easyssh.app.ui.LocalEasySshPalette
import cn.easyssh.app.ui.LocalPinManager
import cn.easyssh.app.ui.LocalPinVerifier
import cn.easyssh.app.ui.LocalSettingsStore
import kotlinx.coroutines.delay

/** PIN 连续失败上限（3 次进入冷却） */
private const val PIN_FAIL_LIMIT = 3
private const val COOLDOWN_SECONDS = 30
private const val PIN_MAX_LEN = 6

/**
 * §6.7 / §7 E3 启动锁：生物识别优先（指纹/面容），失败转 PIN 后备；
 * PIN 连续失败 3 次 → 30s 冷却。底层 = Windows 主密码体系（同一口令派生）。
 *
 * 签名固定（ad-found 接线）：
 *   LockScreen(onUnlocked = { navigate("main") { popUpTo("lock") { inclusive = true } } })
 */
@Composable
fun LockScreen(onUnlocked: () -> Unit) {
    val context = LocalContext.current
    val pinVerifier = LocalPinVerifier.current
    val pinManager = LocalPinManager.current
    val settings = LocalSettingsStore.current
    val p = LocalEasySshPalette.current

    // C-02：解锁成功统一出口——先把设备密钥库保护的 DEK 注回进程缓存
    // （masterpwImport），使后续 PIN 由主密码派生（lock.pin.wrap）与 .esshbak 备份可用。
    fun unlockAndGo() {
        try {
            pinManager?.importDekFromVault()
        } catch (t: Throwable) {
            // 首装/无 DEK 副本（旧版仅 SHA-256 PIN）时静默跳过，不影响解锁
            android.util.Log.w("EasySSHPin", "unlock: importDekFromVault skipped: ${t.message}")
        }
        onUnlocked()
    }

    var pinInput by remember { mutableStateOf("") }
    var failCount by remember { mutableIntStateOf(0) }
    var cooldownSec by remember { mutableIntStateOf(0) }
    var biometricAutoTried by remember { mutableStateOf(false) }
    var biometricAvailable by remember { mutableStateOf(false) }

    val lockEnabled by settings.lockEnabled.collectAsState()

    // 锁未启用：直接放行（Nav 起始路由恒为 lock，是否真正上锁由设置决定）
    LaunchedEffect(lockEnabled) {
        if (!lockEnabled) onUnlocked()
    }

    // 冷却倒计时；冷却结束清零失败计数
    LaunchedEffect(cooldownSec) {
        if (cooldownSec > 0) {
            delay(1000)
            cooldownSec -= 1
            if (cooldownSec == 0) failCount = 0
        }
    }

    // 生物识别可用性检测 + 冷启动自动唤起一次
    LaunchedEffect(lockEnabled) {
        if (!lockEnabled || biometricAutoTried) return@LaunchedEffect
        val activity = context as? FragmentActivity
        val canAuth = activity != null && BiometricManager.from(context)
            .canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_WEAK) ==
            BiometricManager.BIOMETRIC_SUCCESS
        biometricAvailable = canAuth
        if (canAuth) {
            biometricAutoTried = true
            // 多尾随 lambda 在 K2 下解析不稳，改括号实参（ad-found 修编译）
            launchBiometric(
                activity!!,
                onSuccess = { unlockAndGo() },
                onFailed = { },
            )
        }
    }

    // verify 须先于 appendDigit 声明：Kotlin 本地函数不支持前向引用（ad-found 修编译）
    fun verify() {
        if (cooldownSec > 0) return
        if (pinVerifier.verifyPin(pinInput)) {
            unlockAndGo()
        } else {
            pinInput = ""
            failCount += 1
            if (failCount >= PIN_FAIL_LIMIT) cooldownSec = COOLDOWN_SECONDS
        }
    }

    fun appendDigit(d: String) {
        if (cooldownSec > 0) return
        if (pinInput.length >= PIN_MAX_LEN) return
        pinInput += d
        if (pinInput.length >= PIN_MAX_LEN) verify()
    }

    fun backspace() {
        if (pinInput.isNotEmpty()) pinInput = pinInput.dropLast(1)
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(p.bgPrimary)
            .padding(Dimens.SpacingXl),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        Icon(
            Icons.Filled.Lock,
            contentDescription = null,
            tint = p.accent,
            modifier = Modifier.size(48.dp),
        )
        Spacer(Modifier.height(Dimens.SpacingLg))
        EText(text = "EasySSH", fontSize = 24.sp, fontWeight = FontWeight.Bold)
        Spacer(Modifier.height(Dimens.SpacingXs))
        EText(
            text = stringResource(R.string.lock_subtitle),
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(Dimens.SpacingXl))

        // PIN 掩码点（6 位）
        Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
            repeat(PIN_MAX_LEN) { idx ->
                Box(
                    modifier = Modifier
                        .size(12.dp)
                        .clip(RoundedCornerShape(50))
                        .background(
                            if (idx < pinInput.length) p.accent
                            else MaterialTheme.colorScheme.surfaceVariant
                        ),
                )
            }
        }
        Spacer(Modifier.height(Dimens.SpacingSm))
        ETextMetric(
            text = when {
                cooldownSec > 0 ->
                    stringResource(R.string.lock_cooldown) + " (${cooldownSec}s)"
                failCount > 0 ->
                    stringResource(R.string.lock_pin_failed, failCount)
                else -> ""
            },
            color = if (cooldownSec > 0) p.warning else p.danger,
            fontSize = 13.sp,
        )

        Spacer(Modifier.height(Dimens.SpacingLg))
        PinKeypad(
            enabled = cooldownSec == 0,
            onDigit = ::appendDigit,
            onBackspace = ::backspace,
            onConfirm = ::verify,
        )

        Spacer(Modifier.height(Dimens.SpacingLg))
        if (biometricAvailable) {
            OutlinedButton(
                onClick = {
                    val activity = context as? FragmentActivity
                    if (activity != null) {
                        launchBiometric(activity, onSuccess = { unlockAndGo() }, onFailed = { })
                    }
                },
                enabled = cooldownSec == 0,
                modifier = Modifier.height(Dimens.BtnPrimaryHeight),
            ) {
                EText(
                    text = stringResource(R.string.lock_use_biometric),
                    maxLines = 1,
                )
            }
        }
    }
}

/** PIN 数字键盘 4×3，键位 ≥64dp（> §5.3 44dp 触控下限） */
@Composable
private fun PinKeypad(
    enabled: Boolean,
    onDigit: (String) -> Unit,
    onBackspace: () -> Unit,
    onConfirm: () -> Unit,
) {
    val p = LocalEasySshPalette.current
    val keyShape = RoundedCornerShape(Dimens.CardRadius)

    @Composable
    fun key(label: String, onClick: () -> Unit, accent: Boolean = false) {
        Surface(
            shape = keyShape,
            color = if (accent) p.accent.copy(alpha = 0.15f) else MaterialTheme.colorScheme.surfaceVariant,
            modifier = Modifier
                .size(64.dp)
                .clip(keyShape)
                .clickable(enabled = enabled, onClick = onClick),
        ) {
            Box(contentAlignment = Alignment.Center) {
                EText(
                    text = label,
                    fontSize = 22.sp,
                    fontWeight = FontWeight.Medium,
                    color = if (accent) p.accent else MaterialTheme.colorScheme.onSurface,
                )
            }
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd)) {
        Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingMd)) {
            key("1", { onDigit("1") })
            key("2", { onDigit("2") })
            key("3", { onDigit("3") })
        }
        Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingMd)) {
            key("4", { onDigit("4") })
            key("5", { onDigit("5") })
            key("6", { onDigit("6") })
        }
        Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingMd)) {
            key("7", { onDigit("7") })
            key("8", { onDigit("8") })
            key("9", { onDigit("9") })
        }
        Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingMd)) {
            key("⌫", onBackspace)
            key("0", { onDigit("0") })
            key("✓", onConfirm, accent = true)
        }
    }
}

private fun launchBiometric(
    activity: FragmentActivity,
    onSuccess: () -> Unit,
    onFailed: () -> Unit,
) {
    val executor = androidx.core.content.ContextCompat.getMainExecutor(activity)
    val prompt = BiometricPrompt(
        activity,
        executor,
        object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) {
                onSuccess()
            }

            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) {
                // 用户主动取消不算失败；真失败由调用方计数转 PIN
                if (errorCode != BiometricPrompt.ERROR_USER_CANCELED &&
                    errorCode != BiometricPrompt.ERROR_NEGATIVE_BUTTON
                ) {
                    onFailed()
                }
            }
        },
    )
    val info = BiometricPrompt.PromptInfo.Builder()
        .setTitle("EasySSH")
        .setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_WEAK)
        .build()
    prompt.authenticate(info)
}
