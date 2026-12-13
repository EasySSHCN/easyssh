/* 首页 · 主机列表（docs/mobile-ui-design.md §6.1）+ 会话数据层。
 *
 * 数据层（与现有 ConfigPage 存储格式兼容）：
 * - 同一 preferences 文件 gateway_cfg；键约定：
 *     hosts.index  = JSON 字符串数组（会话 id 顺序）
 *     host.<id>    = JSON HostRecord（非敏感字段全量）
 * - 敏感字段（口令/私钥文本/口令短语）一律走 securestore（Asset 加密存储）：
 *     host.<id>.pass / host.<id>.key / host.<id>.keypass
 *   业务 preferences 不落明文（与 ConfigPage gw.token 迁移策略一致）；
 * - 写操作经 AppStorage 'hosts.rev' 版本广播，HostList @Watch 自动刷新。
 *
 * UI：顶栏（标题/搜索/新建）→ 分组胶囊横滚条（内容撑开宽度）→ 会话卡片列表
 * （左侧 3vp 六色标签条 + 名称/root@host:port/备注 三行 + 右侧固定宽延迟徽章
 *  + 状态点 ●◐○▲）→ 长按底部动作面板（连接/克隆/编辑/归属地/删除，
 *  删除红字二次确认）。
 */

import { preferences } from '@kit.ArkData';
import { pasteboard } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { EText } from '../common/EText';
import { AppTheme } from '../common/Theme';
import { getSecure, setSecure, deleteSecure } from '../common/securestore';
import { t, tf } from '../common/i18n';
import { addTermSession } from './TerminalPage';
import { parseHandoff, handoffErrorKey, HandoffDraft } from '../common/handoff';
import { scanBarcode } from '@kit.ScanKit';

const PREF_NAME: string = 'gateway_cfg';
const TAG: string = 'easyssh-hostlist';

/** 会话记录（preferences JSON 持久化；敏感字段除外） */
export interface HostRecord {
  id: string;
  name: string;
  host: string;
  port: number;
  user: string;
  note: string;
  colorIdx: number;    // 0..5 → AppTheme.tagColors()
  group: string;
  authMode: string;    // password | key | ppk
  knockEnabled: boolean;
  encoding: string;    // utf8 | gbk
  bootCmd: string;
  keepalive: number;   // 秒，0=关
  gwMode: string;      // direct | gateway
  gwResourceId: string;
  status: number;      // 0 离线○ | 1 在线● | 2 重连◐ | 3 指纹告警▲
  latency: number;     // ms；-1 未测
  updatedAt: number;   // 最后修改毫秒时间戳（C-03 WebDAV mtime 冲突合并；0=未知）
}

/** 状态点符号（§6.3 状态语言） */
const STATUS_GLYPHS: string[] = ['○', '●', '◐', '▲'];

/** AppStorage 会话版本广播键 */
export const HOSTS_REV_KEY: string = 'hosts.rev';

/** 新建表单模板（Index 新建入口 / HostEdit 默认值共用） */
export function newTemplate(): HostRecord {
  const r: HostRecord = {
    id: '',
    name: '',
    host: '',
    port: 22,
    user: 'root',
    note: '',
    colorIdx: 0,
    group: '',
    authMode: 'password',
    knockEnabled: false,
    encoding: 'utf8',
    bootCmd: '',
    keepalive: 0,
    gwMode: 'direct',
    gwResourceId: '',
    status: 0,
    latency: -1,
    updatedAt: 0
  };
  return r;
}

/** 脏数据防御：JSON 反序列化后逐字段校验类型 */
function normalizeHost(raw: object): HostRecord | null {
  const r = raw as HostRecord;
  if (typeof r.id !== 'string' || r.id.length === 0) {
    return null;
  }
  const rec: HostRecord = {
    id: r.id,
    name: typeof r.name === 'string' ? r.name : '',
    host: typeof r.host === 'string' ? r.host : '',
    port: typeof r.port === 'number' && r.port > 0 ? r.port : 22,
    user: typeof r.user === 'string' ? r.user : '',
    note: typeof r.note === 'string' ? r.note : '',
    colorIdx: typeof r.colorIdx === 'number' ? r.colorIdx : 0,
    group: typeof r.group === 'string' ? r.group : '',
    authMode: typeof r.authMode === 'string' ? r.authMode : 'password',
    knockEnabled: r.knockEnabled === true,
    encoding: typeof r.encoding === 'string' ? r.encoding : 'utf8',
    bootCmd: typeof r.bootCmd === 'string' ? r.bootCmd : '',
    keepalive: typeof r.keepalive === 'number' ? r.keepalive : 0,
    gwMode: typeof r.gwMode === 'string' ? r.gwMode : 'direct',
    gwResourceId: typeof r.gwResourceId === 'string' ? r.gwResourceId : '',
    status: typeof r.status === 'number' ? r.status : 0,
    latency: typeof r.latency === 'number' ? r.latency : -1,
    updatedAt: typeof r.updatedAt === 'number' ? r.updatedAt : 0
  };
  return rec;
}

function prefsOf(ctx: common.UIAbilityContext): preferences.Preferences {
  return preferences.getPreferencesSync(ctx, { name: PREF_NAME });
}

function readIds(p: preferences.Preferences): string[] {
  const idxRaw = p.getSync('hosts.index', '[]') as string;
  const ids = JSON.parse(idxRaw) as string[];
  return Array.isArray(ids) ? ids : [];
}

function bumpRev(): void {
  const cur = AppStorage.get<number>(HOSTS_REV_KEY);
  AppStorage.setOrCreate(HOSTS_REV_KEY, (cur ?? 0) + 1);
}

/** 全量加载会话（按 hosts.index 顺序） */
export function loadHosts(ctx: common.UIAbilityContext): HostRecord[] {
  try {
    const p = prefsOf(ctx);
    const ids = readIds(p);
    const out: HostRecord[] = [];
    for (const id of ids) {
      const raw = p.getSync(`host.${id}`, '') as string;
      if (raw.length === 0) {
        continue;
      }
      const rec = normalizeHost(JSON.parse(raw) as object);
      if (rec !== null) {
        out.push(rec);
      }
    }
    return out;
  } catch (e) {
    hilog.warn(0, TAG, 'loadHosts failed: %{public}s', (e as Error).message);
    return [];
  }
}

/** 新增/更新会话（不存在则追加到末尾） */
export function saveHost(ctx: common.UIAbilityContext, rec: HostRecord): void {
  try {
    const p = prefsOf(ctx);
    const ids = readIds(p);
    if (!ids.includes(rec.id)) {
      ids.push(rec.id);
      p.putSync('hosts.index', JSON.stringify(ids));
    }
    rec.updatedAt = Date.now();  // C-03：每次保存打 mtime，供跨端冲突合并
    p.putSync(`host.${rec.id}`, JSON.stringify(rec));
    p.flush();
    bumpRev();
  } catch (e) {
    hilog.warn(0, TAG, 'saveHost failed: %{public}s', (e as Error).message);
  }
}

/** 删除会话（记录 + 敏感字段双清） */
export function deleteHost(ctx: common.UIAbilityContext, id: string): void {
  try {
    const p = prefsOf(ctx);
    const ids = readIds(p).filter((x: string) => x !== id);
    p.putSync('hosts.index', JSON.stringify(ids));
    try {
      p.deleteSync(`host.${id}`);
    } catch (e) {
    }
    p.flush();
    deleteSecure(ctx, `host.${id}.pass`);
    deleteSecure(ctx, `host.${id}.key`);
    deleteSecure(ctx, `host.${id}.keypass`);
    bumpRev();
  } catch (e) {
    hilog.warn(0, TAG, 'deleteHost failed: %{public}s', (e as Error).message);
  }
}

/** 克隆会话（含敏感字段复制），成功返回 true */
export function cloneHost(ctx: common.UIAbilityContext, id: string): boolean {
  let src: HostRecord | null = null;
  for (const h of loadHosts(ctx)) {
    if (h.id === id) {
      src = h;
      break;
    }
  }
  if (src === null) {
    return false;
  }
  const newId = `host_${Date.now()}`;
  const copy: HostRecord = {
    id: newId,
    name: `${src.name}·副本`,
    host: src.host,
    port: src.port,
    user: src.user,
    note: src.note,
    colorIdx: src.colorIdx,
    group: src.group,
    authMode: src.authMode,
    knockEnabled: src.knockEnabled,
    encoding: src.encoding,
    bootCmd: src.bootCmd,
    keepalive: src.keepalive,
    gwMode: src.gwMode,
    gwResourceId: src.gwResourceId,
    status: 0,
    latency: -1,
    updatedAt: 0
  };
  saveHost(ctx, copy);
  setSecure(ctx, `host.${newId}.pass`, getSecure(ctx, `host.${id}.pass`));
  setSecure(ctx, `host.${newId}.key`, getSecure(ctx, `host.${id}.key`));
  setSecure(ctx, `host.${newId}.keypass`, getSecure(ctx, `host.${id}.keypass`));
  return true;
}

@Component
export struct HostList {
  /** 新建/编辑入口（Index 承载 HostEdit 全屏层；rec.id==='' 表示新建） */
  onEdit: (rec: HostRecord) => void = (rec: HostRecord) => {
  };
  @State hosts: HostRecord[] = [];
  /** E6 扫码接力：弹层开关、粘贴内容、解析结果/错误 */
  @State handoffOpen: boolean = false;
  @State handoffText: string = '';
  @State handoffMsg: string = '';
  @State handoffName: string = '';
  @State handoffHost: string = '';
  @State handoffPort: string = '';
  @State handoffUser: string = '';
  @State handoffFp: string = '';
  /** E6：解析 URI 并回填预览 */
  private applyHandoff(uri: string): void {
    const r: HandoffDraft | string = parseHandoff(uri);
    if (typeof r === 'string') {
      // P1-8：错误码（empty/scheme/action/host/encoding）经 handoffErrorKey → 四语文案，
      // 内部码不再直出（旧代码显示 “✘ scheme” 这种字符串）。
      this.handoffMsg = `✘ ${t(handoffErrorKey(r))}`;
      return;
    }
    this.handoffName = r.name;
    this.handoffHost = r.host;
    this.handoffPort = `${r.port}`;
    this.handoffUser = r.user;
    this.handoffFp = r.fingerprint;
    this.handoffMsg = r.hasToken ? t('mobile.handoff.parsedToken') : t('mobile.handoff.parsed');
  }

  /** E6：调系统扫码（ScanKit），成功后解析 */
  private scanHandoff(): void {
    try {
      scanBarcode.startScanForResult(getContext(this) as common.UIAbilityContext,
        (err: BusinessError, data: scanBarcode.ScanResult) => {
          if (err) {
            // P1-8：ScanKit 的英文 message 不直接丢给用户，只带错误码走词条
            this.handoffMsg = `✘ ${tf('mobile.handoff.errScan', [String(err.code)])}`;
            return;
          }
          const txt: string = data.originalValue ?? '';
          this.handoffText = txt;
          this.applyHandoff(txt);
        });
    } catch (e) {
      const code: number = (e as BusinessError).code;
      this.handoffMsg = `✘ ${tf('mobile.handoff.errScan', [String(Number.isFinite(code) ? code : 0)])}`;
    }
  }

  /** E6 取证辅助：从系统剪贴板读取接力 URI 填入弹层输入框。
   *  与「扫码」同语义（仅填内容，不自动解析；解析仍由「粘贴解析」承担）。
   *  存在意义：弹层输入框一旦获得焦点，IME 弹出会把 bindContentCover 弹层顶掉/销毁
   *  （AGENTS.md「接力弹层两条实测机理」），导致 E6「输入→回读→点按钮」链路无法自动化。
   *  本入口**不聚焦 TextArea**，只写状态变量，因此不触发 IME，弹层保持可见可点。
   *  日志只打长度，绝不打 URI 全文（含一次性 token，不入日志）。 */
  private async pasteClipHandoff(): Promise<void> {
    hilog.info(0, TAG, 'handoff-clip-tap');
    try {
      const pb = pasteboard.getSystemPasteboard();
      const data = await pb.getData();
      const txt = data.getPrimaryText();
      const v: string = (txt === undefined || txt === null) ? '' : txt.trim();
      if (v.length === 0) {
        hilog.info(0, TAG, 'handoff-clip fail=empty');
        this.handoffMsg = t('common.clipEmpty');
        this.showToast(t('common.clipEmpty'));
        return;
      }
      this.handoffText = v;
      hilog.info(0, TAG, 'handoff-clip len=%{public}d', v.length);
      this.handoffMsg = tf('mobile.handoff.clipPasted', [String(v.length)]);
    } catch (e) {
      const msg: string = (e as Error).message;
      hilog.info(0, TAG, 'handoff-clip fail=%{public}s', msg);
      this.handoffMsg = tf('common.clipReadFail', [msg]);
      this.showToast(tf('common.clipReadFail', [msg]));
    }
  }

  /** E6：保存为会话（不写任何凭据，凭据仍由用户首次连接时输入） */
  private saveHandoff(): void {
    if (this.handoffHost.length === 0) {
      this.handoffMsg = `✘ ${t(handoffErrorKey('host'))}`;
      return;
    }
    const rec: HostRecord = newTemplate();
    const id = `host_${Date.now()}`;
    rec.id = id;
    rec.name = this.handoffName.length > 0 ? this.handoffName : `${this.handoffUser}@${this.handoffHost}`;
    rec.host = this.handoffHost;
    const p = Number(this.handoffPort);
    rec.port = Number.isFinite(p) && p > 0 && p < 65536 ? p : 22;
    rec.user = this.handoffUser.length > 0 ? this.handoffUser : 'root';
    // P1-9/D 项：指纹只作弹层预览，不再写进 note（note 会被 WebDAV 同步到桌面端并污染备注语义）
    rec.note = t('mobile.handoff.note');
    rec.updatedAt = Date.now();
    saveHost(getContext(this) as common.UIAbilityContext, rec);
    this.hosts = loadHosts(getContext(this) as common.UIAbilityContext);
    AppStorage.setOrCreate<number>(HOSTS_REV_KEY, Date.now());
    this.handoffOpen = false;
    this.handoffMsg = '';
    this.handoffText = '';
    this.onEdit(rec);
  }

  @State query: string = '';
  @State curGroup: string = '';
  @State searchOpen: boolean = false;
  @State sheetOpen: boolean = false;
  @State sheetName: string = '';
  @State sheetTargetId: string = '';
  @State delOpen: boolean = false;
  @State delName: string = '';
  @State delTargetId: string = '';
  @State toast: string = '';
  @StorageProp('appThemeMode') themeMode: number = 0;
  @StorageProp(HOSTS_REV_KEY) @Watch('onRevChange') hostsRev: number = 0;
  private ctx: common.UIAbilityContext | null = null;
  private toastTimer: number = -1;

  aboutToAppear(): void {
    this.ctx = getContext(this) as common.UIAbilityContext;
    this.reload();
  }

  aboutToDisappear(): void {
    if (this.toastTimer >= 0) {
      clearTimeout(this.toastTimer);
      this.toastTimer = -1;
    }
  }

  private onRevChange(): void {
    this.reload();
  }

  private reload(): void {
    if (this.ctx !== null) {
      this.hosts = loadHosts(this.ctx);
    }
  }

  private byId(id: string): HostRecord | null {
    for (const h of this.hosts) {
      if (h.id === id) {
        return h;
      }
    }
    return null;
  }

  private showToast(msg: string): void {
    this.toast = msg;
    if (this.toastTimer >= 0) {
      clearTimeout(this.toastTimer);
    }
    this.toastTimer = setTimeout(() => {
      this.toast = '';
      this.toastTimer = -1;
    }, 1800);
  }

  private groups(): string[] {
    const out: string[] = [];
    for (const h of this.hosts) {
      if (h.group.length > 0 && !out.includes(h.group)) {
        out.push(h.group);
      }
    }
    return out;
  }

  private filtered(): HostRecord[] {
    let arr: HostRecord[] = this.hosts;
    if (this.curGroup.length > 0) {
      const g = this.curGroup;
      arr = arr.filter((h: HostRecord) => h.group === g);
    }
    const q = this.query.trim().toLowerCase();
    if (q.length > 0) {
      arr = arr.filter((h: HostRecord) => h.host.toLowerCase().includes(q)
        || h.name.toLowerCase().includes(q)
        || h.note.toLowerCase().includes(q));
    }
    return arr;
  }

  /** 连接：组装 TerminalPage AppStorage 启动参数（与 --ps 注入通道完全一致）后跳转 */
  private connect(rec: HostRecord): void {
    if (this.ctx === null) {
      return;
    }
    const port = rec.port > 0 ? rec.port : 22;
    AppStorage.setOrCreate('termHost', rec.host);
    AppStorage.setOrCreate('termPort', String(port));
    AppStorage.setOrCreate('termUser', rec.user);
    AppStorage.setOrCreate('termPass', getSecure(this.ctx, `host.${rec.id}.pass`));
    AppStorage.setOrCreate('termAuth', rec.authMode);
    // 私钥/PPK：明文 → base64（TerminalPage decodeSync 还原；PEM/PPK 由 native 自动识别）
    let key64 = '';
    const keyText = getSecure(this.ctx, `host.${rec.id}.key`);
    if (keyText.length > 0) {
      try {
        key64 = new util.Base64Helper().encodeToStringSync(new util.TextEncoder().encodeInto(keyText));
      } catch (e) {
        key64 = '';
      }
    }
    AppStorage.setOrCreate('termKey64', key64);
    AppStorage.setOrCreate('termKeyPass', getSecure(this.ctx, `host.${rec.id}.keypass`));
    // known_hosts 期望指纹（已有则透传；首连由终端页采集落盘）
    let fp = '';
    try {
      const p = preferences.getPreferencesSync(this.ctx, { name: PREF_NAME });
      const khKey = rec.gwMode === 'gateway' ? `kh.gw.${rec.gwResourceId}` : `kh.${rec.host}:${port}`;
      fp = p.getSync(khKey, '') as string;
    } catch (e) {
      fp = '';
    }
    AppStorage.setOrCreate('termFp', fp);
    // 网关模式：长期 token 必须经 securestore 注入（gw.token 已迁出 preferences）
    if (rec.gwMode === 'gateway') {
      AppStorage.setOrCreate('termMode', 'gateway');
      AppStorage.setOrCreate('termToken', getSecure(this.ctx, 'gw.token'));
      // hm-int 集成：逐主机网关资源/密码注入（TerminalPage termGwRes/termGwPass 读取）
      AppStorage.setOrCreate('termGwRes', rec.gwResourceId);
      AppStorage.setOrCreate('termGwPass', getSecure(this.ctx, `host.${rec.id}.pass`));
    } else {
      AppStorage.setOrCreate('termMode', 'direct');
      AppStorage.setOrCreate('termToken', '');
      AppStorage.setOrCreate('termGwRes', '');
      AppStorage.setOrCreate('termGwPass', '');
    }
    // hm-int 集成：会话展示参数（名称/备注/颜色标签 → TerminalPage 会话抽屉显示）
    AppStorage.setOrCreate('termName', rec.name);
    AppStorage.setOrCreate('termNote', rec.note);
    AppStorage.setOrCreate('termColor', String(rec.colorIdx));
    // hm-int 集成：活跃会话参数栈登记（栈首=当前；TerminalPage onSwitchSession 简化语义数据源）
    addTermSession({
      id: rec.id,
      name: rec.name,
      note: rec.note,
      colorIdx: rec.colorIdx,
      host: rec.host,
      port: port,
      user: rec.user,
      pass: getSecure(this.ctx, `host.${rec.id}.pass`),
      authMode: rec.authMode,
      key64: key64,
      keyPass: getSecure(this.ctx, `host.${rec.id}.keypass`),
      fp: fp,
      mode: rec.gwMode === 'gateway' ? 'gateway' : 'direct',
      token: rec.gwMode === 'gateway' ? getSecure(this.ctx, 'gw.token') : '',
      gwRes: rec.gwMode === 'gateway' ? rec.gwResourceId : '',
      gwPass: rec.gwMode === 'gateway' ? getSecure(this.ctx, `host.${rec.id}.pass`) : ''
    });
    AppStorage.setOrCreate('termAuto', '1');
    if (rec.bootCmd.length > 0) {
      try {
        AppStorage.setOrCreate('termCmd64',
          new util.Base64Helper().encodeToStringSync(new util.TextEncoder().encodeInto(rec.bootCmd)));
      } catch (e) {
        AppStorage.setOrCreate('termCmd64', '');
      }
    } else {
      AppStorage.setOrCreate('termCmd64', '');
    }
    // 验收自动化通道清零，避免进程内残留误触发
    AppStorage.setOrCreate('termSftpAuto', '0');
    AppStorage.setOrCreate('termSftpUploadAuto', '0');
    this.showToast(t('mobile.hostList.connecting'));
    router.pushUrl({ url: 'pages/TerminalPage' }).catch((e: Error) => {
      hilog.error(0, TAG, 'router TerminalPage failed: %{public}s', e.message);
    });
  }

  private openSheet(h: HostRecord): void {
    this.sheetTargetId = h.id;
    this.sheetName = h.name;
    this.sheetOpen = true;
  }

  private sheetTarget(): HostRecord | null {
    return this.byId(this.sheetTargetId);
  }

  private doConnectSheet(): void {
    const h = this.sheetTarget();
    this.sheetOpen = false;
    if (h !== null) {
      this.connect(h);
    }
  }

  private doEditSheet(): void {
    const h = this.sheetTarget();
    this.sheetOpen = false;
    if (h !== null) {
      this.onEdit(h);
    }
  }

  private doCloneSheet(): void {
    const h = this.sheetTarget();
    this.sheetOpen = false;
    if (h !== null && this.ctx !== null) {
      if (cloneHost(this.ctx, h.id)) {
        this.showToast(tf('mobile.hostList.cloned', [`${h.name}·副本`]));
      }
    }
  }

  private doLocationSheet(): void {
    this.sheetOpen = false;
    this.showToast(t('mobile.hostList.locateLater'));
  }

  private askDelete(): void {
    this.delTargetId = this.sheetTargetId;
    this.delName = this.sheetName;
    this.sheetOpen = false;
    this.delOpen = true;
  }

  private doDelete(): void {
    this.delOpen = false;
    if (this.ctx !== null && this.delTargetId.length > 0) {
      deleteHost(this.ctx, this.delTargetId);
    }
    this.delTargetId = '';
  }

  private statusGlyph(h: HostRecord): string {
    return h.status >= 0 && h.status < STATUS_GLYPHS.length ? STATUS_GLYPHS[h.status] : '○';
  }

  private statusColor(h: HostRecord): string {
    if (h.status === 1) {
      return AppTheme.c('success');
    }
    if (h.status === 2) {
      return AppTheme.c('warning');
    }
    if (h.status === 3) {
      return AppTheme.c('danger');
    }
    return AppTheme.c('text-muted');
  }

  private latencyText(h: HostRecord): string {
    return h.latency >= 0 ? `${h.latency}ms` : t('mobile.hostList.latencyNA');
  }

  /* ---------- Builders ---------- */

  @Builder
  pill(label: string, key: string) {
    Text(label)
      .fontSize(13)
      .fontColor(this.curGroup === key ? '#FFFFFF' : AppTheme.c('text-secondary'))
      .backgroundColor(this.curGroup === key ? AppTheme.c('accent') : AppTheme.c('bg-secondary'))
      .padding({ left: 14, right: 14, top: 6, bottom: 6 })
      .borderRadius(AppTheme.n('pill-radius'))
      .constraintSize({ maxWidth: 260 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      .onClick(() => {
        this.curGroup = key;
      });
  }

  @Builder
  hostCard(h: HostRecord) {
    Row() {
      // 左侧 3vp 颜色标签条（六色盘）
      Column()
        .width(AppTheme.n('tag-bar-w'))
        .height('100%')
        .backgroundColor(AppTheme.tagColors()[((h.colorIdx % 6) + 6) % 6])
      Column({ space: 3 }) {
        EText({ content: h.name, fsize: 15, weight: FontWeight.Medium, color: AppTheme.c('text-primary') })
        EText({
          content: `${h.user}@${h.host}:${h.port}`,
          fsize: 12, color: AppTheme.c('text-secondary'), tabular: true
        })
        EText({
          content: h.note.length > 0 ? `${t('mobile.hostList.notePrefix')}${h.note}` : ' ',
          fsize: 11, color: AppTheme.c('text-muted')
        })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .margin({ left: 10 })
      // 右侧固定宽徽章区（§5.5：徽章固定宽，不与文本抢位）
      Column({ space: 3 }) {
        Text(this.statusGlyph(h))
          .fontSize(12)
          .fontColor(this.statusColor(h))
        Text(this.latencyText(h)).fontSize(11).fontColor(AppTheme.c('text-muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.End).fontFeature("'tnum' on")
      }
      .width(56)
      .alignItems(HorizontalAlign.End)
      .margin({ left: 8 })
    }
    .width('100%')
    .constraintSize({ minHeight: AppTheme.n('card-min-h') })
    .borderRadius(AppTheme.n('card-radius'))
    .backgroundColor(AppTheme.c('bg-elevated'))
    .clip(true)
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.connect(h);
    })
    .gesture(LongPressGesture({ repeat: false, duration: 450 })
      .onAction(() => {
        this.openSheet(h);
      }))
  }

  /** 长按动作面板行（≥48vp，图标列固定 24vp，§5.5 动作面板规则） */
  @Builder
  sheetRow(glyph: string, label: string, color: string, action: () => void) {
    Row({ space: 12 }) {
      Text(glyph).fontSize(16).width(24).textAlign(TextAlign.Center).fontColor(color)
      EText({ content: label, fsize: 15, color: color })
    }
    .width('100%')
    .height(48)
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      action();
    })
  }


  /** E6 扫码接力弹层：扫码（ScanKit）/ 粘贴 URI → 预览 → 保存并进入编辑
   *  F-38 情形①（弹层整层点不到）：本弹层**不得作为 Stack 子节点**——Stack 里后绘制的主列表
   *  Column（不透明 bg-primary + width/height 100%）会抢命中，实测点「粘贴解析」hilog 无行、
   *  点「取消」弹层不关闭。改挂 bindContentCover（同 TerminalPage 的 sftpSheet/paletteSheet
   *  已验证写法），内容由本 @Builder 承载，脱离 Stack 绘制/命中顺序约束。 */
  @Builder
  handoffDialogContent() {
    Column() {
      // 蒙层点击关闭只挂在 Blank 上（不放外层 Column 的 onClick）：
      // 否则卡片内任意点击都会冒泡到外层 → 「粘贴解析」刚触发就把弹层关掉。
      Blank()
        .onClick(() => { this.handoffOpen = false; })
      Column({ space: 8 }) {
        Row({ space: 6 }) {
          Text(t('mobile.handoff.title'))
            .fontSize(15).fontWeight(FontWeight.Bold).fontColor(AppTheme.c('text-primary'))
            .maxLines(1).layoutWeight(1)

          Row() {
            Text('✕')
              .fontSize(16).fontColor(AppTheme.c('text-secondary'))
              .height(40).textAlign(TextAlign.Center)
          }
          .width(40).height(40).justifyContent(FlexAlign.Center)
          .onClick(() => { this.handoffOpen = false; })
        }
        .width('100%').padding({ left: 16, right: 8, top: 8 })

        Text(t('mobile.handoff.hint'))
          .fontSize(12).fontColor(AppTheme.c('text-secondary'))
          .maxLines(2)
          .width('100%').padding({ left: 16, right: 16 })

        Row({ space: 8 }) {
          Row() {
            Text(t('mobile.handoff.scan')).fontSize(13).fontColor('#FFFFFF')
          }
          .layoutWeight(1).height(40).borderRadius(10)
          .backgroundColor(AppTheme.c('accent-strong'))
          .justifyContent(FlexAlign.Center)
          .onClick(() => { this.scanHandoff(); })

          Row() {
            Text(t('mobile.handoff.pasteParse')).fontSize(13).fontColor(AppTheme.c('text-primary'))
          }
          .layoutWeight(1).height(40).borderRadius(10)
          .backgroundColor(AppTheme.c('bg-elevated'))
          .justifyContent(FlexAlign.Center)
          .onClick(() => {
            this.applyHandoff(this.handoffText);
          })
        }
        .width('100%').padding({ left: 16, right: 16 })

        Row() {
          Row() {
            Text(t('mobile.handoff.clipPaste')).fontSize(13).fontColor(AppTheme.c('text-primary'))
          }
          .layoutWeight(1).height(40).borderRadius(10)
          .backgroundColor(AppTheme.c('bg-elevated'))
          .justifyContent(FlexAlign.Center)
          .onClick(() => { this.pasteClipHandoff(); })
        }
        .width('100%').padding({ left: 16, right: 16 })

        TextArea({ text: this.handoffText, placeholder: 'easyssh://handoff?host=…&port=…&user=…' })
          .height(84).fontSize(12)
          .backgroundColor(AppTheme.c('bg-primary')).fontColor(AppTheme.c('text-primary'))
          .onChange((v: string) => { this.handoffText = v; })
          .width('100%').padding({ left: 16, right: 16 })

        if (this.handoffHost.length > 0) {
          Text(`${this.handoffName}  ${this.handoffUser}@${this.handoffHost}:${this.handoffPort}`)
            .fontSize(13).fontColor(AppTheme.c('accent'))
            .maxLines(1)
            .width('100%').padding({ left: 16, right: 16 })
          if (this.handoffFp.length > 0) {
            Text(tf('mobile.handoff.fp', [this.handoffFp]))
              .fontSize(11).fontColor(AppTheme.c('text-secondary'))
              .maxLines(1)
              .width('100%').padding({ left: 16, right: 16 })
          }
        }
        if (this.handoffMsg.length > 0) {
          Text(this.handoffMsg)
            .fontSize(12).fontColor(this.handoffMsg.startsWith('✘') ? '#f87171' : '#34d399')
            .maxLines(2)
            .width('100%').padding({ left: 16, right: 16 })
        }

        Row({ space: 8 }) {
          Row() {
            Text(t('mobile.common.cancel')).fontSize(13).fontColor(AppTheme.c('text-secondary'))
          }
          .layoutWeight(1).height(42).borderRadius(10)
          .backgroundColor(AppTheme.c('bg-elevated'))
          .justifyContent(FlexAlign.Center)
          .onClick(() => { this.handoffOpen = false; })

          Row() {
            // P1-9：按钮承诺与实际行为对齐——saveHandoff 只落库并打开编辑页，不建立连接
            Text(t('mobile.handoff.saveEdit')).fontSize(13).fontColor('#FFFFFF')
          }
          .layoutWeight(1).height(42).borderRadius(10)
          .backgroundColor(AppTheme.c('accent-strong'))
          .justifyContent(FlexAlign.Center)
          .onClick(() => { this.saveHandoff(); })
        }
        .width('100%').padding({ left: 16, right: 16, bottom: 16 })
      }
      .width('92%')
      .backgroundColor(AppTheme.c('bg-elevated'))
      .borderRadius(14)
      .padding({ bottom: 8 })
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%').height('100%')
    .backgroundColor('rgba(2,6,23,0.6)')
  }

  build() {
    Stack() {
      Column() {
        // ---- 顶栏：标题 / 搜索 / 扫码接力（E6，弹层走 ⛶ 的 bindContentCover）/ 新建（§6.1） ----
        Row({ space: 8 }) {
          if (this.searchOpen) {
            TextInput({ text: this.query, placeholder: t('mobile.hostList.searchPh') })
              .onChange((v: string) => {
                this.query = v;
              })
              .height(36)
              .layoutWeight(1)
              .backgroundColor(AppTheme.c('bg-secondary'))
              .borderColor(AppTheme.c('bg-elevated'))
              .borderWidth(1)
              .borderRadius(AppTheme.n('btn-radius'))
              .fontColor(AppTheme.c('text-primary'))
              .placeholderColor(AppTheme.c('text-muted'))
            Row() {
              Text('✕')
                .fontSize(15)
                .height(36)
                .textAlign(TextAlign.Center)
                .fontColor(AppTheme.c('text-secondary'))
            }
            .width(32).height(36).justifyContent(FlexAlign.Center)
            .onClick(() => {
              this.searchOpen = false;
              this.query = '';
            })
          } else {
            Text(t('mobile.hostList.title'))
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(AppTheme.c('text-primary'))
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Row() {
              Text('🔍')
                .fontSize(17)
                .textAlign(TextAlign.Center)
            }
            .width(36).height(36).justifyContent(FlexAlign.Center)
            .onClick(() => {
              this.searchOpen = true;
            })
          }
          Row() {
            Text('⛶')
              .fontSize(17)
              .textAlign(TextAlign.Center)
              .fontColor(AppTheme.c('text-secondary'))
          }
          .width(34).height(36).justifyContent(FlexAlign.Center)
          .onClick(() => {
            this.handoffOpen = true;
            this.handoffMsg = '';
          })
          // F-38 情形①正解：接力弹层走系统内容弹层（bindContentCover），不再塞进 Stack 子节点。
          // $$ 双向绑定：弹层内「✕ / 取消」置 handoffOpen=false 即关闭。
          .bindContentCover($$this.handoffOpen, this.handoffDialogContent(),
            { modalTransition: ModalTransition.DEFAULT })
          Row() {
            Text('＋')
              .fontSize(22)
              .textAlign(TextAlign.Center)
              .fontColor(AppTheme.c('accent'))
          }
          .width(36).height(36).justifyContent(FlexAlign.Center)
          .onClick(() => {
            this.onEdit(newTemplate());
          })
        }
        .width('100%')
        .height(48)
        .padding({ left: 16, right: 12 })
        .alignItems(VerticalAlign.Center)

        // ---- 分组胶囊横滚条（内容撑开宽度，§5.5）----
        // it-s1 修复：Scroll 默认 align Center 导致胶囊组在宽屏居中，显式靠左 + 横向滚动
        Scroll() {
          Row({ space: 8 }) {
            this.pill(t('mobile.hostList.groupAll'), '')
            ForEach(this.groups(), (g: string) => {
              this.pill(g, g)
            }, (g: string) => g)
          }
          .padding({ left: 16, right: 16 })
          .constraintSize({ minWidth: '100%' })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .align(Alignment.Start)
        .width('100%')
        .margin({ top: 4 })

        // ---- 会话列表 / 空态 ----
        if (this.filtered().length === 0) {
          Column({ space: 8 }) {
            Text('🖥')
              .fontSize(42)
            EText({
              content: t('mobile.hostList.empty'),
              fsize: 15, color: AppTheme.c('text-secondary'), falign: TextAlign.Center
            })
            EText({
              content: t('mobile.hostList.emptyHint'),
              fsize: 12, color: AppTheme.c('text-muted'), falign: TextAlign.Center
            })
          }
          .width('100%')
          .margin({ top: 72 })
        } else {
          List({ space: 10 }) {
            ForEach(this.filtered(), (h: HostRecord) => {
              this.hostCard(h)
            }, (h: HostRecord) => h.id)
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          .scrollBar(BarState.Auto)
        }

        // ---- Toast ----
        if (this.toast.length > 0) {
          Text(this.toast).fontSize(12).fontColor(AppTheme.c('text-primary')).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
            .padding({ left: 16, right: 16, top: 8, bottom: 8 })
            .backgroundColor('#CC1E293B')
            .borderRadius(AppTheme.n('pill-radius'))
            .margin({ bottom: 12 })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(AppTheme.c('bg-primary'))

      // ---- 长按动作面板（§6.1：连接 · 克隆 · 编辑 · 归属地 · 删除） ----
      if (this.sheetOpen) {
        Column() {
          Blank()
            .onClick(() => {
              this.sheetOpen = false;
            })
          Column() {
            Text(this.sheetName).fontSize(13).fontColor(AppTheme.c('text-muted')).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).textAlign(TextAlign.Center)
              .padding({ top: 10, bottom: 4 })
            this.sheetRow('🔗', t('mobile.hostList.actConnect'), AppTheme.c('accent'), (): void => {
              this.doConnectSheet()
            })
            this.sheetRow('📄', t('mobile.hostList.actClone'), AppTheme.c('text-primary'), (): void => {
              this.doCloneSheet()
            })
            this.sheetRow('✏️', t('mobile.hostList.actEdit'), AppTheme.c('text-primary'), (): void => {
              this.doEditSheet()
            })
            this.sheetRow('🌍', t('mobile.hostList.actLocation'), AppTheme.c('info'), (): void => {
              this.doLocationSheet()
            })
            this.sheetRow('🗑', t('mobile.hostList.actDelete'), AppTheme.c('danger'), (): void => {
              this.askDelete()
            })
          }
          .width('94%')
          .padding({ top: 4, bottom: 8 })
          .margin({ bottom: 16 })
          .borderRadius(AppTheme.n('card-radius'))
          .backgroundColor(AppTheme.c('bg-elevated'))
          .onClick(() => {
            // 面板本体吸收点击，避免误触下层
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .justifyContent(FlexAlign.End)
      }

      // ---- 删除红字二次确认（§3 设计原则 4） ----
      if (this.delOpen) {
        Column() {
          Blank()
            .onClick(() => {
              this.delOpen = false;
            })
          Column({ space: 12 }) {
            Text(t('mobile.hostList.delTitle'))
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor(AppTheme.c('text-primary'))
            Text(tf('mobile.hostList.delBody', [this.delName]))
              .fontSize(13)
              .fontColor(AppTheme.c('text-secondary'))
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Row({ space: 10 }) {
              Button(t('mobile.common.cancel'))
                .fontSize(15)
                .height(AppTheme.n('target-min'))
                .layoutWeight(1)
                .backgroundColor(AppTheme.c('bg-secondary'))
                .fontColor(AppTheme.c('text-primary'))
                .onClick(() => {
                  this.delOpen = false;
                })
              Button(t('mobile.hostList.delConfirm'))
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .height(AppTheme.n('target-min'))
                .layoutWeight(1)
                .backgroundColor(AppTheme.c('danger'))
                .fontColor('#FFFFFF')
                .onClick(() => {
                  this.doDelete();
                })
            }
            .width('100%')
            .margin({ top: 4 })
          }
          .width('86%')
          .padding(16)
          .borderRadius(AppTheme.n('card-radius'))
          .backgroundColor(AppTheme.c('bg-elevated'))
          .onClick(() => {
          })
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .justifyContent(FlexAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
  }
}
