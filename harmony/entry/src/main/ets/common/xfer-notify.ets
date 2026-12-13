/**
 * E5 / 6.4.5（鸿蒙侧）：传输进度通知
 *
 * 与安卓 `NotifyCenter` 对齐：有任务在跑时发一条带进度的常驻通知，
 * 完成/失败/暂停时更新文案，全部结束后撤销。
 *
 * 说明：鸿蒙的「后台长时任务」需要 `backgroundTaskManager.startBackgroundRunning`
 * 且必须在 UIAbility 前台时调用；本文件只做通知，后台长时任务另接（TODO 见文件尾）。
 */
import { notificationManager } from '@kit.NotificationKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { wantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';

const TAG: string = 'easyssh-xfer-notify';
const NOTIF_ID: number = 0x5A01;

export interface XferNotifyState {
  name: string;
  /** 已传字节 */
  bytes: number;
  /** 总字节（0=未知） */
  total: number;
  /** running | paused | done | error */
  state: string;
  /** 当前运行中的任务数 */
  running: number;
}

function pct(s: XferNotifyState): number {
  if (s.total <= 0) {
    return -1;
  }
  return Math.min(100, Math.floor(s.bytes * 100 / s.total));
}

function fmt(n: number): string {
  if (!Number.isFinite(n) || n <= 0) {
    return '0B';
  }
  if (n >= 1024 * 1024 * 1024) {
    return `${(n / 1024 / 1024 / 1024).toFixed(1)}GB`;
  }
  if (n >= 1024 * 1024) {
    return `${(n / 1024 / 1024).toFixed(1)}MB`;
  }
  return `${Math.max(1, Math.round(n / 1024))}KB`;
}

function title(s: XferNotifyState): string {
  if (s.state === 'done') {
    return 'EasySSH 传输完成';
  }
  if (s.state === 'paused') {
    return 'EasySSH 传输已暂停';
  }
  if (s.state === 'error') {
    return 'EasySSH 传输失败';
  }
  return s.running > 1 ? `EasySSH 传输（${s.running} 个任务）` : 'EasySSH 传输';
}

function text(s: XferNotifyState): string {
  if (s.state === 'done') {
    return `${s.name} 已完成`;
  }
  if (s.state === 'paused') {
    return `${s.name} 已暂停（可在 SFTP 面板继续）`;
  }
  if (s.state === 'error') {
    return `${s.name} 失败`;
  }
  const p = pct(s);
  return p >= 0
    ? `${s.name}  ${fmt(s.bytes)}/${fmt(s.total)}  ${p}%`
    : `${s.name}  ${fmt(s.bytes)}`;
}

/** 是否已获得通知授权（未授权时 publish 会抛；做一次性探测） */
let enabled: boolean = true;

export function notifyXfer(s: XferNotifyState): void {
  if (!enabled) {
    return;
  }
  const p = pct(s);
  const req: notificationManager.NotificationRequest = {
    id: NOTIF_ID,
    content: {
      notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
      normal: {
        title: title(s),
        text: text(s),
      },
    },
  };
  notificationManager.publish(req).catch((e: BusinessError) => {
    // 1600004 = 用户未授权通知；置位开关避免每条都打日志
    if (e.code === 1600004) {
      enabled = false;
    }
    hilog.warn(0, TAG, 'publish fail code=%{public}d msg=%{public}s', e.code, e.message);
  });
}

export function cancelXferNotify(): void {
  notificationManager.cancel(NOTIF_ID).catch((e: BusinessError) => {
    hilog.warn(0, TAG, 'cancel fail code=%{public}d', e.code);
  });
}

/**
 * TODO（E5 后台长时任务，需 UIAbility 上下文）：
 *   import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
 *   await backgroundTaskManager.startBackgroundRunning(ctx,
 *     backgroundTaskManager.BackgroundMode.DATA_TRANSFER, wantAgentObj);
 * 需要在 module.json5 声明 ohos.permission.KEEP_BACKGROUND_RUNNING，
 * 并在任务全部结束时 stopBackgroundRunning。当前窗口未接，先保证通知可用。
 */

/* ================= 6.4.6 后台长时任务（DATA_TRANSFER） ================= */

let abilityCtx: common.UIAbilityContext | null = null;
let bgRunning: boolean = false;

/** 由页面在入队前绑定 UIAbilityContext（后台任务必须携带） */
export function bindXferContext(c: common.UIAbilityContext): void {
  abilityCtx = c;
}

/** 传输开始：申请后台长时任务，切后台/锁屏不被系统回收 */
export async function startXferBackground(): Promise<void> {
  const ctx = abilityCtx;
  if (ctx === null || bgRunning) {
    return;
  }
  try {
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: 'cn.easyssh.app',
        abilityName: 'EntryAbility',
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
    };
    const agent = await wantAgent.getWantAgent(info);
    await backgroundTaskManager.startBackgroundRunning(
      ctx, backgroundTaskManager.BackgroundMode.DATA_TRANSFER, agent);
    bgRunning = true;
    hilog.info(0, TAG, 'bg task started (DATA_TRANSFER)');
  } catch (e) {
    hilog.warn(0, TAG, 'bg start fail: %{public}s', (e as Error).message);
  }
}

/** 全部任务结束：释放后台长时任务 */
export async function stopXferBackground(): Promise<void> {
  const ctx = abilityCtx;
  if (ctx === null || !bgRunning) {
    return;
  }
  try {
    await backgroundTaskManager.stopBackgroundRunning(ctx);
    hilog.info(0, TAG, 'bg task stopped');
  } catch (e) {
    hilog.warn(0, TAG, 'bg stop fail: %{public}s', (e as Error).message);
  }
  bgRunning = false;
}