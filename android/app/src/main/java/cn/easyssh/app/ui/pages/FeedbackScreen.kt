package cn.easyssh.app.ui.pages

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.widget.Toast
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cn.easyssh.app.BuildConfig
import cn.easyssh.app.R
import cn.easyssh.app.ui.Dimens
import cn.easyssh.app.ui.EText
import cn.easyssh.app.ui.LocalEasySshPalette
import cn.easyssh.app.ui.SettingRow
import cn.easyssh.app.ui.SubPageScaffold

/** 反馈正文长度约束（§2.15 反馈/日志）：最少 5 字、最多 2000 字 */
private const val FEEDBACK_MIN_LEN = 5
private const val FEEDBACK_MAX_LEN = 2000

/** 官方反馈入口（只做浏览器跳转，不做任何网络上报） */
private const val FEEDBACK_SITE_URL = "https://easyssh.cn"

/** 反馈类型三选一（问题反馈 / 功能建议 / 其他），labelRes 指向四语文案 */
private enum class FeedbackKind(val labelRes: Int) {
    BUG(R.string.feedback_type_bug),
    FEATURE(R.string.feedback_type_feature),
    OTHER(R.string.feedback_type_other),
}

/**
 * §2.15 反馈/日志页（我的 → 反馈与建议）。
 *
 * 形态：类型 chip 三选一 + 多行正文（5–2000 字带计数）+ 附日志开关 + 复制 / 打开官网入口。
 * 本页不发起任何网络请求，也不读取本地文件系统：
 *   - 「复制反馈内容」→ 类型 + 正文 + 设备信息 拼文本进剪贴板；
 *   - 「打开官网反馈入口」→ ACTION_VIEW 打开 easyssh.cn。
 */
@Composable
fun FeedbackScreen(onBack: () -> Unit) {
    val p = LocalEasySshPalette.current
    val clipboard = LocalClipboardManager.current
    val ctx = LocalContext.current

    var kindName by rememberSaveable { mutableStateOf(FeedbackKind.BUG.name) }
    var content by rememberSaveable { mutableStateOf("") }
    var attachLog by rememberSaveable { mutableStateOf(false) }
    var includeSessionLog by rememberSaveable { mutableStateOf(true) }

    val kind = FeedbackKind.values().firstOrNull { it.name == kindName } ?: FeedbackKind.BUG
    val kindLabel = stringResource(kind.labelRes)
    val trimmed = content.trim()
    val length = trimmed.length
    val tooShort = length in 1 until FEEDBACK_MIN_LEN
    val contentValid = length in FEEDBACK_MIN_LEN..FEEDBACK_MAX_LEN

    // 设备信息（Build.MODEL / Build.VERSION.RELEASE / BuildConfig.VERSION_NAME）
    val deviceInfo = stringResource(
        R.string.feedback_device_value,
        Build.MODEL,
        Build.VERSION.RELEASE,
        BuildConfig.VERSION_NAME,
    )
    // 日志摘要占位文案：附件开关打开时只描述"包含什么"，不产生任何文件读取。
    val logPlaceholder = stringResource(R.string.feedback_log_placeholder)

    // 复制文本在组合期就拼好（stringResource 只能在 @Composable 上下文调用，
    // onClick 内直接用捕获的字符串，避免非组合函数里调 stringResource）。
    val payloadBase = stringResource(R.string.feedback_copy_payload, kindLabel, trimmed, deviceInfo)
    val payloadLogLine = stringResource(R.string.feedback_copy_log_line, logPlaceholder)
    val payload = if (attachLog && includeSessionLog) payloadBase + "\n" + payloadLogLine else payloadBase

    fun copyPayload() {
        if (!contentValid) {
            Toast.makeText(
                ctx,
                ctx.getString(R.string.feedback_copy_need_len, FEEDBACK_MIN_LEN, FEEDBACK_MAX_LEN),
                Toast.LENGTH_SHORT,
            ).show()
            return
        }
        clipboard.setText(AnnotatedString(payload))
        Toast.makeText(ctx, ctx.getString(R.string.feedback_copy_done), Toast.LENGTH_SHORT).show()
    }

    fun openSite() {
        try {
            ctx.startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse(FEEDBACK_SITE_URL))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        } catch (e: Exception) {
            Toast.makeText(
                ctx,
                ctx.getString(R.string.feedback_open_site_fail, FEEDBACK_SITE_URL),
                Toast.LENGTH_LONG,
            ).show()
        }
    }

    SubPageScaffold(title = stringResource(R.string.feedback_page_title), onBack = onBack) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            // —— 反馈类型（三选一 chip） ——
            EText(
                text = stringResource(R.string.feedback_type_section),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                FeedbackKind.values().forEach { k ->
                    FilterChip(
                        selected = kind == k,
                        onClick = { kindName = k.name },
                        label = { EText(stringResource(k.labelRes), maxLines = 1) },
                    )
                }
            }

            HorizontalDivider()

            // —— 反馈内容（多行 + 字数计数） ——
            Row(verticalAlignment = Alignment.CenterVertically) {
                EText(
                    text = stringResource(R.string.feedback_content_section),
                    maxLines = 1,
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = p.accent,
                    modifier = Modifier.weight(1f),
                )
                EText(
                    text = stringResource(
                        R.string.feedback_content_counter,
                        length,
                        FEEDBACK_MAX_LEN,
                    ),
                    maxLines = 1,
                    fontSize = 12.sp,
                    tabular = true,
                    color = if (length > FEEDBACK_MAX_LEN) p.danger
                    else MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            OutlinedTextField(
                value = content,
                onValueChange = { if (it.length <= FEEDBACK_MAX_LEN) content = it },
                singleLine = false,
                minLines = 6,
                maxLines = 12,
                placeholder = { EText(stringResource(R.string.feedback_content_placeholder), maxLines = 1) },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(160.dp),
            )
            EText(
                text = if (tooShort) {
                    stringResource(R.string.feedback_content_too_short, FEEDBACK_MIN_LEN)
                } else {
                    stringResource(R.string.feedback_content_hint, FEEDBACK_MIN_LEN, FEEDBACK_MAX_LEN)
                },
                maxLines = 2,
                fontSize = 11.sp,
                color = if (tooShort) p.danger else MaterialTheme.colorScheme.onSurfaceVariant,
            )

            // —— 附日志开关（默认关） ——
            SettingRow(
                title = stringResource(R.string.feedback_attach_log),
                subtitle = stringResource(R.string.feedback_attach_log_sub),
                checked = attachLog,
                onCheckedChange = { on ->
                    attachLog = on
                    if (on) includeSessionLog = true
                },
            )
            if (attachLog) {
                // 只勾选"包含最近会话错误日志摘要"，不做任何文件读取。
                // TODO(§2.15 日志接入点)：真正接入时在此处调用日志模块导出摘要，替换占位文案。
                //   接入点 1：读取最近会话错误日志的桥接方法应为 SshBridge/TerminalBridge 新增
                //             exportRecentErrorDigest(limit: Int): String（当前双端桥无该方法）。
                //   接入点 2：拿到摘要后写入下方 payload（feedback_log_placeholder 替换为真实摘要），
                //             并保证脱敏（host/用户名/路径）后再拼入复制文本。
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(Dimens.TouchTargetMin)
                        .padding(start = Dimens.SpacingLg),
                ) {
                    Checkbox(
                        checked = includeSessionLog,
                        onCheckedChange = { includeSessionLog = it },
                    )
                    Spacer(Modifier.width(Dimens.SpacingSm))
                    EText(
                        text = stringResource(R.string.feedback_attach_log_item),
                        maxLines = 2,
                        fontSize = 13.sp,
                        modifier = Modifier.weight(1f),
                    )
                }
                EText(
                    text = stringResource(R.string.feedback_attach_log_todo),
                    maxLines = 3,
                    fontSize = 11.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.padding(start = Dimens.SpacingLg),
                )
            }

            HorizontalDivider()

            // —— 设备信息（只展示，随复制文本一起带走） ——
            EText(
                text = stringResource(R.string.feedback_device_info),
                maxLines = 1,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = p.accent,
            )
            EText(
                text = deviceInfo,
                maxLines = 2,
                fontSize = 12.sp,
                tabular = true,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            EText(
                text = FEEDBACK_SITE_URL,
                maxLines = 1,
                fontSize = 12.sp,
                tabular = true,
                color = p.accent,
            )

            // —— 主操作：复制反馈内容 ——
            Button(
                onClick = { copyPayload() },
                enabled = contentValid,
                modifier = Modifier
                    .fillMaxWidth()
                    .height(Dimens.BtnPrimaryHeight),
                shape = RoundedCornerShape(Dimens.ButtonRadius),
            ) {
                EText(stringResource(R.string.feedback_copy), maxLines = 1)
            }

            // —— 次操作：打开官网反馈入口（ACTION_VIEW，失败 catch 后 Toast） ——
            OutlinedButton(
                onClick = { openSite() },
                modifier = Modifier
                    .fillMaxWidth()
                    .height(Dimens.BtnPrimaryHeight),
            ) {
                EText(stringResource(R.string.feedback_open_site), maxLines = 1)
            }

            // 说明行：本页不上传，只复制 / 打开浏览器（四语文案）
            EText(
                text = stringResource(R.string.feedback_no_upload_hint),
                maxLines = 3,
                fontSize = 11.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.padding(top = Dimens.SpacingXs),
            )
        }
    }
}
