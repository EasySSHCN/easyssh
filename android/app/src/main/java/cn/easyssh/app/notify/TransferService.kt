package cn.easyssh.app.notify

import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder

/**
 * E5 / 6.4.6：传输前台服务。
 *
 * 只做一件事——把自身置于前台并挂 [NotifyCenter] 的服务通知，
 * 让 App 切后台/锁屏时传输不被系统回收（断点续传的另一半语义）。
 * 传输本体仍在 ResumableTransferStore 的协程里，不在本服务内。
 *
 * 通知 ID（review-v5.3.9 P1-2）：
 * - 前台服务固定持有 [NotifyCenter.ID_SERVICE]（低打扰、常驻、无进度条）；
 * - 进度与"暂停/失败/完成"走 [NotifyCenter.ID_PROGRESS]。
 *   两者同 ID 时，`stopService` 销毁服务会连带撤销前台通知，
 *   同 ID 的终态提示会在同一帧消失——分开后互不影响。
 */
class TransferService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // 服务通知 = 固定低打扰那一条（ID_SERVICE）；详细进度由 NotifyCenter 发到 ID_PROGRESS
        // context 传 this：进程重建（appCtx 可能为空）时也能构建通知，不再抛 IllegalStateException
        try {
            val n = NotifyCenter.serviceNotification(this)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NotifyCenter.ID_SERVICE, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NotifyCenter.ID_SERVICE, n)
            }
        } catch (t: Throwable) {
            // P1-1：Android 14 缺 FOREGROUND_SERVICE_DATA_SYNC / 通知权限被拒时 startForeground 抛
            // SecurityException。原实现让异常冒出去 → 服务崩、用户无感。
            // 现在：上报 UI（Snackbar）+ 停掉本服务，传输协程仍在进程内继续（.part 可续传）。
            NotifyCenter.reportServiceFailure(t)
            stopSelf()
            return START_NOT_STICKY
        }
        // 被系统杀掉后不自动重建：传输协程随进程终止，.part 保留可续传
        return START_NOT_STICKY
    }

    /**
     * P1-2：只撤掉本服务自己的前台通知（ID_SERVICE）。
     * 绝不使用 STOP_FOREGROUND_DETACH —— 那会把服务通知残留成普通通知；
     * 也绝不触碰 ID_PROGRESS，否则"传输已暂停 / 失败"提示会被服务销毁连带撤销。
     */
    override fun onDestroy() {
        try {
            stopForeground(Service.STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        super.onDestroy()
    }
}
