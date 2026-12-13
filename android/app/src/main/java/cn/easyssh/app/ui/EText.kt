package cn.easyssh.app.ui

import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.sp

/**
 * §5.5 唯一文本出口 EText —— 禁止业务代码裸用 Text 不设 maxLines。
 * 内建：maxLines（默认 1）+ ellipsis；tabular=true 时数字走等宽（tabular figures），
 * 四语下延迟/速率/进度列不跳动。
 */
@Composable
fun EText(
    text: String,
    modifier: Modifier = Modifier,
    maxLines: Int = 1,
    overflow: TextOverflow = TextOverflow.Ellipsis,
    tabular: Boolean = false,
    style: TextStyle? = null,
    fontSize: TextUnit = TextUnit.Unspecified,
    fontWeight: FontWeight? = null,
    lineHeight: TextUnit = TextUnit.Unspecified,
    letterSpacing: TextUnit = TextUnit.Unspecified,
    color: Color = Color.Unspecified,
    textAlign: TextAlign? = null,
    softWrap: Boolean = false,
) {
    val base = style ?: LocalTextStyle.current
    val resolved = if (tabular) base.copy(fontFeatureSettings = "tnum") else base
    Text(
        text = text,
        modifier = modifier,
        color = color,
        fontSize = fontSize,
        fontWeight = fontWeight,
        lineHeight = lineHeight,
        letterSpacing = letterSpacing,
        maxLines = maxLines,
        minLines = 1,
        overflow = overflow,
        softWrap = softWrap,
        textAlign = textAlign,
        style = resolved,
    )
}

/** 底部 Tab 标签：固定 10sp、单行 ellipsis（§5.5 组件级规则第 1 条） */
@Composable
fun ETextTabLabel(
    text: String,
    modifier: Modifier = Modifier,
    color: Color = Color.Unspecified,
) {
    EText(
        text = text,
        modifier = modifier,
        maxLines = 1,
        overflow = TextOverflow.Ellipsis,
        fontSize = 10.sp,
        color = color,
    )
}

/** 数字/延迟/速率统一封装（默认 tabular figures）； fontWeight/tabular 供传输队列等进度行定制 */
@Composable
fun ETextMetric(
    text: String,
    modifier: Modifier = Modifier,
    fontSize: TextUnit = TextUnit.Unspecified,
    color: Color = Color.Unspecified,
    maxLines: Int = 1,
    fontWeight: FontWeight? = null,
    tabular: Boolean = true,
) {
    EText(
        text = text,
        modifier = modifier,
        maxLines = maxLines,
        tabular = tabular,
        fontSize = fontSize,
        fontWeight = fontWeight,
        color = color,
    )
}
