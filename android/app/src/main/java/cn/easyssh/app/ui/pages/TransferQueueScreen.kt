package cn.easyssh.app.ui.pages

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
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
import cn.easyssh.app.ui.LocalEasySshPalette
import cn.easyssh.app.ui.LocalTransferStore
import cn.easyssh.app.ui.SubPageScaffold
import cn.easyssh.app.ui.TransferState
import cn.easyssh.app.ui.TransferTask
import cn.easyssh.app.ui.formatBytes
import cn.easyssh.app.ui.formatSpeed
import kotlinx.coroutines.launch

/**
 * §6.4 传输队列页：任务卡片（速度/进度/暂停恢复取消，对齐 xfer_pause/resume/cancel）。
 *
 * 签名固定（ad-found 接线）：
 *   TransferQueueScreen(onBack = popBack)
 */
@Composable
fun TransferQueueScreen(onBack: () -> Unit) {
    val store = LocalTransferStore.current
    val p = LocalEasySshPalette.current
    val scope = rememberCoroutineScope()
    val tasks by store.tasks.collectAsState()

    SubPageScaffold(
        title = stringResource(R.string.queue_title),
        onBack = onBack,
    ) {
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .background(MaterialTheme.colorScheme.background),
            contentPadding = androidx.compose.foundation.layout.PaddingValues(Dimens.SpacingLg),
            verticalArrangement = Arrangement.spacedBy(Dimens.SpacingMd),
        ) {
            items(tasks, key = { it.id }) { task ->
                TransferTaskCard(
                    task = task,
                    onPause = { scope.launch { store.pause(task.id) } },
                    onResume = { scope.launch { store.resume(task.id) } },
                    onCancel = { scope.launch { store.cancel(task.id) } },
                )
            }
            if (tasks.isEmpty()) {
                item {
                    EText(
                        text = stringResource(R.string.queue_empty),
                        maxLines = 2,
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(Dimens.SpacingXl),
                        textAlign = androidx.compose.ui.text.style.TextAlign.Center,
                    )
                }
            }
        }
    }
}

@Composable
private fun TransferTaskCard(
    task: TransferTask,
    onPause: () -> Unit,
    onResume: () -> Unit,
    onCancel: () -> Unit,
) {
    val p = LocalEasySshPalette.current
    val progress = if (task.totalBytes > 0) {
        (task.transferredBytes.toDouble() / task.totalBytes).toFloat().coerceIn(0f, 1f)
    } else 0f
    val stateColor = when (task.state) {
        // QUEUED = 续传已排队（C-01 resume 后瞬间态），按运行色显示
        TransferState.QUEUED, TransferState.RUNNING -> p.accent
        TransferState.PAUSED -> p.warning
        TransferState.DONE -> p.success
        TransferState.FAILED, TransferState.CANCELED -> p.danger
    }
    Surface(
        shape = RoundedCornerShape(Dimens.CardRadius),
        color = MaterialTheme.colorScheme.surfaceVariant,
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(Dimens.SpacingMd)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                EText(
                    text = if (task.direction == cn.easyssh.app.ui.TransferDirection.UPLOAD) "↑" else "↓",
                    maxLines = 1,
                    fontSize = 15.sp,
                    color = stateColor,
                )
                Spacer(Modifier.width(Dimens.SpacingSm))
                EText(
                    text = task.name,
                    maxLines = 1,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.weight(1f),
                )
                EText(
                    text = stringResource(transferStateLabel(task.state)),
                    maxLines = 1,
                    fontSize = 11.sp,
                    color = stateColor,
                )
            }
            Spacer(Modifier.height(Dimens.SpacingXs))
            LinearProgressIndicator(
                progress = { progress },
                modifier = Modifier.fillMaxWidth().height(4.dp),
            )
            Spacer(Modifier.height(Dimens.SpacingXs))
            ETextMetric(
                text = "${formatBytes(task.transferredBytes)} / ${formatBytes(task.totalBytes)} · ${formatSpeed(task.speedBps)}",
                maxLines = 1,
                fontSize = 12.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(Dimens.SpacingXs))
            Row(horizontalArrangement = Arrangement.spacedBy(Dimens.SpacingSm)) {
                when (task.state) {
                    TransferState.RUNNING -> OutlinedButton(
                        onClick = onPause,
                        modifier = Modifier.height(Dimens.TouchTargetMin),
                    ) { EText(stringResource(R.string.queue_pause), maxLines = 1) }
                    TransferState.PAUSED -> OutlinedButton(
                        onClick = onResume,
                        modifier = Modifier.height(Dimens.TouchTargetMin),
                    ) { EText(stringResource(R.string.queue_resume), maxLines = 1) }
                    else -> Spacer(Modifier.width(0.dp))
                }
                TextButton(
                    onClick = onCancel,
                    enabled = task.state == TransferState.RUNNING || task.state == TransferState.PAUSED ||
                        task.state == TransferState.QUEUED,
                    modifier = Modifier.height(Dimens.TouchTargetMin),
                ) {
                    EText(stringResource(R.string.queue_cancel), maxLines = 1, color = p.danger)
                }
            }
        }
    }
}

private fun transferStateLabel(state: TransferState): Int = when (state) {
    TransferState.QUEUED -> R.string.queue_state_queued
    TransferState.RUNNING -> R.string.queue_state_running
    TransferState.PAUSED -> R.string.queue_state_paused
    TransferState.DONE -> R.string.queue_state_done
    TransferState.FAILED -> R.string.queue_state_failed
    TransferState.CANCELED -> R.string.queue_state_canceled
}
