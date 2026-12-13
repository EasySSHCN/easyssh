package cn.easyssh.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.KeyboardArrowDown
import androidx.compose.material.icons.filled.KeyboardArrowLeft
import androidx.compose.material.icons.filled.KeyboardArrowUp
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.animation.AnimatedVisibility
import java.util.Locale

/** 通用小组件：子页脚手架 / 确认框（§5.5 按钮堆叠）/ 设置行 / 折叠分组 / 状态点 / 字节格式化 */

/** 字节格式化（tabular 显示） */
fun formatBytes(bytes: Long): String = when {
    bytes >= (1L shl 20) -> String.format(Locale.US, "%.1fMB", bytes / 1048576.0)
    bytes >= (1L shl 10) -> String.format(Locale.US, "%.1fKB", bytes / 1024.0)
    else -> "${bytes}B"
}

fun formatLatency(ms: Int?): String = if (ms != null) "${ms}ms" else "—"

fun formatSpeed(bps: Long): String = "${formatBytes(bps)}/s"

/** 会话状态语义色（§6.3：●绿 ◐黄 ○灰 ▲红） */
@Composable
fun statusColor(status: HostStatus): Color {
    val p = LocalEasySshPalette.current
    return when (status) {
        HostStatus.CONNECTED -> p.success
        HostStatus.CONNECTING, HostStatus.RECONNECTING -> p.warning
        HostStatus.FINGERPRINT_WARN -> p.danger
        HostStatus.OFFLINE -> p.textMuted
    }
}

@Composable
fun statusColorForTerminal(status: TerminalSessionStatus): Color {
    val p = LocalEasySshPalette.current
    return when (status) {
        TerminalSessionStatus.CONNECTED -> p.success
        TerminalSessionStatus.RECONNECTING -> p.warning
        TerminalSessionStatus.FINGERPRINT_WARN -> p.danger
        TerminalSessionStatus.DISCONNECTED -> p.textMuted
    }
}

/** 状态圆点（●） */
@Composable
fun StatusDot(color: Color, size: androidx.compose.ui.unit.Dp = Dimens.StatusDotSize) {
    Box(
        modifier = Modifier
            .size(size)
            .clip(CircleShape)
            .background(color),
    )
}

/**
 * 子页脚手架：返回 + 标题。标题走 §5.5：单行 ellipsis，标题区挤压。
 */
@Composable
fun SubPageScaffold(
    title: String,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
    actions: @Composable RowScopeAlias.() -> Unit = {},
    content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit,
) {
    androidx.compose.foundation.layout.Column(modifier = modifier.fillMaxWidth()) {
        Surface(color = MaterialTheme.colorScheme.surface) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(Dimens.BtnPrimaryHeight)
                    .padding(horizontal = Dimens.SpacingSm),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                androidx.compose.material3.IconButton(onClick = onBack) {
                    Icon(
                        // KeyboardArrowLeft 是 filled 包的扩展属性：必须 import 短名访问，
                        // 全限定路径对扩展属性无效（编译 Unresolved）。
                        Icons.Filled.KeyboardArrowLeft,
                        contentDescription = title,
                    )
                }
                EText(
                    text = title,
                    modifier = Modifier.weight(1f),
                    fontSize = 17.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                actions()
            }
        }
        content()
    }
}

/** RowScope 别名，避免散落 import */
typealias RowScopeAlias = androidx.compose.foundation.layout.RowScope

/**
 * 确认对话框：§5.5 对话框按钮组——横排超宽风险高（en/ko），统一走 Column 全宽堆叠。
 * danger=true 时确认按钮红字（删除/断开等危险操作红字二次确认）。
 */
@Composable
fun ConfirmDialog(
    title: String,
    text: String,
    confirmText: String,
    dismissText: String,
    onConfirm: () -> Unit,
    onDismiss: () -> Unit,
    danger: Boolean = false,
) {
    val p = LocalEasySshPalette.current
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { EText(title, maxLines = 2, fontWeight = FontWeight.SemiBold) },
        text = { EText(text, maxLines = 4, color = if (danger) p.danger else MaterialTheme.colorScheme.onSurfaceVariant) },
        confirmButton = {
            Column(modifier = Modifier.fillMaxWidth()) {
                TextButton(
                    onClick = onConfirm,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(Dimens.ActionItemHeight),
                ) {
                    EText(confirmText, color = if (danger) p.danger else MaterialTheme.colorScheme.primary, maxLines = 1)
                }
                TextButton(
                    onClick = onDismiss,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(Dimens.ActionItemHeight),
                ) {
                    EText(dismissText, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
                }
            }
        },
    )
}

/** 折叠分组（HostEdit 四分组用）；header 高度 ≥ TouchTargetMin */
@Composable
fun ExpandableSection(
    title: String,
    expanded: Boolean,
    onToggle: () -> Unit,
    modifier: Modifier = Modifier,
    content: @Composable androidx.compose.foundation.layout.ColumnScope.() -> Unit,
) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(Dimens.CardRadius),
        color = MaterialTheme.colorScheme.surfaceVariant,
    ) {
        Column {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .heightInMin()
                    .clickable(onClick = onToggle)
                    .padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingMd),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                EText(
                    text = title,
                    modifier = Modifier.weight(1f),
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                Icon(
                    if (expanded) Icons.Filled.KeyboardArrowUp else Icons.Filled.KeyboardArrowDown,
                    contentDescription = title,
                    modifier = Modifier.rotate(if (expanded) 0f else 180f),
                )
            }
            AnimatedVisibility(visible = expanded) {
                Column(modifier = Modifier.padding(horizontal = Dimens.SpacingLg, vertical = Dimens.SpacingSm)) {
                    content()
                }
            }
        }
    }
}

private fun Modifier.heightInMin(): Modifier = this.then(
    Modifier.height(Dimens.TouchTargetMin)
)

/** 设置行：标题 maxLines=2 + 副标题 1 行；右侧值区右对齐固定区（§5.5） */
@Composable
fun SettingRow(
    title: String,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    valueText: String? = null,
    checked: Boolean? = null,
    onCheckedChange: ((Boolean) -> Unit)? = null,
    onClick: (() -> Unit)? = null,
    leading: @Composable (() -> Unit)? = null,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .height(Dimens.ActionItemHeight)
            .clickable(enabled = onClick != null || onCheckedChange != null) {
                onClick?.invoke()
            }
            .padding(horizontal = Dimens.SpacingLg),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        if (leading != null) {
            leading()
            Spacer(Modifier.width(Dimens.SpacingMd))
        }
        Column(modifier = Modifier.weight(1f)) {
            EText(title, maxLines = 2, fontSize = 15.sp)
            if (subtitle != null) {
                EText(subtitle, fontSize = 12.sp, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        Spacer(Modifier.width(Dimens.SpacingSm))
        if (checked != null && onCheckedChange != null) {
            androidx.compose.material3.Switch(checked = checked, onCheckedChange = onCheckedChange)
        } else if (valueText != null) {
            EText(
                valueText,
                maxLines = 1,
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                textAlign = androidx.compose.ui.text.style.TextAlign.End,
            )
        }
    }
}

/** 分组胶囊（内容撑开，横向滚动容器内使用） */
@Composable
fun GroupPill(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
) {
    val p = LocalEasySshPalette.current
    Surface(
        shape = RoundedCornerShape(Dimens.PillRadius),
        color = if (selected) p.accent else MaterialTheme.colorScheme.surfaceVariant,
        border = if (selected) null else androidx.compose.foundation.BorderStroke(
            1.dp, MaterialTheme.colorScheme.outline,
        ),
        modifier = Modifier.clip(RoundedCornerShape(Dimens.PillRadius)),
    ) {
        EText(
            text = label,
            maxLines = 1,
            fontSize = 13.sp,
            color = if (selected) Color.White else MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier
                .clickable(onClick = onClick)
                .padding(horizontal = Dimens.SpacingLg, vertical = 6.dp),
        )
    }
}

/** 固定宽徽章容器（延迟/状态徽章：不与文本抢位） */
@Composable
fun FixedBadge(
    text: String,
    color: Color,
    modifier: Modifier = Modifier,
) {
    Surface(
        shape = RoundedCornerShape(Dimens.PillRadius),
        color = color.copy(alpha = 0.14f),
        modifier = modifier.width(Dimens.LatencyBadgeWidth),
    ) {
        EText(
            text = text,
            maxLines = 1,
            tabular = true,
            fontSize = 12.sp,
            color = color,
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            modifier = Modifier.padding(horizontal = Dimens.SpacingXs, vertical = 3.dp),
        )
    }
}
