package cn.easyssh.app.ui

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp

/**
 * EasySSH 移动端设计 tokens（docs/mobile-ui-design.md §5.2/§5.3）
 * 事实来源：ui/design-tokens.css —— 禁止在此手抄改动色值（双端同源，构建期校验）。
 */

/** §5.2 双主题分档主色与语义色（暗色默认） */
object EasySSHColors {
    // —— 暗色主题（默认档）——
    val DarkAccent = Color(0xFF10B981)          // brand-500
    val DarkAccentStrong = Color(0xFF059669)    // brand-600
    val DarkAccentText = Color(0xFF34D399)      // brand-400
    val DarkFocusRing = Color(0x8C34D399)       // rgba(52,211,153,.55)
    val DarkSuccess = Color(0xFF34D399)
    val DarkWarning = Color(0xFFFBBF24)
    val DarkDanger = Color(0xFFF87171)
    val DarkInfo = Color(0xFF60A5FA)
    val DarkBgPrimary = Color(0xFF0B1120)
    val DarkBgSecondary = Color(0xFF0F172A)
    val DarkBgElevated = Color(0xFF1E293B)
    val DarkTextPrimary = Color(0xFFE2E8F0)
    val DarkTextSecondary = Color(0xFF94A3B8)
    val DarkTextMuted = Color(0xFF64748B)
    val DarkTerminalBg = Color(0xFF0B1120)      // 终端恒深底

    // —— 浅色主题（深档）——
    val LightAccent = Color(0xFF059669)         // brand-600
    val LightAccentStrong = Color(0xFF059669)
    val LightAccentText = Color(0xFF047857)     // brand-700
    val LightFocusRing = Color(0x73059669)      // rgba(5,150,105,.45)
    val LightSuccess = Color(0xFF059669)
    val LightWarning = Color(0xFFB45309)
    val LightDanger = Color(0xFFDC2626)
    val LightInfo = Color(0xFF2563EB)
    val LightBgPrimary = Color(0xFFF8FAFC)
    val LightBgSecondary = Color(0xFFF1F5F9)
    val LightBgElevated = Color(0xFFFFFFFF)
    val LightTextPrimary = Color(0xFF0F172A)
    val LightTextSecondary = Color(0xFF475569)
    val LightTextMuted = Color(0xFF94A3B8)
    val LightTerminalBg = Color(0xFF0F172A)     // 终端恒深底（浅色主题下取 #0F172A）

    // Windows 六色标签盘（§5.3 列表卡片颜色条）
    val LabelBlue = Color(0xFF89B4FA)
    val LabelGreen = Color(0xFFA6E3A1)
    val LabelYellow = Color(0xFFF9E2AF)
    val LabelRed = Color(0xFFF38BA8)
    val LabelPurple = Color(0xFFCBA6F7)
    val LabelCyan = Color(0xFF94E2D5)
}

/** 六色标签盘：蓝/绿/黄/红/紫/青 */
object LabelPalette {
    val colors: List<Color> = listOf(
        EasySSHColors.LabelBlue,
        EasySSHColors.LabelGreen,
        EasySSHColors.LabelYellow,
        EasySSHColors.LabelRed,
        EasySSHColors.LabelPurple,
        EasySSHColors.LabelCyan,
    )
    const val COUNT = 6
    fun colorAt(index: Int): Color? = if (index in colors.indices) colors[index] else null
}

/** 主题分档聚合（页面直接读取的语义 token） */
@Immutable
data class EasySshPalette(
    val accent: Color,
    val accentStrong: Color,
    val accentText: Color,
    val focusRing: Color,
    val success: Color,
    val warning: Color,
    val danger: Color,
    val info: Color,
    val bgPrimary: Color,
    val bgSecondary: Color,
    val bgElevated: Color,
    val textPrimary: Color,
    val textSecondary: Color,
    val textMuted: Color,
    val terminalBg: Color,
    val isDark: Boolean,
)

val DarkPalette = EasySshPalette(
    accent = EasySSHColors.DarkAccent,
    accentStrong = EasySSHColors.DarkAccentStrong,
    accentText = EasySSHColors.DarkAccentText,
    focusRing = EasySSHColors.DarkFocusRing,
    success = EasySSHColors.DarkSuccess,
    warning = EasySSHColors.DarkWarning,
    danger = EasySSHColors.DarkDanger,
    info = EasySSHColors.DarkInfo,
    bgPrimary = EasySSHColors.DarkBgPrimary,
    bgSecondary = EasySSHColors.DarkBgSecondary,
    bgElevated = EasySSHColors.DarkBgElevated,
    textPrimary = EasySSHColors.DarkTextPrimary,
    textSecondary = EasySSHColors.DarkTextSecondary,
    textMuted = EasySSHColors.DarkTextMuted,
    terminalBg = EasySSHColors.DarkTerminalBg,
    isDark = true,
)

val LightPalette = EasySshPalette(
    accent = EasySSHColors.LightAccent,
    accentStrong = EasySSHColors.LightAccentStrong,
    accentText = EasySSHColors.LightAccentText,
    focusRing = EasySSHColors.LightFocusRing,
    success = EasySSHColors.LightSuccess,
    warning = EasySSHColors.LightWarning,
    danger = EasySSHColors.LightDanger,
    info = EasySSHColors.LightInfo,
    bgPrimary = EasySSHColors.LightBgPrimary,
    bgSecondary = EasySSHColors.LightBgSecondary,
    bgElevated = EasySSHColors.LightBgElevated,
    textPrimary = EasySSHColors.LightTextPrimary,
    textSecondary = EasySSHColors.LightTextSecondary,
    textMuted = EasySSHColors.LightTextMuted,
    terminalBg = EasySSHColors.LightTerminalBg,
    isDark = false,
)

/** §5.3 移动端尺寸规格（vp/dp） */
object Dimens {
    val TouchTargetMin: Dp = 44.dp       // target-min 44vp
    val BtnPrimaryHeight: Dp = 48.dp     // 主操作按钮 48vp
    val BottomTabHeight: Dp = 56.dp      // 底部 Tab 56vp + 安全区
    val CardRadius: Dp = 12.dp           // 卡片圆角（Windows radius-lg 移动放大档）
    val ButtonRadius: Dp = 10.dp         // 按钮圆角
    val PillRadius: Dp = 999.dp          // 胶囊
    val ListCardMinHeight: Dp = 64.dp    // 列表卡片最小高
    val ColorBarWidth: Dp = 3.dp         // 卡片左侧颜色标签条
    val LatencyBadgeWidth: Dp = 72.dp    // 延迟/状态徽章固定宽（不与文本抢位）
    val ActionIconColumn: Dp = 24.dp     // 动作面板图标列固定宽
    val ActionItemHeight: Dp = 48.dp     // 长按动作面板条目 ≥48vp
    val StatusDotSize: Dp = 8.dp
    val SpacingXs: Dp = 4.dp
    val SpacingSm: Dp = 8.dp
    val SpacingMd: Dp = 12.dp
    val SpacingLg: Dp = 16.dp
    val SpacingXl: Dp = 24.dp
    const val AnimFastMs = 120           // 动效 120ms
    const val AnimNormalMs = 200         // 200ms
    const val AnimSlowMs = 320           // 320ms
    // cubic-bezier(0.2, 0, 0, 1) 动效曲线
    const val AnimEasingX = 0.2f
}

/** 主题模式 */
enum class ThemeMode { DARK, LIGHT, SYSTEM }

/** App 主题状态容器（轻量本地状态；持久化由 ui.store.SettingsStore 负责） */
class AppThemeState {
    var mode by mutableStateOf(ThemeMode.DARK)
        private set
    // setMode 与属性 setter JVM 签名冲突（Platform declaration clash）且无调用方，
    // 统一走 `state.mode = value` 属性写法（ad-found 修编译）。
    fun setModeByName(name: String) {
        mode = when (name) {
            "light" -> ThemeMode.LIGHT
            "system" -> ThemeMode.SYSTEM
            else -> ThemeMode.DARK
        }
    }
}

val LocalAppThemeState = staticCompositionLocalOf { AppThemeState() }

val LocalEasySshPalette = staticCompositionLocalOf { DarkPalette }

/** String("dark"/"light"/"system") -> ThemeMode，与 SettingsStore 主题 key 语义一致 */
fun themeModeFromName(name: String): ThemeMode = when (name) {
    "light" -> ThemeMode.LIGHT
    "system" -> ThemeMode.SYSTEM
    else -> ThemeMode.DARK
}

fun ThemeMode.toStorageName(): String = when (this) {
    ThemeMode.DARK -> "dark"
    ThemeMode.LIGHT -> "light"
    ThemeMode.SYSTEM -> "system"
}

/** §5.2 token -> Material3 ColorScheme 映射 */
private fun paletteToColorScheme(p: EasySshPalette): ColorScheme {
    val dark = p.isDark
    return if (dark) {
        darkColorScheme(
            primary = p.accent,
            onPrimary = Color(0xFF00391F),
            primaryContainer = p.accentStrong,
            onPrimaryContainer = Color(0xFFD7FBE9),
            secondary = p.bgElevated,
            onSecondary = p.textPrimary,
            secondaryContainer = p.bgElevated,
            onSecondaryContainer = p.textPrimary,
            tertiary = p.warning,
            onTertiary = Color(0xFF2E1A00),
            tertiaryContainer = p.warning,
            onTertiaryContainer = Color(0xFF2E1A00),
            error = p.danger,
            onError = Color(0xFF2B0505),
            errorContainer = p.danger,
            onErrorContainer = Color(0xFF2B0505),
            background = p.bgPrimary,
            onBackground = p.textPrimary,
            surface = p.bgSecondary,
            onSurface = p.textPrimary,
            surfaceVariant = p.bgElevated,
            onSurfaceVariant = p.textSecondary,
            outline = p.textMuted,
            outlineVariant = p.bgElevated,
            inverseSurface = p.bgSecondary,
            inverseOnSurface = p.textPrimary,
            scrim = Color(0xB3000000),
            surfaceTint = p.accent,
        )
    } else {
        lightColorScheme(
            primary = p.accent,
            onPrimary = Color(0xFFFFFFFF),
            primaryContainer = p.accentStrong,
            onPrimaryContainer = Color(0xFFFFFFFF),
            secondary = p.bgElevated,
            onSecondary = p.textPrimary,
            secondaryContainer = p.bgSecondary,
            onSecondaryContainer = p.textPrimary,
            tertiary = p.warning,
            onTertiary = Color(0xFFFFFFFF),
            tertiaryContainer = p.warning,
            onTertiaryContainer = Color(0xFFFFFFFF),
            error = p.danger,
            onError = Color(0xFFFFFFFF),
            errorContainer = p.danger,
            onErrorContainer = Color(0xFFFFFFFF),
            background = p.bgPrimary,
            onBackground = p.textPrimary,
            surface = p.bgSecondary,
            onSurface = p.textPrimary,
            surfaceVariant = p.bgElevated,
            onSurfaceVariant = p.textSecondary,
            outline = p.textMuted,
            outlineVariant = p.bgSecondary,
            inverseSurface = p.bgSecondary,
            inverseOnSurface = p.textPrimary,
            scrim = Color(0x99000000),
            surfaceTint = p.accent,
        )
    }
}

/**
 * EasySSH 主题入口。
 * mode = SYSTEM 时跟随系统深浅；终端区恒深底（palette.terminalBg 不随主题切换到浅色值语义，
 * 浅色主题下为 #0F172A，与 §5.2 一致）。
 */
@Composable
fun EasySSHTheme(
    mode: ThemeMode,
    content: @Composable () -> Unit,
) {
    val dark = when (mode) {
        ThemeMode.DARK -> true
        ThemeMode.LIGHT -> false
        ThemeMode.SYSTEM -> isSystemInDarkTheme()
    }
    val palette = if (dark) DarkPalette else LightPalette
    CompositionLocalProvider(LocalEasySshPalette provides palette) {
        MaterialTheme(
            colorScheme = paletteToColorScheme(palette),
            content = content,
        )
    }
}
