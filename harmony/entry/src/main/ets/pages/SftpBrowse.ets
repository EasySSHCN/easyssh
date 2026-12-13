/* EasySSH 手机版 · SFTP 双面板浏览页（传输 Tab 主视图，§6.4）。
 *
 * 布局：上下双面板——本地（filesDir，含 Download/sftp 子目录）在上、远程在下；
 * 每条目：图标/名称/大小/mtime + 右侧固定宽行动按钮（本地 ↑ 上传、远程 ↓ 下载）；
 * 长按条目 → 底部动作面板（下载/上传/重命名/删除/新建目录/属性/整目录下载）；
 * 路径面包屑 + 返回上级；目录加载 loading 骨架（§5.5：文本一律 EText + maxLines+ellipsis，
 * 触控 ≥44vp，右侧行动区固定宽不与文本抢位）。
 *
 * 数据面：
 * - 远程：NAPI bridgeMod.sftpLs(session, path) → JSON [{name,isDir,size,mtime}]；
 *   下载/上传经 TransferHub 入队（见 TransferQueue.ets），实际执行走
 *   bridgeMod.sftpDownload / sftpUpload（lib.rs E4/T1 已有导出）。
 * - 本地：@kit.CoreFileKit fileIo（listFile/stat/mkdir/rename/unlink/rmdir），
 *   初始目录 = UIAbilityContext.filesDir。
 * - 会话来源：SftpSessionHub（本文件导出单例）。TerminalPage（并行 worker 重写版）
 *   连接成功后调 SftpSessionHub.set(session, hostLabel)；断开调 clear()。
 *
 * NAPI 缺口（本页以 TODO 桩承载，不阻塞编译，见报告缺口清单）：
 *   sftpMkdir / sftpRename / sftpRemove / sftpRmDir / sftpStat(权限位) /
 *   sftpDownloadDir(整目录递归下载) / 传输进度与暂停恢复取消回调。
 */

import bridgeMod from 'libeasyssh_napi.so';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { t, tf } from '../common/i18n';
import { TransferHub } from './TransferQueue';
import { bindXferContext } from '../common/xfer-notify';
import { EText } from '../common/EText';
import { AppTheme } from '../common/Theme';

const TAG: string = 'easyssh-sftp';
const MAX_REMOTE_BYTES: number = 16 * 1024 * 1024; // 与 lib.rs SFTP_DEFAULT_MAX 对齐

/* ---------- 本页词条（集成收口：词典已并入 common/i18n.ets mobile 段，走全局 t() 回落链） ---------- */

function mt(key: string): string {
  return t(key);
}

/* ---------- 类型面 ---------- */

/** SshSession 本地类型面（.so 类在 ArkTS 检查器下视为 any；对齐 TerminalPage.ets） */
export interface SshSessionApi {
  shell(cols: number | undefined, rows: number | undefined,
    onData: (err: Error | null, msg: string) => void): void;
  write(data: string): void;
  resize(cols: number, rows: number): void;
  disconnect(reason: string | undefined): void;
}

/** 远程条目（Rust sftpLs JSON 数组元素） */
export interface SftpRemoteItem {
  name: string;
  isDir: boolean;
  size: number;
  mtime: number;
}

/** 本地条目（fileIo 枚举结果） */
export interface SftpLocalItem {
  name: string;
  isDir: boolean;
  size: number;
  mtime: number;
}

/** 面包屑节点 */
interface Crumb {
  name: string;
  path: string;
}

/** 长按动作面板目标 */
interface SheetTarget {
  side: string;   // 'local' | 'remote'
  name: string;
  isDir: boolean;
}

/** 属性弹窗数据 */
interface PropsData {
  title: string;
  side: string;
  name: string;
  isDir: boolean;
  size: number;
  mtime: number;
}

/** 输入对话框种类 */
type DialogKind = 'none' | 'renameLocal' | 'mkdirLocal' | 'deleteLocal';

function fmtSize(n: number): string {
  if (n < 1024) {
    return `${n} B`;
  }
  if (n < 1024 * 1024) {
    return `${(n / 1024).toFixed(1)} KB`;
  }
  if (n < 1024 * 1024 * 1024) {
    return `${(n / (1024 * 1024)).toFixed(1)} MB`;
  }
  return `${(n / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

function fmtTime(ms: number): string {
  if (ms <= 0) {
    return '—';
  }
  const d = new Date(ms);
  const p2 = (v: number): string => {
    return v < 10 ? `0${v}` : `${v}`;
  };
  return `${d.getFullYear()}-${p2(d.getMonth() + 1)}-${p2(d.getDate())} ${p2(d.getHours())}:${p2(d.getMinutes())}`;
}

/** 路径拼接（base 可能以 / 结尾） */
function joinPath(base: string, name: string): string {
  const b = base.endsWith('/') ? base : `${base}/`;
  return `${b}${name}`;
}

/* ---------- 会话持有单例：TerminalPage 连接成功后注入，本页与队列页共用 ---------- */

export class SftpSessionHub {
  private static session: SshSessionApi | null = null;
  private static hostLabel: string = '';

  /** 连接成功后由 TerminalPage 注入（session 为 SshSessionApi 形状对象） */
  static set(s: SshSessionApi, label: string): void {
    SftpSessionHub.session = s;
    SftpSessionHub.hostLabel = label;
  }

  static clear(): void {
    SftpSessionHub.session = null;
    SftpSessionHub.hostLabel = '';
  }

  static current(): SshSessionApi | null {
    return SftpSessionHub.session;
  }

  static label(): string {
    return SftpSessionHub.hostLabel;
  }

  static hasSession(): boolean {
    return SftpSessionHub.session !== null;
  }
}

/* ---------- 页面 ---------- */

@Component
export struct SftpBrowsePage {
  /** 宿主注入：点击常驻队列条跳转传输队列（Tab 内子视图切换由主壳处理） */
  onOpenQueue: (() => void) | null = null;

  @State localRoot: string = '';
  @State localPath: string = '';
  @State localItems: SftpLocalItem[] = [];
  @State localLoading: boolean = false;
  @State localErr: string = '';
  @State remotePath: string = '/';
  @State remoteItems: SftpRemoteItem[] = [];
  @State remoteLoading: boolean = false;
  @State remoteErr: string = '';
  @State connectedLabel: string = '';
  // 浮层状态
  @State sheetTarget: SheetTarget | null = null;
  @State propsData: PropsData | null = null;
  @State dialogKind: DialogKind = 'none';
  @State dialogName: string = '';
  @State dialogTarget: string = '';
  @State toast: string = '';
  // 队列摘要条（轮询刷新，避免跨页依赖 @Link）
  @State queueRunning: number = 0;
  @State queuePending: number = 0;
  private queueTimer: number = -1;

  aboutToAppear(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      this.localRoot = ctx.filesDir;
      this.localPath = ctx.filesDir;
      // P1-6/6.4.6：上下文在页面进入时绑定一次；后台长时任务由 TransferHub.pump()
      // 在任务真正开跑时统一申请（终端旧桥 / 本面板 / 传输 Tab 三条路径一致覆盖）。
      bindXferContext(ctx);
    } catch (e) {
      hilog.error(0, TAG, 'aboutToAppear filesDir fail: %{public}s', (e as Error).message);
    }
    this.connectedLabel = SftpSessionHub.label();
    this.loadLocal(this.localPath);
    if (SftpSessionHub.hasSession()) {
      this.loadRemote(this.remotePath);
    }
    this.queueTimer = setInterval(() => {
      this.queueRunning = TransferHub.countRunning();
      this.queuePending = TransferHub.countQueued();
    }, 800);
  }

  aboutToDisappear(): void {
    if (this.queueTimer >= 0) {
      clearInterval(this.queueTimer);
      this.queueTimer = -1;
    }
  }

  /* ---------- 数据加载 ---------- */

  private loadLocal(path: string): void {
    this.localLoading = true;
    this.localErr = '';
    try {
      const names: string[] = fileIo.listFileSync(path);
      const items: SftpLocalItem[] = [];
      for (let i = 0; i < names.length; i++) {
        const n = names[i];
        if (n === '.' || n === '..') {
          continue;
        }
        try {
          const st = fileIo.statSync(joinPath(path, n));
          const it: SftpLocalItem = {
            name: n, isDir: st.isDirectory(), size: st.size, mtime: st.mtime,
          };
          items.push(it);
        } catch (e) {
          // 单条目 stat 失败跳过（符号链接悬空等）
        }
      }
      items.sort((a: SftpLocalItem, b: SftpLocalItem) => {
        if (a.isDir !== b.isDir) {
          return a.isDir ? -1 : 1;
        }
        return a.name.localeCompare(b.name);
      });
      this.localItems = items;
    } catch (e) {
      this.localItems = [];
      this.localErr = `${mt('mobile.sftp.toastLsFail')}: ${(e as Error).message}`;
    }
    this.localLoading = false;
  }

  private async loadRemote(path: string): Promise<void> {
    const s = SftpSessionHub.current();
    if (s === null) {
      this.connectedLabel = '';
      return;
    }
    this.remoteLoading = true;
    this.remoteErr = '';
    try {
      const raw: string = await bridgeMod.sftpLs(s, path);
      const txt: string = raw;
      const v: object = JSON.parse(txt);
      if (Array.isArray(v)) {
        const items: SftpRemoteItem[] = [];
        const arr = v as SftpRemoteItem[];
        for (let i = 0; i < arr.length; i++) {
          const it: SftpRemoteItem = {
            name: `${arr[i].name}`,
            isDir: arr[i].isDir === true,
            size: Number(arr[i].size),
            mtime: Number(arr[i].mtime),
          };
          items.push(it);
        }
        this.remoteItems = items;
      } else {
        this.remoteItems = [];
        const obj = v as Record<string, string>;
        this.remoteErr = obj['error'] === undefined ? mt('mobile.sftp.toastLsFail') : obj['error'];
      }
    } catch (e) {
      this.remoteItems = [];
      this.remoteErr = (e as Error).message;
    }
    this.remoteLoading = false;
  }

  /* ---------- 导航 ---------- */

  private crumbs(path: string): Crumb[] {
    const out: Crumb[] = [];
    const root: Crumb = { name: '/', path: '/' };
    out.push(root);
    const parts = path.split('/');
    let acc = '';
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i];
      if (p.length === 0) {
        continue;
      }
      acc = `${acc}/${p}`;
      const c: Crumb = { name: p, path: acc };
      out.push(c);
    }
    return out;
  }

  private parentOf(path: string): string {
    const idx = path.lastIndexOf('/');
    if (idx <= 0) {
      return '/';
    }
    return path.substring(0, idx);
  }

  /* ---------- 传输动作 ---------- */

  private enqueueDownload(item: SftpRemoteItem): void {
    const s = SftpSessionHub.current();
    if (s === null) {
      this.showToast(mt('mobile.sftp.toastNeedSession'));
      return;
    }
    const ctx = getContext(this) as common.UIAbilityContext;
    const dir = `${ctx.filesDir}/sftp`;
    try {
      fileIo.mkdirSync(dir, true);
    } catch (e) {
      // 已存在忽略
    }
    TransferHub.enqueue('down', item.name, joinPath(this.remotePath, item.name),
      joinPath(dir, item.name), item.isDir ? 0 : item.size, s as Object);
    this.showToast(mt('mobile.sftp.toastEnqueuedDown'));
  }

  private enqueueUpload(item: SftpLocalItem): void {
    const s = SftpSessionHub.current();
    if (s === null) {
      this.showToast(mt('mobile.sftp.toastNeedSession'));
      return;
    }
    TransferHub.enqueue('up', item.name, joinPath(this.remotePath, item.name),
      joinPath(this.localPath, item.name), item.isDir ? 0 : item.size, s as Object);
    this.showToast(mt('mobile.sftp.toastEnqueuedUp'));
  }

  /* ---------- 本地文件动作（fileIo 真实实现） ---------- */

  private renameLocal(oldName: string, newName: string): void {
    if (newName.trim().length === 0 || newName.indexOf('/') >= 0) {
      this.showToast(mt('mobile.sftp.toastOpFail'));
      return;
    }
    try {
      fileIo.renameSync(joinPath(this.localPath, oldName), joinPath(this.localPath, newName.trim()));
      this.showToast(mt('mobile.sftp.toastLocalRenamed'));
      this.loadLocal(this.localPath);
    } catch (e) {
      this.showToast(`${mt('mobile.sftp.toastOpFail')}: ${(e as Error).message}`);
    }
  }

  private deleteLocal(item: SftpLocalItem): void {
    try {
      if (item.isDir) {
        fileIo.rmdirSync(joinPath(this.localPath, item.name));
      } else {
        fileIo.unlinkSync(joinPath(this.localPath, item.name));
      }
      this.showToast(mt('mobile.sftp.toastLocalDeleted'));
      this.loadLocal(this.localPath);
    } catch (e) {
      this.showToast(`${mt('mobile.sftp.toastOpFail')}: ${(e as Error).message}`);
    }
  }

  private mkdirLocal(name: string): void {
    if (name.trim().length === 0 || name.indexOf('/') >= 0) {
      this.showToast(mt('mobile.sftp.toastOpFail'));
      return;
    }
    try {
      fileIo.mkdirSync(joinPath(this.localPath, name.trim()), false);
      this.showToast(mt('mobile.sftp.toastLocalMkdir'));
      this.loadLocal(this.localPath);
    } catch (e) {
      this.showToast(`${mt('mobile.sftp.toastOpFail')}: ${(e as Error).message}`);
    }
  }

  /* ---------- 远程文件动作（it-s2 接 NAPI 真实调用：sftpRename/Remove/Mkdir/DownloadDir） ---------- */

  private async renameRemote(name: string, newName: string): Promise<void> {
    const s = SftpSessionHub.current();
    if (s === null) {
      this.showToast(mt('mobile.sftp.toastNeedSession'));
      return;
    }
    try {
      await bridgeMod.sftpRename(s, joinPath(this.remotePath, name), joinPath(this.remotePath, newName));
      this.showToast(mt('mobile.sftp.toastLocalRenamed'));
      this.loadRemote(this.remotePath);
    } catch (e) {
      this.showToast(`${mt('mobile.sftp.toastOpFail')}: ${(e as Error).message}`);
    }
  }

  private async deleteRemote(name: string, isDir: boolean): Promise<void> {
    const s = SftpSessionHub.current();
    if (s === null) {
      this.showToast(mt('mobile.sftp.toastNeedSession'));
      return;
    }
    // isDir=true → sftpRemove 递归删除整目录；undefined → 仅删文件/空目录
    this.remoteLoading = true;
    try {
      await bridgeMod.sftpRemove(s, joinPath(this.remotePath, name), isDir ? true : undefined);
      this.showToast(mt('mobile.sftp.toastLocalDeleted'));
      this.loadRemote(this.remotePath);
    } catch (e) {
      this.remoteLoading = false;
      this.showToast(`${mt('mobile.sftp.toastOpFail')}: ${(e as Error).message}`);
    }
  }

  private async mkdirRemote(name: string): Promise<void> {
    const s = SftpSessionHub.current();
    if (s === null) {
      this.showToast(mt('mobile.sftp.toastNeedSession'));
      return;
    }
    try {
      await bridgeMod.sftpMkdir(s, joinPath(this.remotePath, name));
      this.showToast(mt('mobile.sftp.toastLocalMkdir'));
      this.loadRemote(this.remotePath);
    } catch (e) {
      this.showToast(`${mt('mobile.sftp.toastOpFail')}: ${(e as Error).message}`);
    }
  }

  private async downloadDir(name: string): Promise<void> {
    const s = SftpSessionHub.current();
    if (s === null) {
      this.showToast(mt('mobile.sftp.toastNeedSession'));
      return;
    }
    // it-s2：sftpDownloadDir 递归下载（深度/条目防护 + 单文件 16MB 上限在 Rust 侧），
    // 本地落 filesDir/Download/sftp/<目录名>/，与单文件下载同根；结果 JSON 汇总提示
    this.remoteLoading = true;
    try {
      const localDir = joinPath(this.localRoot, `Download/sftp/${name}`);
      const r: string = await bridgeMod.sftpDownloadDir(s, joinPath(this.remotePath, name), localDir);
      const v: Record<string, Object> = JSON.parse(r) as Record<string, Object>;
      const files = Number(v['files']);
      const dirs = Number(v['dirs']);
      const failed = Array.isArray(v['failed']) ? (v['failed'] as object[]).length : 0;
      this.showToast(tf('mobile.sftp.dirDone', [String(files), String(dirs), String(failed)]));
    } catch (e) {
      this.showToast(`${mt('mobile.sftp.toastOpFail')}: ${(e as Error).message}`);
    } finally {
      this.remoteLoading = false;
    }
  }

  /* ---------- 浮层控制 ---------- */

  private showToast(msg: string): void {
    this.toast = msg;
    setTimeout(() => {
      if (this.toast === msg) {
        this.toast = '';
      }
    }, 2400);
  }

  private openSheet(side: string, name: string, isDir: boolean): void {
    const t: SheetTarget = { side: side, name: name, isDir: isDir };
    this.sheetTarget = t;
  }

  private closeSheet(): void {
    this.sheetTarget = null;
  }

  private openProps(side: string, name: string, isDir: boolean, size: number, mtime: number): void {
    const p: PropsData = {
      title: mt('mobile.sftp.propsTitle'), side: side, name: name,
      isDir: isDir, size: size, mtime: mtime,
    };
    this.propsData = p;
  }

  private openDialog(kind: DialogKind, target: string): void {
    this.dialogKind = kind;
    this.dialogTarget = target;
    this.dialogName = kind === 'renameLocal' ? target : '';
  }

  private confirmDialog(): void {
    const kind = this.dialogKind;
    this.dialogKind = 'none';
    if (kind === 'renameLocal') {
      this.renameLocal(this.dialogTarget, this.dialogName);
    } else if (kind === 'mkdirLocal') {
      this.mkdirLocal(this.dialogName);
    } else if (kind === 'deleteLocal') {
      // deleteLocal 由确认面板直接触发（delete 需要条目对象），此处仅关闭
    }
  }

  /* ---------- UI ---------- */

  build() {
    Stack() {
      Column() {
        this.headerBar()
        this.localPanel()
        this.remotePanel()
        this.queueBar()
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)

      // Toast
      if (this.toast.length > 0) {
        Column() {
          Text(this.toast).fontSize(13).fontColor(AppTheme.c('bg-primary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .padding({ left: 16, right: 16, top: 10, bottom: 10 })
            .backgroundColor(AppTheme.c('accent-text'))
            .borderRadius(10)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Center)
        .justifyContent(FlexAlign.End)
        .height('100%')
        .hitTestBehavior(HitTestMode.None)
      }

      // 长按动作面板
      if (this.sheetTarget !== null) {
        this.actionSheet()
      }

      // 属性弹窗
      if (this.propsData !== null) {
        this.propsDialog()
      }

      // 输入对话框（重命名/新建目录）
      if (this.dialogKind !== 'none') {
        this.inputDialog()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(AppTheme.c('bg-secondary'))
  }

  @Builder
  headerBar() {
    Row() {
      EText({ content: mt('mobile.sftp.title'), fsize: 18, weight: FontWeight.Bold, color: AppTheme.c('text-primary'), lines: 1 })
        .layoutWeight(1)
      if (SftpSessionHub.hasSession()) {
        Row() {
          Circle({ width: 7, height: 7 }).fill(AppTheme.c('accent-text'))
          Text(`${mt('mobile.sftp.connected')} · ${this.connectedLabel}`).fontSize(12).fontColor(AppTheme.c('accent-text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
            .margin({ left: 5 })
        }
        .constraintSize({ maxWidth: '55%' })
        .padding({ left: 8, right: 8, top: 5, bottom: 5 })
        .borderRadius(999)
        .backgroundColor(AppTheme.c('bg-primary'))
      } else {
        EText({ content: mt('mobile.sftp.notConnected'), fsize: 12, color: AppTheme.c('warning'), lines: 1 })
          .constraintSize({ maxWidth: '55%' })
      }
    }
    .width('100%')
    .height(48)
    .padding({ left: 16, right: 16 })
  }

  /**
   * B（v5.3.9）：当前路径读取点。isLocal 是调用点常量布尔（非状态），
   * 路径本体在 Builder 内直接读 @State（localPath/remotePath），
   * 避免面包屑被按值快照钉住（进目录后不刷新）。
   */
  private panelPath(isLocal: boolean): string {
    return isLocal ? this.localPath : this.remotePath;
  }

  @Builder
  panelHeader(title: string, isLocal: boolean) {
    Row() {
      EText({ content: title, fsize: 13, weight: FontWeight.Medium,
        color: isLocal ? AppTheme.c('warning') : AppTheme.c('accent-text'), lines: 1 })
      // 面包屑（横向滚动；根 + 各级目录，长语言 en/ko 下可滚）
      Scroll() {
        Row() {
          ForEach(this.crumbs(this.panelPath(isLocal)), (c: Crumb, idx: number) => {
            Row() {
              EText({ content: c.name, fsize: 12,
                color: idx === this.crumbs(this.panelPath(isLocal)).length - 1 ? AppTheme.c('text-primary') : AppTheme.c('text-secondary'), lines: 1 })
                .onClick(() => {
                  if (isLocal) {
                    this.localPath = c.path;
                    this.loadLocal(c.path);
                  } else {
                    this.remotePath = c.path;
                    this.loadRemote(c.path);
                  }
                })
              if (idx < this.crumbs(this.panelPath(isLocal)).length - 1) {
                EText({ content: '/', fsize: 12, color: AppTheme.c('text-muted'), lines: 1 })
              }
            }
          }, (c: Crumb) => c.path)
        }
        .padding({ left: 10, right: 4 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .layoutWeight(1)
      .height(44)
      .margin({ left: 10 })

      Button(this.goUpGlyph())
        .constraintSize({ minWidth: 44 })
        .height(36)
        .backgroundColor(AppTheme.c('bg-elevated'))
        .onClick(() => {
          if (isLocal) {
            this.localPath = this.parentOf(this.panelPath(isLocal));
            this.loadLocal(this.localPath);
          } else {
            this.remotePath = this.parentOf(this.panelPath(isLocal));
            this.loadRemote(this.remotePath);
          }
        })
      if (!isLocal) {
        Button('⟳')
          .constraintSize({ minWidth: 44 })
          .height(36)
          .margin({ left: 8 })
          .backgroundColor(AppTheme.c('bg-elevated'))
          .onClick(() => {
            this.loadRemote(this.panelPath(isLocal));
          })
      }
    }
    .width('100%')
    .height(48)
    .padding({ left: 12, right: 8 })
  }

  private goUpGlyph(): string {
    return '↑';
  }

  @Builder
  localPanel() {
    Column() {
      this.panelHeader(mt('mobile.sftp.localPanel'), true)
      if (this.localLoading) {
        this.skeleton()
      } else if (this.localErr.length > 0) {
        Text(this.localErr).fontSize(12).fontColor(AppTheme.c('danger')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%').padding({ left: 12, right: 12 })
      } else if (this.localItems.length === 0) {
        EText({ content: mt('mobile.sftp.emptyLocal'), fsize: 12, color: AppTheme.c('text-muted'), lines: 1 })
          .width('100%').height(40).padding({ left: 12 })
      } else {
        List() {
          ForEach(this.localItems, (it: SftpLocalItem) => {
            ListItem() {
              Row() {
                EText({ content: it.isDir ? '📁' : '📄', fsize: 16, color: AppTheme.c('text-primary'), lines: 1 })
                  .width(28)
                Column() {
                  EText({ content: it.name, fsize: 14, color: AppTheme.c('text-primary'), lines: 1 })
                  EText({ content: `${it.isDir ? '—' : fmtSize(it.size)} · ${fmtTime(it.mtime)}`,
                    fsize: 11, color: AppTheme.c('text-secondary'), lines: 1 })
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .margin({ left: 8 })
                .onClick(() => {
                  if (it.isDir) {
                    this.localPath = joinPath(this.localPath, it.name);
                    this.loadLocal(this.localPath);
                  } else {
                    this.openProps('local', it.name, it.isDir, it.size, it.mtime);
                  }
                })
                // 右侧行动区固定宽：目录=进入箭头占位；文件=↑ 上传
                if (!it.isDir) {
                  Button('↑')
                    .width(44)
                    .height(44)
                    .fontSize(16)
                    .backgroundColor('#14532D')
                    .margin({ left: 8 })
                    .onClick(() => {
                      this.enqueueUpload(it);
                    })
                } else {
                  Blank().width(44).height(44)
                }
              }
              .width('100%')
              .height(56)
              .padding({ left: 12, right: 8 })
              .gesture(LongPressGesture().onAction(() => {
                this.openSheet('local', it.name, it.isDir);
              }))
            }
          }, (it: SftpLocalItem) => `l:${it.name}:${it.mtime}`)
        }
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
    }
    .layoutWeight(1)
    .width('100%')
  }

  @Builder
  remotePanel() {
    Column() {
      this.panelHeader(mt('mobile.sftp.remotePanel'), false)
      if (!SftpSessionHub.hasSession()) {
        EText({ content: mt('mobile.sftp.notConnected'), fsize: 12, color: AppTheme.c('warning'), lines: 2 })
          .width('100%').padding({ left: 12, right: 12, top: 8 })
      } else if (this.remoteLoading) {
        this.skeleton()
      } else if (this.remoteErr.length > 0) {
        Text(`${mt('mobile.sftp.toastLsFail')}: ${this.remoteErr}`).fontSize(12).fontColor(AppTheme.c('danger')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%').padding({ left: 12, right: 12 })
      } else if (this.remoteItems.length === 0) {
        EText({ content: mt('mobile.sftp.emptyRemote'), fsize: 12, color: AppTheme.c('text-muted'), lines: 1 })
          .width('100%').height(40).padding({ left: 12 })
      } else {
        List() {
          ForEach(this.remoteItems, (it: SftpRemoteItem) => {
            ListItem() {
              Row() {
                EText({ content: it.isDir ? '📁' : '📄', fsize: 16, color: AppTheme.c('text-primary'), lines: 1 })
                  .width(28)
                Column() {
                  EText({ content: it.name, fsize: 14, color: AppTheme.c('text-primary'), lines: 1 })
                  EText({ content: `${it.isDir ? '—' : fmtSize(it.size)} · ${fmtTime(it.mtime)}`,
                    fsize: 11, color: AppTheme.c('text-secondary'), lines: 1 })
                    .margin({ top: 2 })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                .margin({ left: 8 })
                .onClick(() => {
                  if (it.isDir) {
                    this.remotePath = joinPath(this.remotePath, it.name);
                    this.loadRemote(this.remotePath);
                  } else {
                    this.openProps('remote', it.name, it.isDir, it.size, it.mtime);
                  }
                })
                // 右侧行动区固定宽：↓ 下载
                Button('↓')
                  .width(44)
                  .height(44)
                  .fontSize(16)
                  .backgroundColor('#0E4B3B')
                  .margin({ left: 8 })
                  .onClick(() => {
                    this.enqueueDownload(it);
                  })
              }
              .width('100%')
              .height(56)
              .padding({ left: 12, right: 8 })
              .gesture(LongPressGesture().onAction(() => {
                this.openSheet('remote', it.name, it.isDir);
              }))
            }
          }, (it: SftpRemoteItem) => `r:${it.name}:${it.size}:${it.mtime}`)
        }
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
      }
    }
    .layoutWeight(1)
    .width('100%')
  }

  /** 目录加载骨架（3 条灰条） */
  @Builder
  skeleton() {
    Column() {
      ForEach([1, 2, 3], (n: number) => {
        Row() {
          Blank().width(20).height(20).borderRadius(6).backgroundColor(AppTheme.c('bg-elevated'))
          Column() {
            Blank().height(12).borderRadius(6).backgroundColor(AppTheme.c('bg-elevated'))
              .width(`${80 - n * 12}%`)
            Blank().height(9).borderRadius(5).backgroundColor('#16283C')
              .width(`${55 - n * 8}%`)
              .margin({ top: 6 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .margin({ left: 10 })
        }
        .width('100%')
        .height(52)
        .padding({ left: 12, right: 12 })
        .margin({ top: 4 })
      }, (n: number) => `sk:${n}`)
    }
    .width('100%')
  }

  /** 常驻队列条（§6.4 底部队列摘要；数字/符号不参与翻译） */
  @Builder
  queueBar() {
    Row() {
      Text(`↑ ${this.queueRunning > 0 ? '●' : '—'}`).fontSize(13).fontColor(AppTheme.c('warning')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      Text(`↓ ${this.queuePending}`).fontSize(13).fontColor(AppTheme.c('accent-text')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ left: 14 })
      EText({ content: mt('mobile.sftp.queueHint'), fsize: 12, color: AppTheme.c('text-secondary'), lines: 1 })
        .margin({ left: 10 })
        .layoutWeight(1)
      EText({ content: '›', fsize: 14, color: AppTheme.c('text-muted'), lines: 1 })
    }
    .width('100%')
    .height(44)
    .padding({ left: 16, right: 12 })
    .backgroundColor(AppTheme.c('bg-primary'))
    .onClick(() => {
      if (this.onOpenQueue !== null) {
        this.onOpenQueue();
      }
    })
  }

  /** 长按动作面板（条目高度 ≥48vp，图标列固定 24vp，文字区 ellipsis） */
  @Builder
  actionSheet() {
    Column() {
      Blank()
      Column() {
        if (this.sheetTarget !== null) {
          Text(this.sheetTarget.name).fontSize(14).fontColor(AppTheme.c('text-primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontWeight(FontWeight.Medium)
            .width('100%').padding({ left: 16, right: 16, top: 14, bottom: 6 })
          this.sheetAction(mt('mobile.sftp.actProps'), 'ℹ', (): void => {
            const t = this.sheetTarget;
            this.closeSheet();
            if (t !== null) {
              this.fireProps(t);
            }
          })
          if (this.sheetTarget.side === 'remote') {
            this.sheetAction(mt('mobile.sftp.actDownload'), '↓', (): void => {
              const t = this.sheetTarget;
              this.closeSheet();
              if (t !== null) {
                this.fireRemoteAction('download', t.name, t.isDir);
              }
            })
            this.sheetAction(mt('mobile.sftp.actDirDownload'), '⇊', (): void => {
              const t = this.sheetTarget;
              this.closeSheet();
              if (t !== null) {
                this.downloadDir(t.name);
              }
            })
            this.sheetAction(mt('mobile.sftp.actRename'), '✎', (): void => {
              const t = this.sheetTarget;
              this.closeSheet();
              if (t !== null) {
                this.renameRemote(t.name, '');
              }
            })
            this.sheetAction(mt('mobile.sftp.actMkdir'), '＋', (): void => {
              this.closeSheet();
              this.mkdirRemote('');
            })
            this.sheetAction(mt('mobile.sftp.actDelete'), '🗑', (): void => {
              const t = this.sheetTarget;
              this.closeSheet();
              if (t !== null) {
                this.deleteRemote(t.name, t.isDir);
              }
            })
          } else {
            this.sheetAction(mt('mobile.sftp.actUpload'), '↑', (): void => {
              const t = this.sheetTarget;
              this.closeSheet();
              if (t !== null && !t.isDir) {
                const it: SftpLocalItem = { name: t.name, isDir: t.isDir, size: 0, mtime: 0 };
                this.enqueueUpload(it);
              }
            })
            this.sheetAction(mt('mobile.sftp.actRename'), '✎', (): void => {
              const t = this.sheetTarget;
              this.closeSheet();
              if (t !== null) {
                this.openDialog('renameLocal', t.name);
              }
            })
            this.sheetAction(mt('mobile.sftp.actMkdir'), '＋', (): void => {
              this.closeSheet();
              this.openDialog('mkdirLocal', '');
            })
            this.sheetAction(mt('mobile.sftp.actDelete'), '🗑', (): void => {
              const t = this.sheetTarget;
              this.closeSheet();
              if (t !== null) {
                this.openDialog('deleteLocal', t.name);
              }
            })
          }
          this.sheetAction(mt('mobile.sftp.actCancel'), '✕', (): void => {
            this.closeSheet();
          })
        }
      }
      .width('100%')
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius({ topLeft: 16, topRight: 16 })
      .padding({ bottom: 12 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(2,6,23,0.55)')
    .onClick(() => {
      this.closeSheet();
    })
  }

  /** 属性弹窗展示目标（补查 size/mtime：sheetTarget 未带，重查列表） */
  private fireProps(t: SheetTarget): void {
    if (t.side === 'local') {
      for (let i = 0; i < this.localItems.length; i++) {
        if (this.localItems[i].name === t.name) {
          this.openProps('local', t.name, t.isDir, this.localItems[i].size, this.localItems[i].mtime);
          return;
        }
      }
    } else {
      for (let i = 0; i < this.remoteItems.length; i++) {
        if (this.remoteItems[i].name === t.name) {
          this.openProps('remote', t.name, t.isDir, this.remoteItems[i].size, this.remoteItems[i].mtime);
          return;
        }
      }
    }
  }

  private fireRemoteAction(kind: string, name: string, isDir: boolean): void {
    if (kind === 'download') {
      for (let i = 0; i < this.remoteItems.length; i++) {
        if (this.remoteItems[i].name === name) {
          this.enqueueDownload(this.remoteItems[i]);
          return;
        }
      }
      const fallback: SftpRemoteItem = { name: name, isDir: isDir, size: 0, mtime: 0 };
      this.enqueueDownload(fallback);
    }
  }

  @Builder
  sheetAction(label: string, glyph: string, onTap: () => void) {
    Row() {
      EText({ content: glyph, fsize: 15, color: AppTheme.c('accent-text'), lines: 1 }).width(24)
      EText({ content: label, fsize: 14, color: AppTheme.c('text-primary'), lines: 1 })
        .margin({ left: 12 })
        .layoutWeight(1)
    }
    .width('100%')
    .height(52)
    .padding({ left: 20, right: 16 })
    .onClick(() => {
      onTap();
    })
  }

  @Builder
  propsDialog() {
    Column() {
      Blank()
      Column() {
        EText({ content: mt('mobile.sftp.propsTitle'), fsize: 15, weight: FontWeight.Bold, color: AppTheme.c('text-primary'), lines: 1 })
          .width('100%').padding({ left: 18, right: 18, top: 16, bottom: 8 })
        if (this.propsData !== null) {
          this.propsRow(mt('mobile.sftp.namePh') /* 复用名称行 */, 'name')
          this.propsRow(mt('mobile.sftp.propsType'), 'type')
          this.propsRow(mt('mobile.sftp.propsSize'), 'size')
          this.propsRow(mt('mobile.sftp.propsMtime'), 'mtime')
          Row() {
            EText({ content: mt('mobile.sftp.propsPerm'), fsize: 13, color: AppTheme.c('text-secondary'), lines: 1 })
            EText({ content: mt('mobile.sftp.permTodo'), fsize: 13, color: AppTheme.c('warning'), lines: 1 })
              .margin({ left: 12 })
              .layoutWeight(1)
          }
          .width('100%')
          .height(36)
          .padding({ left: 18, right: 18 })
        }
        Button(mt('mobile.sftp.btnOk'))
          .constraintSize({ minWidth: 120 })
          .height(44)
          .margin({ top: 10, bottom: 14 })
          .backgroundColor(AppTheme.c('accent-strong'))
          .onClick(() => {
            this.propsData = null;
          })
      }
      .width('86%')
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius(14)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(2,6,23,0.55)')
    .onClick(() => {
      this.propsData = null;
    })
  }

  /**
   * B（v5.3.9）：属性值读取点。kind 为常量（'name'|'type'|'size'|'mtime'），
   * 值在 Builder 内直接读 @State propsData，不再按值传入。
   */
  private propsValue(kind: string): string {
    const d: PropsData | null = this.propsData;
    if (d === null) {
      return '';
    }
    if (kind === 'name') {
      return d.name;
    }
    if (kind === 'type') {
      return d.isDir ? mt('mobile.sftp.propsTypeDir') : mt('mobile.sftp.propsTypeFile');
    }
    if (kind === 'size') {
      return d.isDir ? '—' : fmtSize(d.size);
    }
    return fmtTime(d.mtime);
  }

  /** B：propsRow(label, kind) —— label 为常量文案，值在 Builder 内按键读 @State。 */
  @Builder
  propsRow(label: string, kind: string) {
    Row() {
      EText({ content: label, fsize: 13, color: AppTheme.c('text-secondary'), lines: 1 })
      EText({ content: this.propsValue(kind), fsize: 13, color: AppTheme.c('text-primary'), lines: 1 })
        .margin({ left: 12 })
        .layoutWeight(1)
    }
    .width('100%')
    .height(36)
    .padding({ left: 18, right: 18 })
  }

  @Builder
  inputDialog() {
    Column() {
      Blank()
      Column() {
        Text(this.dialogKind === 'renameLocal' ? mt('mobile.sftp.renameTitle')
          : mt('mobile.sftp.mkdirTitle')).fontSize(15).fontColor(AppTheme.c('text-primary')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).fontWeight(FontWeight.Bold)
          .width('100%').padding({ left: 18, right: 18, top: 16, bottom: 8 })
        if (this.dialogKind === 'deleteLocal') {
          Text(`${mt('mobile.sftp.confirmDelete')}: ${this.dialogTarget}`).fontSize(13).fontColor(AppTheme.c('danger')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%').padding({ left: 18, right: 18 })
        } else {
          TextInput({ text: this.dialogName, placeholder: mt('mobile.sftp.namePh') })
            .width('100%')
            .height(44)
            .margin({ left: 18, right: 18 })
            .onChange((v: string) => {
              this.dialogName = v;
            })
        }
        Row() {
          Button(mt('mobile.sftp.actCancel'))
            .constraintSize({ minWidth: 96 })
            .height(44)
            .backgroundColor('#334155')
            .onClick(() => {
              this.dialogKind = 'none';
            })
          Button(mt('mobile.sftp.btnOk'))
            .constraintSize({ minWidth: 96 })
            .height(44)
            .margin({ left: 12 })
            .backgroundColor(this.dialogKind === 'deleteLocal' ? AppTheme.c('danger') : AppTheme.c('accent-strong'))
            .onClick(() => {
              if (this.dialogKind === 'deleteLocal') {
                const name = this.dialogTarget;
                this.dialogKind = 'none';
                for (let i = 0; i < this.localItems.length; i++) {
                  if (this.localItems[i].name === name) {
                    this.deleteLocal(this.localItems[i]);
                    break;
                  }
                }
                return;
              }
              this.confirmDialog();
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ left: 18, right: 18, top: 12, bottom: 14 })
      }
      .width('86%')
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius(14)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('rgba(2,6,23,0.55)')
  }
}
