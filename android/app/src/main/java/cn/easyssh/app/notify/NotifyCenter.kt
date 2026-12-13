package cn.easyssh.app.notify

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.compose.runtime.mutableStateOf
import androidx.core.app.NotificationCompat
import cn.easyssh.app.R
import cn.easyssh.app.ui.TransferDirection
import cn.easyssh.app.ui.TransferState

/**
 * E5 / 6.4.6：传输进度常驻通知 + 前台服务。
 *
 * 设计依据（mobile-ui-design.md）：
 * - E5「通知栏会话状态」P0
 * - 6.4.5「通知栏常驻进度」、6.4.6「断点续传 + 切后台继续（前台服务）」
 *
 * 语义：
 * - 有 RUNNING 任务时挂**前台服务**（切后台不被杀），通知显示进度；
 * - 没有 RUNNING 任务时降级为普通通知（可取消），服务停止；
 * - 暂停 / 失败 / 完成都有对应文案，完成后 3 秒内撤销。
 *
 * 注意：本类只做展示，不参与传输逻辑；进度来源是 ResumableTransferStore.onProgress。
 *
 * —— 本版修复（review-v5.3.9）——
 * - P1-2：前台服务通知与进度/终态通知**分两个 ID**。平台语义是 `stopService` 销毁服务时
 *   会连带撤销它的前台通知；两者共用同一 ID 时，「传输已暂停 / 失败」会在服务停止那一帧
 *   被一起抹掉（3 秒可见窗口都拿不到）。现在服务固定用 [ID_SERVICE]（常驻、低打扰、无进度条），
 *   进度与终态走 [ID_PROGRESS]，服务销毁不影响后者。
 * - P1-5：所有文案改走 `R.string.xfer_notif_*` 四语资源；`appCtx == null`（进程重建但 init 尚未跑）
 *   时回落中文常量，不再 `throw IllegalStateException`（同因 P2-5），Service 侧的构建改由调用方传 context。
 * - P1-1：前台服务启动失败（Android 14 缺 FOREGROUND_SERVICE_DATA_SYNC / 通知权限被拒）
 *   不再静默吞掉，通过 [serviceError] 交给 UI 用 Snackbar 提示（传输本身继续）。
 */
object NotifyCenter {

    private const val TAG = "NotifyCenter"

    private const val CHANNEL_ID = "easyssh_xfer"

    /** 前台服务通知 ID（固定、低打扰、常驻）—— 只有它在服务销毁时被撤销 */
    const val ID_SERVICE = 0x5A01

    /** 进度 / 终态通知 ID（独立 ID：暂停、失败、完成提示不会被服务销毁连带撤销） */
    const val ID_PROGRESS = 0x5A02

    // ——— appCtx 缺失（进程重建 / init 未跑）时的回落文案：只保证不崩、不留空白通知 ———
    // 正常路径一律走 R.string.xfer_notif_*（四语）。
    private const val FB_CHANNEL_NAME = "传输进度"
    private const val FB_CHANNEL_DESC = "SFTP 传输进度与后台续传状态"
    private const val FB_TITLE = "EasySSH 传输"
    private const val FB_SERVICE_TEXT = "后台传输中"
    private const val FB_PREPARING = "准备中…"

    @Volatile
    private var appCtx: Context? = null

    /** 最近一次已知的任务快照（服务重建时也能显示）；空串 = 尚未有事件，构建时取资源默认值 */
    @Volatile
    private var running = 0
    @Volatile
    private var title: String = ""
    @Volatile
    private var text: String = ""
    @Volatile
    private var pct: Int = 0
    @Volatile
    private var indeterminate: Boolean = true

    /**
     * P1-1：前台服务启动失败原因（人类可读的异常摘要），null = 无错误。
     * UI 侧消费后请置回 null（一次性提示语义）。
     */
    val serviceError = mutableStateOf<String?>(null)

    private val mainHandler: Handler by lazy { Handler(Looper.getMainLooper()) }

    fun init(ctx: Context) {
        appCtx = ctx.applicationContext
        ensureChannel()
    }

    private fun nm(): NotificationManager? =
        appCtx?.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager

    /** 资源取文案；appCtx 缺失时回落常量（P1-5）。 */
    private fun s(resId: Int, fallback: String): String =
        appCtx?.getString(resId) ?: fallback

    /** 带占位符的资源取文案；任何异常/缺失都回落常量，绝不让通知构建抛异常。 */
    private fun sf(resId: Int, fallback: String, vararg args: Any): String = try {
        appCtx?.getString(resId, *args) ?: fallback
    } catch (_: Throwable) {
        fallback
    }

    /** 终态文案（"%1$s 已保存" 等）：唯一占位符是任务名，缺失时直接回落任务名。 */
    private fun sfName(resId: Int, name: String): String = sf(resId, name, name)

    private fun ensureChannel() {
        val ctx = appCtx ?: return
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val mgr = nm() ?: return
        if (mgr.getNotificationChannel(CHANNEL_ID) != null) return
        val ch = NotificationChannel(
            CHANNEL_ID,
            s(R.string.xfer_notif_channel_name, FB_CHANNEL_NAME),
            NotificationManager.IMPORTANCE_LOW, // 静默：进度更新不响铃
        ).apply {
            description = s(R.string.xfer_notif_channel_desc, FB_CHANNEL_DESC)
            setShowBadge(false)
        }
        mgr.createNotificationChannel(ch)
    }

    /**
     * 进度 / 终态通知（ID_PROGRESS）。
     *
     * @param ctx 调用方 context（Service 重建时 appCtx 可能为空，此时用传入的 context 构建，
     *            避免 P2-5 的 `throw IllegalStateException` 崩溃）
     */
    private fun build(ctx: Context): Notification {
        val t = title.ifEmpty { s(R.string.xfer_notif_title, FB_TITLE) }
        val body = text.ifEmpty { s(R.string.xfer_notif_preparing, FB_PREPARING) }
        val n = NotificationCompat.Builder(ctx, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(t)
            .setContentText(body)
            .setOngoing(running > 0)
            .setOnlyAlertOnce(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)

        if (running > 0) {
            if (indeterminate) {
                n.setProgress(0, 0, true)
            } else {
                n.setProgress(100, pct.coerceIn(0, 100), false)
            }
        }
        return n.build()
    }

    /**
     * 前台服务自己的通知（ID_SERVICE）：固定内容、低打扰、无进度条。
     * 与进度通知分离的目的见类注释 P1-2 —— 服务被销毁时只撤这一条。
     */
    fun serviceNotification(ctx: Context): Notification {
        val count = running.coerceAtLeast(0)
        val t = s(R.string.xfer_notif_title, FB_TITLE)
        val body = if (count > 1) {
            sf(R.string.xfer_notif_service_text_multi, FB_SERVICE_TEXT, count)
        } else {
            s(R.string.xfer_notif_service_text, FB_SERVICE_TEXT)
        }
        return NotificationCompat.Builder(ctx, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(t)
            .setContentText(body)
            .setOngoing(true)
            .setSilent(true) // 低打扰：不响铃/不振动
            .setOnlyAlertOnce(true)
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .build()
    }

    /**
     * 进度回调入口（节流由调用方负责，这里只在内容变化时刷通知）。
     *
     * @param name 任务名（含 ↓/↑ 前缀）
     * @param transferred 已传字节
     * @param total 总字节（0=未知）
     * @param runningCount 当前 RUNNING 任务数（>0 用前台服务）
     */
    fun onProgress(name: String, transferred: Long, total: Long, runningCount: Int) {
        val ctx = appCtx ?: return
        ensureChannel()
        running = runningCount
        title = if (runningCount > 1) {
            sf(R.string.xfer_notif_title_multi, FB_TITLE, runningCount)
        } else {
            s(R.string.xfer_notif_title, FB_TITLE)
        }
        indeterminate = total <= 0
        pct = if (total > 0) ((transferred * 100) / total).toInt() else 0
        // 纯数字行（任务名 + 字节 + 百分比）：不含可翻译词条，故按代码拼接
        text = if (total > 0) {
            "$name  ${fmt(transferred)}/${fmt(total)}  $pct%"
        } else {
            "$name  ${fmt(transferred)}"
        }

        if (runningCount > 0) {
            startService(ctx)
        }
        notifyProgress(ctx)
        if (runningCount <= 0) stopService(ctx)
    }

    /** 暂停 / 失败 / 完成态（不显示进度条） */
    fun onState(name: String, state: TransferState, runningCount: Int) {
        val ctx = appCtx ?: return
        ensureChannel()
        running = runningCount
        indeterminate = false
        pct = if (state == TransferState.DONE) 100 else 0
        title = when (state) {
            TransferState.DONE -> s(R.string.xfer_notif_done_title, FB_TITLE)
            TransferState.PAUSED -> s(R.string.xfer_notif_paused_title, FB_TITLE)
            TransferState.FAILED -> s(R.string.xfer_notif_failed_title, FB_TITLE)
            else -> s(R.string.xfer_notif_title, FB_TITLE)
        }
        text = when (state) {
            TransferState.DONE -> sfName(R.string.xfer_notif_done_text, name)
            TransferState.PAUSED -> sfName(R.string.xfer_notif_paused_text, name)
            TransferState.FAILED -> sfName(R.string.xfer_notif_failed_text, name)
            else -> name
        }
        if (runningCount > 0) {
            startService(ctx)
        }
        // 先发终态（ID_PROGRESS），再停服务（只撤 ID_SERVICE）→ 暂停/失败提示不会被连带撤销
        notifyProgress(ctx)
        if (runningCount <= 0) stopService(ctx)
        if (state == TransferState.DONE) {
            // 完成态给 3 秒可见窗口后撤销，避免常驻占位
            mainHandler.postDelayed({
                if (running == 0) nm()?.cancel(ID_PROGRESS)
            }, 3000)
        }
    }

    private fun notifyProgress(ctx: Context) {
        val mgr = nm() ?: return
        try {
            mgr.notify(ID_PROGRESS, build(ctx))
        } catch (t: Throwable) {
            Log.w(TAG, "notify progress failed: ${t.javaClass.simpleName}: ${t.message}")
        }
    }

    private fun startService(ctx: Context) {
        try {
            val i = Intent(ctx, TransferService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ctx.startForegroundService(i)
            } else {
                ctx.startService(i)
            }
        } catch (t: Throwable) {
            // P1-1：前台服务被系统拒绝（缺 FOREGROUND_SERVICE_DATA_SYNC / 通知权限被拒）时
            // 不再静默 → 记日志 + 上报 UI（Snackbar），同时退化为普通进度通知，传输继续。
            reportServiceFailure(t)
            notifyProgress(ctx)
        }
    }

    /**
     * P1-1：把前台服务失败原因交给 UI（主线程安全）。
     * 由 [startService] 与 [TransferService.onStartCommand] 共用。
     */
    internal fun reportServiceFailure(t: Throwable) {
        val detail = buildString {
            append(t.javaClass.simpleName)
            val m = t.message
            if (!m.isNullOrBlank()) append(": ").append(m)
        }
        Log.w(TAG, "foreground service failed: $detail")
        mainHandler.post { serviceError.value = detail }
    }

    private fun stopService(ctx: Context) {
        try {
            ctx.stopService(Intent(ctx, TransferService::class.java))
        } catch (_: Throwable) {
        }
    }

    private fun fmt(n: Long): String = when {
        n >= 1024L * 1024L * 1024L -> String.format("%.1fGB", n / (1024.0 * 1024.0 * 1024.0))
        n >= 1024L * 1024L -> String.format("%.1fMB", n / (1024.0 * 1024.0))
        n >= 1024L -> "${n / 1024}KB"
        else -> "${n}B"
    }

    /** 方向前缀（供文案使用） */
    fun arrow(d: TransferDirection): String =
        if (d == TransferDirection.DOWNLOAD) "↓" else "↑"
}
