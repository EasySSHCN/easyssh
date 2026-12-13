/* EasySSH 手机版 · 传输队列页（传输 Tab 子视图，§6.4 / E5 / M2）。
 *
 * UI 与状态管理：
 * - TransferHub（本文件导出单例）：任务队列 + 串行执行器 + 暂停/恢复/取消，
 *   SftpBrowse.ets 入队（SftpBrowse → TransferQueue 单向依赖）。
 * - 任务卡片：文件名/方向徽章/速度/真实进度条/暂停恢复取消按钮。
 * - 状态机：Queued → Running → Done | Error | Canceled；Running 可 Paused（保留 .part）。
 *
 * C-01（docs/mobile-spec-compliance-audit.md）：已接 Rust `sftpDownloadResumable` /
 *   `sftpUploadResumable`（lib.rs）——
 *   - 流式 64KB 分块，单文件上限 8GiB（方案 M2 验收 100MB 断点续传可过）；
 *   - 进度经 TSFN `"p:<已传>:<总>"` 回调 → 真实百分比 + 实时速度；
 *   - 暂停 = `sftpTransferCancel(transferId)` → Rust 下个 chunk 退出并保留 `.part`；
 *   - 恢复 = 重新入队（resume=true）→ 从 `.part` 长度 seek 续传。
 *   前台服务常驻通知（E5：活跃会话数/传输进度）仍由 Ability 层接入，本页暴露
 *   TransferHub.all() 供其轮询。
 */

import bridgeMod from 'libeasyssh_napi.so';
import { fileIo } from '@kit.CoreFileKit';
import { notifyXfer, cancelXferNotify, stopXferBackground, startXferBackground,
  bindXferContext } from '../common/xfer-notify';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { t } from '../common/i18n';
import { EText } from '../common/EText';
import { AppTheme } from '../common/Theme';

const TAG: string = 'easyssh-xfer';
/** 与 rust SFTP_MAX_FILE_BYTES 对齐（8GiB；流式读写无内存放大） */
const MAX_XFER_BYTES: number = 8 * 1024 * 1024 * 1024;
/** 半成品后缀（与 Rust SFTP_PART_SUFFIX 一致） */
const PART_SUFFIX: string = '.part';

/* ---------- 本页词条（集成收口：词典已并入 common/i18n.ets mobile 段，走全局 t() 回落链） ---------- */

function mt(key: string): string {
  return t(key);
}

/* ---------- 任务模型 ---------- */

export enum XferState {
  Queued = 0,
  Running = 1,
  Paused = 2,
  Done = 3,
  Error = 4,
  Canceled = 5,
}

export interface XferTask {
  id: number;
  name: string;
  direction: string;      // 'up' | 'down'
  remotePath: string;
  localPath: string;
  size: number;           // 预估字节数（0=未知；真实值在首条进度回调后落 total）
  session: Object | null; // SshSessionApi 形状（透传给 bridgeMod，本页不消费其方法）
  state: XferState;
  progress: number;       // 0-100（C-01：由 Rust TSFN 进度真实回填）
  speedBps: number;       // 实时速度（字节/秒，进度回调差分）
  transferred: number;    // 已传字节（含续传起点）
  total: number;          // 文件总字节（0=未知）
  err: string;
  cancelRequested: boolean;
  pauseRequested: boolean;
  startedAt: number;
  finishedAt: number;
}

/** Rust `sftpDownloadResumable` / `sftpUploadResumable` 返回 JSON */
interface XferOutcome {
  bytes: number;
  total: number;
  resumedFrom: number;
  path: string;
}

function fmtSpeed(bps: number): string {
  if (bps <= 0) {
    return '—';
  }
  if (bps < 1024) {
    return `${bps} B/s`;
  }
  if (bps < 1024 * 1024) {
    return `${(bps / 1024).toFixed(1)} KB/s`;
  }
  return `${(bps / (1024 * 1024)).toFixed(1)} MB/s`;
}

/** 字节数 → 人类可读（进度文案 "1.2MB/100MB" 用，KB/MB/GB 三档） */
function fmtBytes(n: number): string {
  if (!Number.isFinite(n) || n <= 0) {
    return '0B';
  }
  if (n < 1024) {
    return `${Math.round(n)}B`;
  }
  if (n < 1024 * 1024) {
    return `${(n / 1024).toFixed(1)}KB`;
  }
  if (n < 1024 * 1024 * 1024) {
    return `${(n / (1024 * 1024)).toFixed(1)}MB`;
  }
  return `${(n / (1024 * 1024 * 1024)).toFixed(2)}GB`;
}

/* ---------- 传输中枢：入队 + 串行执行 + 暂停/恢复/取消 ---------- */

export class TransferHub {
  private static tasks: XferTask[] = [];
  private static nextId: number = 1;
  private static pumping: boolean = false;
  /** 页面订阅：任务状态变化后回调（页面刷新 @State 快照）。
   *  P1-10：改为**监听列表**——旧单槽 `onChanged` 被任一页面 aboutToDisappear 置 null 时，
   *  会把另一个消费者（TerminalPage 的 SFTP 面板任务区）的回调一起抹掉。 */
  private static listeners: (() => void)[] = [];

  /** 订阅任务变化（同一回调重复订阅只保留一份） */
  static addListener(fn: () => void): void {
    if (TransferHub.listeners.indexOf(fn) < 0) {
      TransferHub.listeners.push(fn);
    }
  }

  static removeListener(fn: () => void): void {
    const idx = TransferHub.listeners.indexOf(fn);
    if (idx >= 0) {
      TransferHub.listeners.splice(idx, 1);
    }
  }

  static enqueue(direction: string, name: string, remotePath: string, localPath: string,
    size: number, session: Object | null): number {
    const t: XferTask = {
      id: TransferHub.nextId++,
      name: name,
      direction: direction,
      remotePath: remotePath,
      localPath: localPath,
      size: size,
      session: session,
      state: XferState.Queued,
      progress: 0,
      speedBps: 0,
      transferred: 0,
      total: size > 0 ? size : 0,
      err: '',
      cancelRequested: false,
      pauseRequested: false,
      startedAt: 0,
      finishedAt: 0,
    };
    TransferHub.tasks.push(t);
    TransferHub.notify();
    TransferHub.pump();
    return t.id;
  }

  /** 暂停：Queued 直接挂起；Running 置位 Rust 取消旗标（.part 保留，可续传） */
  static pause(id: number): void {
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      const t = TransferHub.tasks[i];
      if (t.id !== id) {
        continue;
      }
      if (t.state === XferState.Queued) {
        t.state = XferState.Paused;
        TransferHub.notify();
        return;
      }
      if (t.state === XferState.Running) {
        t.pauseRequested = true;
        try {
          bridgeMod.sftpTransferCancel(`x${t.id}`);
        } catch (e) {
          hilog.warn(0, TAG, 'pause cancel flag fail: %{public}s', (e as Error).message);
        }
        TransferHub.notify();
        return;
      }
    }
  }

  /** 恢复：Paused → Queued，pump 以 resume=true 从 .part 长度续传 */
  static resume(id: number): void {
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      const t = TransferHub.tasks[i];
      if (t.id === id && t.state === XferState.Paused) {
        t.state = XferState.Queued;
        t.pauseRequested = false;
        t.cancelRequested = false;
        t.err = '';
        t.speedBps = 0;
        t.startedAt = 0;
        TransferHub.notify();
        TransferHub.pump();
        return;
      }
    }
  }

  /** 取消：Queued/Paused 直接出队；Running 置位旗标（退出后置 Canceled 并清半成品） */
  static cancel(id: number): void {
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      const t = TransferHub.tasks[i];
      if (t.id !== id) {
        continue;
      }
      if (t.state === XferState.Queued || t.state === XferState.Paused) {
        t.state = XferState.Canceled;
        t.finishedAt = Date.now();
        TransferHub.notify();
      } else if (t.state === XferState.Running) {
        t.cancelRequested = true;
        t.pauseRequested = false;
        try {
          bridgeMod.sftpTransferCancel(`x${t.id}`);
        } catch (e) {
          hilog.warn(0, TAG, 'cancel flag fail: %{public}s', (e as Error).message);
        }
        TransferHub.notify();
      }
    }
  }

  /** 失败/取消重试：重置回队列（保留原路径与会话引用） */
  static retry(id: number): void {
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      const t = TransferHub.tasks[i];
      if (t.id === id && (t.state === XferState.Error || t.state === XferState.Canceled)) {
        t.state = XferState.Queued;
        t.progress = 0;
        t.speedBps = 0;
        t.transferred = 0;
        t.err = '';
        t.cancelRequested = false;
        t.pauseRequested = false;
        t.startedAt = 0;
        t.finishedAt = 0;
        TransferHub.notify();
        TransferHub.pump();
        return;
      }
    }
  }

  static remove(id: number): void {
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      if (TransferHub.tasks[i].id === id && TransferHub.tasks[i].state !== XferState.Running) {
        TransferHub.tasks.splice(i, 1);
        TransferHub.notify();
        return;
      }
    }
  }

  static clearFinished(): void {
    const kept: XferTask[] = [];
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      const st = TransferHub.tasks[i].state;
      if (st !== XferState.Done && st !== XferState.Error && st !== XferState.Canceled) {
        kept.push(TransferHub.tasks[i]);
      }
    }
    TransferHub.tasks = kept;
    TransferHub.notify();
  }

  static all(): XferTask[] {
    return TransferHub.tasks.slice();
  }

  static countRunning(): number {
    let n = 0;
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      if (TransferHub.tasks[i].state === XferState.Running) {
        n++;
      }
    }
    return n;
  }

  static countQueued(): number {
    let n = 0;
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      if (TransferHub.tasks[i].state === XferState.Queued || TransferHub.tasks[i].state === XferState.Paused) {
        n++;
      }
    }
    return n;
  }

  private static notify(): void {
    // 迭代副本：回调里可能（间接）增删监听，不能边遍历边改原数组
    const snapshot: (() => void)[] = TransferHub.listeners.slice();
    for (let i = 0; i < snapshot.length; i++) {
      try {
        snapshot[i]();
      } catch (e) {
        hilog.warn(0, TAG, 'listener fail: %{public}s', (e as Error).message);
      }
    }
  }

  /** 串行执行循环：一次取一个 Queued 任务跑完再取下一个（bridge 会话通道独占约束） */
  private static async pump(): Promise<void> {
    if (TransferHub.pumping) {
      return;
    }
    TransferHub.pumping = true;
    try {
      while (true) {
        let picked: XferTask | null = null;
        for (let i = 0; i < TransferHub.tasks.length; i++) {
          if (TransferHub.tasks[i].state === XferState.Queued) {
            picked = TransferHub.tasks[i];
            break;
          }
        }
        if (picked === null) {
          break;
        }
        const task: XferTask = picked;
        task.state = XferState.Running;
        task.startedAt = Date.now();
        task.transferred = 0;
        task.speedBps = 0;
        task.err = '';
        TransferHub.notify();
        // 6.4.6 硬需求（P1-6）：后台长时任务收敛到「真正开跑」这一处申请，
        // 于是终端旧桥、SFTP 面板（SftpBrowse）、传输 Tab 三条入队路径全覆盖；
        // 上下文由各页面 aboutToAppear 调 bindXferContext() 绑定一次，不散布在入队点。
        await startXferBackground();
        const xferId = `x${task.id}`;
        // C-01：进度 TSFN（"p:<已传>:<总>"，Rust 侧 512KB 一条）→ 真实百分比 + 实时速度
        const onProgress = (err: Error | null, msg: string): void => {
          if (err !== null || msg.length < 3 || msg.charAt(0) !== 'p') {
            return;
          }
          const parts = msg.substring(2).split(':');
          if (parts.length < 2) {
            return;
          }
          const got = Number(parts[0]);
          const tot = Number(parts[1]);
          if (!Number.isFinite(got)) {
            return;
          }
          task.transferred = got;
          if (Number.isFinite(tot) && tot > 0) {
            task.total = tot;
            task.progress = Math.min(99, Math.floor(got * 100 / tot));
          }
          const elapsed = Math.max(1, Date.now() - task.startedAt);
          task.speedBps = Math.round(got * 1000 / elapsed);
          TransferHub.notify();
          // E5/6.4.5：进度通知（与安卓 NotifyCenter 对齐）
          notifyXfer({
            name: task.name, bytes: task.transferred, total: task.total,
            state: 'running', running: TransferHub.countRunning(),
          });
        };
        try {
          const outcomeJson: string = task.direction === 'down'
            ? await bridgeMod.sftpDownloadResumable(task.session, xferId, task.remotePath,
              task.localPath, MAX_XFER_BYTES, true, onProgress)
            : await bridgeMod.sftpUploadResumable(task.session, xferId, task.remotePath,
              task.localPath, MAX_XFER_BYTES, true, onProgress);
          const oc = JSON.parse(outcomeJson) as Record<string, Object>;
          const ocTotal = Number(oc['total']);
          const ocBytes = Number(oc['bytes']);
          if (Number.isFinite(ocTotal) && ocTotal > 0) {
            task.total = ocTotal;
          }
          task.transferred = task.total > 0 ? task.total : task.transferred + (Number.isFinite(ocBytes) ? ocBytes : 0);
          if (task.pauseRequested) {
            // 暂停：Rust 已退出且保留 .part，等「继续」按续传重跑
            task.state = XferState.Paused;
            task.err = '';
          } else if (task.cancelRequested) {
            task.state = XferState.Canceled;
            if (task.direction === 'down') {
              try {
                fileIo.unlinkSync(task.localPath + PART_SUFFIX);
              } catch (e) {
                // 半成品可能已改名落盘
              }
            }
          } else {
            task.progress = 100;
            task.state = XferState.Done;
          }
          task.finishedAt = Date.now();
          // E5/6.4.5：终态通知
          const st: string = task.state === XferState.Done ? 'done'
            : (task.state === XferState.Paused ? 'paused' : 'error');
          notifyXfer({
            name: task.name, bytes: task.transferred, total: task.total,
            state: st, running: TransferHub.countRunning(),
          });
          if (TransferHub.countRunning() === 0) {
            setTimeout(() => {
              if (TransferHub.countRunning() === 0) {
                cancelXferNotify();  // 完成态给 3 秒可见窗口后撤销
                stopXferBackground();
              }
            }, 3000);
          }
        } catch (e) {
          const emsg = (e as Error).message;
          if (emsg.indexOf('TRANSFER_CANCELED') >= 0) {
            if (task.pauseRequested) {
              task.state = XferState.Paused;   // 暂停：.part 保留供续传
              task.err = '';
            } else {
              task.state = XferState.Canceled; // 取消：清下载半成品
              if (task.direction === 'down') {
                try {
                  fileIo.unlinkSync(task.localPath + PART_SUFFIX);
                } catch (e2) {
                  // 忽略
                }
              }
            }
          } else {
            task.state = XferState.Error;
            task.err = emsg;
            hilog.error(0, TAG, 'xfer %{public}s %{public}s fail: %{public}s',
              task.direction, task.name, task.err);
          }
          task.finishedAt = Date.now();
        }
        TransferHub.notify();
      }
    } finally {
      TransferHub.pumping = false;
    }
  }
}

/* ---------- 页面 ---------- */

@Component
export struct TransferQueuePage {
  /** 宿主注入：返回传输浏览视图（Tab 内子视图切换由主壳 Index 处理）；null=无返回钮 */
  onClose: (() => void) | null = null;
  @State tasks: XferTask[] = [];
  @State toast: string = '';
  /** P1-10：监听列表需要稳定的回调引用，才能在 aboutToDisappear 精确退订 */
  private xferListener: (() => void) | null = null;

  aboutToAppear(): void {
    // 6.4.6：后台长时任务要先有 UIAbilityContext（本页直连入队时也能申请）
    try {
      bindXferContext(getContext(this) as common.UIAbilityContext);
    } catch (e) {
      hilog.warn(0, TAG, 'bind xfer ctx fail: %{public}s', (e as Error).message);
    }
    this.tasks = TransferHub.all();
    if (this.xferListener === null) {
      this.xferListener = (): void => {
        this.tasks = TransferHub.all();
      };
      TransferHub.addListener(this.xferListener);
    }
  }

  aboutToDisappear(): void {
    if (this.xferListener !== null) {
      TransferHub.removeListener(this.xferListener);
      this.xferListener = null;
    }
  }

  private stateText(st: XferState): string {
    if (st === XferState.Queued) {
      return mt('mobile.transfer.stateQueued');
    }
    if (st === XferState.Running) {
      return mt('mobile.transfer.stateRunning');
    }
    if (st === XferState.Paused) {
      return mt('mobile.transfer.statePaused');
    }
    if (st === XferState.Done) {
      return mt('mobile.transfer.stateDone');
    }
    if (st === XferState.Error) {
      return mt('mobile.transfer.stateError');
    }
    return mt('mobile.transfer.stateCanceled');
  }

  private stateColor(st: XferState): string {
    if (st === XferState.Done) {
      return AppTheme.c('accent-text');
    }
    if (st === XferState.Error) {
      return AppTheme.c('danger');
    }
    if (st === XferState.Running) {
      return AppTheme.c('warning');
    }
    return AppTheme.c('text-secondary');
  }

  private showToast(msg: string): void {
    this.toast = msg;
    setTimeout(() => {
      if (this.toast === msg) {
        this.toast = '';
      }
    }, 2000);
  }

  build() {
    Stack() {
      Column() {
        Row() {
          if (this.onClose !== null) {
            Button('‹')
              .constraintSize({ minWidth: 44 })
              .height(36)
              .fontSize(18)
              .backgroundColor(AppTheme.c('bg-elevated'))
              .margin({ right: 8 })
              .onClick(() => {
                if (this.onClose !== null) {
                  this.onClose();
                }
              })
          }
          EText({ content: mt('mobile.transfer.title'), fsize: 18, weight: FontWeight.Bold, color: AppTheme.c('text-primary'), lines: 1 })
            .layoutWeight(1)
          Button(mt('mobile.transfer.clearDone'))
            .constraintSize({ minWidth: 88 })
            .height(36)
            .fontSize(13)
            .backgroundColor(AppTheme.c('bg-elevated'))
            .onClick(() => {
              TransferHub.clearFinished();
            })
        }
        .width('100%')
        .height(48)
        .padding({ left: 16, right: 16 })

        EText({ content: mt('mobile.transfer.notifyTodo'), fsize: 11, color: AppTheme.c('text-muted'), lines: 2 })
          .width('100%')
          .padding({ left: 16, right: 16, bottom: 6 })

        if (this.tasks.length === 0) {
          Column() {
            EText({ content: mt('mobile.transfer.empty'), fsize: 13, color: AppTheme.c('text-muted'), lines: 2,
              falign: TextAlign.Center })
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else {
          List() {
            ForEach(this.tasks, (t: XferTask) => {
              ListItem() {
                this.taskCard(t)
              }
              .margin({ left: 12, right: 12, top: 6 })
            }, (t: XferTask) => `${t.id}:${t.state}:${t.progress}`)
          }
          .layoutWeight(1)
          .scrollBar(BarState.Auto)
        }
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)

      if (this.toast.length > 0) {
        Column() {
          Text(this.toast).fontSize(13).fontColor(AppTheme.c('bg-primary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .backgroundColor(AppTheme.c('accent-text'))
            .borderRadius(10)
        }
        .width('100%')
        .height('100%')
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.End)
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.c('bg-secondary'))
  }

  @Builder
  taskCard(t: XferTask) {
    Column() {
      Row() {
        // 方向徽章
        EText({ content: t.direction === 'down' ? '↓' : '↑', fsize: 14,
          color: t.direction === 'down' ? AppTheme.c('accent-text') : AppTheme.c('warning'), lines: 1,
          falign: TextAlign.Center })
          .width(26)
          .height(26)
          .backgroundColor(AppTheme.c('bg-primary'))
          .borderRadius(8)
        Column() {
          EText({ content: t.name, fsize: 14, weight: FontWeight.Medium, color: AppTheme.c('text-primary'), lines: 1 })
          EText({ content: `${t.remotePath} → ${t.localPath}`,
            fsize: 10, color: AppTheme.c('text-muted'), lines: 1 })
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .margin({ left: 10 })
        // 状态 + 速度（右侧固定区，不与文本抢位）
        Column() {
          Text(this.stateText(t.state)).fontSize(12).fontColor(this.stateColor(t.state)).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          EText({ content: `${mt('mobile.transfer.speed')} ${fmtSpeed(t.speedBps)}`,
            fsize: 10, color: AppTheme.c('text-secondary'), lines: 1 })
            .margin({ top: 2 })
        }
        .alignItems(HorizontalAlign.End)
        .constraintSize({ maxWidth: 132 })
      }
      .width('100%')

      // 进度条（运行中=黄 35% 不确定占位；完成=绿 100%；失败/取消=红 100%）
      Row() {
        Blank()
          .backgroundColor(this.progressColor(t))
          .width(this.progressPercent(t))
          .height('100%')
          .borderRadius(4)
      }
      .width('100%')
      .height(6)
      .margin({ top: 10 })
      .borderRadius(4)
      .backgroundColor(AppTheme.c('bg-primary'))
      .clip(true)

      if (t.state === XferState.Error && t.err.length > 0) {
        EText({ content: `${mt('mobile.transfer.stateError')}: ${t.err}`, fsize: 11, color: AppTheme.c('danger'), lines: 2 })
          .width('100%')
          .margin({ top: 6 })
      }

      // 按钮组（触控 ≥44vp）
      Row() {
        if (t.state === XferState.Queued) {
          this.cardBtn(mt('mobile.transfer.actPause'), '#334155', (): void => {
            TransferHub.pause(t.id);
          })
          this.cardBtn(mt('mobile.transfer.actCancel'), '#7F1D1D', (): void => {
            TransferHub.cancel(t.id);
          })
        } else if (t.state === XferState.Running) {
          // C-01：运行中显示真实进度 + 可暂停（.part 保留续传）
          EText({ content: `${this.progressText(t)} · ${fmtSpeed(t.speedBps)}`,
            fsize: 11, color: AppTheme.c('warning'), lines: 1 })
            .layoutWeight(1)
          this.cardBtn(mt('mobile.transfer.actPause'), '#334155', (): void => {
            TransferHub.pause(t.id);
          })
          this.cardBtn(mt('mobile.transfer.actCancel'), '#7F1D1D', (): void => {
            TransferHub.cancel(t.id);
          })
        } else if (t.state === XferState.Paused) {
          EText({ content: `${this.progressText(t)} · ${mt('mobile.transfer.statePaused')}`,
            fsize: 11, color: AppTheme.c('text-secondary'), lines: 1 })
            .layoutWeight(1)
          this.cardBtn(mt('mobile.transfer.actResume'), '#14532D', (): void => {
            TransferHub.resume(t.id);
          })
          this.cardBtn(mt('mobile.transfer.actCancel'), '#7F1D1D', (): void => {
            TransferHub.cancel(t.id);
          })
        } else if (t.state === XferState.Error || t.state === XferState.Canceled) {
          this.cardBtn(mt('mobile.transfer.actRetry'), '#1E3A8A', (): void => {
            TransferHub.retry(t.id);
          })
          this.cardBtn(mt('mobile.transfer.actRemove'), '#334155', (): void => {
            TransferHub.remove(t.id);
            this.showToast(mt('mobile.transfer.removed'));
          })
        } else {
          EText({ content: t.size > 0 ? `${fmtSpeed(t.speedBps)} · ${t.size}B` : mt('mobile.transfer.unknownSize'),
            fsize: 11, color: AppTheme.c('text-muted'), lines: 1 })
            .layoutWeight(1)
          this.cardBtn(mt('mobile.transfer.actRemove'), '#334155', (): void => {
            TransferHub.remove(t.id);
            this.showToast(mt('mobile.transfer.removed'));
          })
        }
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor(AppTheme.c('bg-elevated'))
  }

  private progressColor(t: XferTask): string {
    if (t.state === XferState.Done) {
      return AppTheme.c('accent-text');
    }
    if (t.state === XferState.Error || t.state === XferState.Canceled) {
      return AppTheme.c('danger');
    }
    if (t.state === XferState.Running) {
      return AppTheme.c('warning');
    }
    return '#334155';
  }

  private progressPercent(t: XferTask): string {
    if (t.state === XferState.Done || t.state === XferState.Error || t.state === XferState.Canceled) {
      return '100%';
    }
    // C-01：真实进度（Rust TSFN 回填），暂停态保留停在哪一格
    if (t.state === XferState.Running || t.state === XferState.Paused) {
      const p = Math.max(0, Math.min(100, t.progress));
      return `${p}%`;
    }
    return '0%';
  }

  /** 已传/总字节（en/ko 下靠 tabular 数字不跳动；未知总量显示 —） */
  private progressText(t: XferTask): string {
    const got = fmtBytes(t.transferred);
    const tot = t.total > 0 ? fmtBytes(t.total) : '—';
    return `${got}/${tot}`;
  }

  @Builder
  cardBtn(label: string, bg: string, onTap: () => void) {
    Button(label)
      .constraintSize({ minWidth: 64 })
      .height(44)
      .fontSize(13)
      .backgroundColor(bg)
      .margin({ right: 8 })
      .onClick(() => {
        onTap();
      })
  }
}
