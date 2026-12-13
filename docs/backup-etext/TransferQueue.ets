/* EasySSH 手机版 · 传输队列页（传输 Tab 子视图，§6.4 / E5）。
 *
 * UI 与状态管理：
 * - TransferHub（本文件导出单例）：任务队列 + 串行执行器 + 暂停/恢复/取消，
 *   SftpBrowse.ets 入队（SftpBrowse → TransferQueue 单向依赖）。
 * - 任务卡片：文件名/方向徽章/速度/进度条/暂停恢复取消按钮。
 * - 状态机：Queued → Running → Done | Error | Canceled；Queued 可 Paused。
 *
 * TODO(NAPI-GAP xfer-progress)：当前 bridgeMod.sftpDownload/sftpUpload 为一次性
 *   Promise（lib.rs E4/T1），无中途进度回调，无暂停/恢复/取消原语：
 *   - 运行中进度条为不确定样式（黄条占位），速度在完成后按字节数/耗时回填；
 *   - Running 取消 = 完成后丢弃结果并删除半成品文件（Queued 取消 = 直接出队）；
 *   - 前台服务常驻通知（E5：活跃会话数/传输进度）由 Ability 层接入（本页仅暴露
 *     TransferHub.all() 供其轮询）。
 *   Rust 侧需补：sftpTransferStart(进度 TSFN)/sftpTransferPause/Resume/Cancel。
 */

import bridgeMod from 'libeasyssh_napi.so';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { t } from '../common/i18n';
import { EText } from '../common/EText';
import { AppTheme } from '../common/Theme';

const TAG: string = 'easyssh-xfer';
const MAX_XFER_BYTES: number = 16 * 1024 * 1024; // 与 lib.rs 上限对齐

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
  size: number;           // 预估字节数（0=未知）
  session: Object | null; // SshSessionApi 形状（透传给 bridgeMod，本页不消费其方法）
  state: XferState;
  progress: number;       // 0-100（完成回填；运行中为不确定样式）
  speedBps: number;       // 完成后回填（字节/秒）
  err: string;
  cancelRequested: boolean;
  startedAt: number;
  finishedAt: number;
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

/* ---------- 传输中枢：入队 + 串行执行 + 暂停/恢复/取消 ---------- */

export class TransferHub {
  private static tasks: XferTask[] = [];
  private static nextId: number = 1;
  private static pumping: boolean = false;
  /** 页面订阅：任务状态变化后回调（页面刷新 @State 快照） */
  static onChanged: (() => void) | null = null;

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
      err: '',
      cancelRequested: false,
      startedAt: 0,
      finishedAt: 0,
    };
    TransferHub.tasks.push(t);
    TransferHub.notify();
    TransferHub.pump();
    return t.id;
  }

  static pause(id: number): void {
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      if (TransferHub.tasks[i].id === id && TransferHub.tasks[i].state === XferState.Queued) {
        TransferHub.tasks[i].state = XferState.Paused;
        TransferHub.notify();
        return;
      }
    }
  }

  static resume(id: number): void {
    for (let i = 0; i < TransferHub.tasks.length; i++) {
      if (TransferHub.tasks[i].id === id && TransferHub.tasks[i].state === XferState.Paused) {
        TransferHub.tasks[i].state = XferState.Queued;
        TransferHub.notify();
        TransferHub.pump();
        return;
      }
    }
  }

  /** 取消：Queued/Paused 直接出队；Running 标记 cancelRequested（完成后置 Canceled 并清半成品） */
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
        t.err = '';
        t.cancelRequested = false;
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
    if (TransferHub.onChanged !== null) {
      TransferHub.onChanged();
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
        picked.state = XferState.Running;
        picked.startedAt = Date.now();
        TransferHub.notify();
        try {
          let bytes = 0;
          if (picked.direction === 'down') {
            bytes = await bridgeMod.sftpDownload(picked.session, picked.remotePath,
              picked.localPath, MAX_XFER_BYTES);
          } else {
            bytes = await bridgeMod.sftpUpload(picked.session, picked.remotePath,
              picked.localPath, MAX_XFER_BYTES);
          }
          const elapsedMs = Math.max(1, Date.now() - picked.startedAt);
          picked.progress = 100;
          picked.speedBps = Math.round((bytes * 1000) / elapsedMs);
          if (picked.cancelRequested) {
            picked.state = XferState.Canceled;
            // 半成品清理：下载在本地，删除残留文件
            if (picked.direction === 'down') {
              try {
                fileIo.unlinkSync(picked.localPath);
              } catch (e) {
                // 文件可能未生成
              }
            }
          } else {
            picked.state = XferState.Done;
          }
          picked.finishedAt = Date.now();
        } catch (e) {
          picked.state = XferState.Error;
          picked.err = (e as Error).message;
          picked.finishedAt = Date.now();
          hilog.error(0, TAG, 'xfer %{public}s %{public}s fail: %{public}s',
            picked.direction, picked.name, picked.err);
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

  aboutToAppear(): void {
    this.tasks = TransferHub.all();
    TransferHub.onChanged = (): void => {
      this.tasks = TransferHub.all();
    };
  }

  aboutToDisappear(): void {
    if (TransferHub.onChanged !== null) {
      TransferHub.onChanged = null;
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
          EText({ content: this.toast, fsize: 13, color: AppTheme.c('bg-primary'), lines: 2 })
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
          EText({ content: this.stateText(t.state), fsize: 12, color: this.stateColor(t.state), lines: 1 })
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
          EText({ content: mt('mobile.transfer.stateRunning'), fsize: 11, color: AppTheme.c('warning'), lines: 1 })
            .layoutWeight(1)
          this.cardBtn(mt('mobile.transfer.actCancel'), '#7F1D1D', (): void => {
            TransferHub.cancel(t.id);
          })
        } else if (t.state === XferState.Paused) {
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
    if (t.state === XferState.Running) {
      return '35%'; // TODO(NAPI-GAP xfer-progress)：进度回调接入后按字节比回填
    }
    return '0%';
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
