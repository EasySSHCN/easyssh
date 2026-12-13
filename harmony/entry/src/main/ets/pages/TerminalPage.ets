/* EasySSH H2 · SSH 终端页（直连 russh / 2.3 网关模式 loopback 隧道双模）。
 *
 * 启动路由：hdc shell aa start -a EntryAbility -b cn.easyssh.app
 *   --ps term 1 [--ps termMode gateway|direct] [--ps termHost h --ps termPort p
 *               --ps termUser u --ps termPass pwd --ps termAuto 1 --ps termCmd64 <base64>
 *               --ps termAuth password|key|ppk --ps termKey64 <base64 私钥/PPK 文本>
 *               --ps termKeyPass p --ps termFp SHA256:xxxx]
 *
 * 数据面：
 * - 直连：xterm onData → nterm.sendB64 → SshSession.write()；SshSession.shell() TSFN
 *   "d:<base64>"/"s:<状态>" → ArkTS 16ms 合帧 → __ntermPush → xterm.write(Uint8Array)。
 * - 网关（2.3）：sshConnectViaGateway(gwBase, longToken, resourceId, sshUser, sshPass, timeout, sshKey)
 *   Rust 内部完成 登录换 600s JWT → WSS /tunnel/<rid> → 本地 127.0.0.1:<ephemeral> 双向泵，
 *   返回 {localPort}；随后 russh sshConnect("127.0.0.1", localPort, ...) →
 *   同一 shell/TSFN/xterm 链路。ArkTS 不承担任何网关网络职责。
 * - 2.1 token 生命周期：GW_AUTH_DENIED → 立即停止重试 + 红字 + 置 gw.tokenInvalid 引导卡；
 *   GW_UNREACHABLE/TIMEOUT/BACKEND/TLS → 有限重试 3 次（1s/2s/4s 退避）后停止并提示。
 *
 * H3 三项加固（known_hosts / 私钥认证 / 断线重连）：
 * - known_hosts：连接前读 preferences kh.<host:port>（网关 kh.gw.<resourceId>）作为期望指纹；
 *   留空=首次连接信任并经 sshLastHostFingerprint() 采集落盘；指纹不符 → native 抛
 *   HOST_KEY_MISMATCH → 红字 MITM 警示（不重连）。
 * - 认证：口令/私钥/PPK 三选（authMode）；私钥/PPK 文本经 termKey64 或粘贴框传入
 *   sshConnect(privateKeyText)，OpenSSH PEM 与 PPK v2/v3 由 native 自动识别。
 * - 断线重连：运行中断线（s:closed 非手动）→ 退避 1/2/4/8/16s（上限 30s）最多 5 次自动重连，
 *   凭据/指纹内存重用；重连成功 xterm 写「已重连（第 n 次）」（缓冲不清空）；手动断开不重连。
 */

import bridgeMod from 'libeasyssh_napi.so';
import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { mediaquery, display, router } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { t, tf, getLang } from '../common/i18n';
import { SftpSessionHub, SshSessionApi as HubSshSessionApi } from './SftpBrowse';
import { TransferHub, XferTask, XferState } from './TransferQueue';
import { bindXferContext } from '../common/xfer-notify';
import { UiLangProxy } from '../common/ui-lang';
import {
  TermSessionInfo, TermConnState, QuickCmd, TermSkin,
  TERM_SKINS, skinByKey, FONT_MIN, FONT_MAX, FONT_DEFAULT
} from './terminal/TermTypes';
import { ExtraKeysBar } from './terminal/ExtraKeys';
import { SessionDrawer } from './terminal/SessionDrawer';
import { QuickChips } from './terminal/QuickChips';
import { TermInputBar } from './terminal/InputBar';
import { TermFindBar } from './terminal/FindBar';

const TAG: string = 'easyssh-h2term';
const CONNECT_TIMEOUT_MS: number = 15000;
const GW_STAGE_TIMEOUT_MS: number = 20000;
const INJECT_DELAY_MS: number = 3000;   // shell 就绪后等 MOTD/提示符稳定再注入命令
const GW_MAX_ATTEMPTS: number = 3;
const PREF_NAME: string = 'gateway_cfg';
// H3 断线重连：指数退避 1/2/4/8/16s…上限 30s，最多 5 次
const RECONNECT_MAX_ATTEMPTS: number = 5;
const RECONNECT_BACKOFF_CAP_MS: number = 30000;

/* ============================================================
 * §6.3 终端页 UI 层（数据面零改动）：
 * - WebView hook：rawfile/nterm/index.html 的 term 实例闭包在 IIFE 内，无法直接引用；
 *   经 javaScriptOnDocumentStart（文档脚本执行前注入）包装全局 Terminal 构造函数，
 *   把实例挂到 window.__ntermTerm，供字号/皮肤/清屏/选区/导出/查找等 UI 操作使用。
 *   hook 未就位时所有注入函数自动 no-op（数据面不受影响）。
 * - MOBILE_TERM_DICT：mobile.term.* 词典（TerminalPage.ets 内导出，不依赖 common/i18n.ets 改动，
 *   按 hm worker 约定）；mt() = 当前语言命中 → zh 回落 → t() 回落。
 * ============================================================ */

/** 文档脚本执行前注入的 Terminal 构造 hook（挂在 window.__ntermTerm） */
const NTERM_HOOK_JS: string = `(function () {
  if (window.__ntermHooked) { return; }
  window.__ntermHooked = true;
  window.__ntermTerm = null;
  var tries = 0;
  var timer = setInterval(function () {
    tries++;
    if (window.__ntermTerm !== null && window.__ntermTerm !== undefined) { clearInterval(timer); return; }
    if (tries > 3000) { clearInterval(timer); return; }
    var T = window.Terminal;
    if (!T) { return; }
    clearInterval(timer);
    var Wrapped = function () {
      var args = Array.prototype.slice.call(arguments);
      var inst = new (Function.prototype.bind.apply(T, [null].concat(args)))();
      window.__ntermTerm = inst;
      return inst;
    };
    Wrapped.prototype = T.prototype;
    try { window.Terminal = Wrapped; } catch (err) { }
  }, 5);
})();`;

type MobileTermDictTable = Record<string, string>;

/** mobile.term.* 四语词典（zh/tw/en/ko 四段全量；mt() 回落链 当前段 → zh → t()；符号键/皮肤英文名不译） */
export const MOBILE_TERM_DICT: Record<string, MobileTermDictTable> = {
  'zh': {
    'mobile.term.title': '终端',
    'mobile.term.menu.disconnect': '断开',
    'mobile.term.menu.reconnect': '重连',
    'mobile.term.menu.copyMode': '复制模式',
    'mobile.term.menu.clear': '清屏',
    'mobile.term.menu.font': '字号',
    'mobile.term.menu.skin': '皮肤',
    'mobile.term.menu.sftp': 'SFTP 文件',
    'mobile.term.menu.export': '导出输出',
    'mobile.term.menu.inputMode': '输入框模式',
    'mobile.term.copy.copySel': '复制所选',
    'mobile.term.copy.exit': '退出复制',
    'mobile.term.copy.empty': '未选中文本',
    'mobile.term.copy.done': '已复制所选文本',
    'mobile.term.find.placeholder': '查找…',
    'mobile.term.input.placeholder': '在此输入命令…',
    'mobile.term.input.send': '发送',
    'mobile.term.chips.title': '快捷命令',
    'mobile.term.chips.manage': '管理快捷命令',
    'mobile.term.chips.add': '新增',
    'mobile.term.chips.labelPh': '名称',
    'mobile.term.chips.cmdPh': '命令',
    'mobile.term.chips.empty': '暂无快捷命令，点「新增」添加',
    'mobile.term.chips.save': '完成',
    'mobile.term.skin.title': '终端皮肤',
    'mobile.term.skin.dracula': 'Dracula',
    'mobile.term.skin.black': '纯黑',
    'mobile.term.skin.solarized': 'Solarized',
    'mobile.term.skin.light': '浅色',
    'mobile.term.skin.matrix': 'Matrix',
    'mobile.term.font.title': '终端字号',
    'mobile.term.font.reset': '默认',
    'mobile.term.drawer.newConn': '新建连接',
    'mobile.term.reconnect.cancel': '取消',
    'mobile.term.broadcast.on': '广播模式已开启',
    'mobile.term.broadcast.off': '广播模式已关闭',
    'mobile.term.broadcast.hint': '单会话：广播模式需多个活跃会话',
    'mobile.term.export.ok': '已导出：{0}',
    'mobile.term.export.empty': '终端为空，无输出可导出',
    'mobile.term.sftp.needConn': '请先连接会话',
    'mobile.term.chip1.label': '负载',
    'mobile.term.chip1.cmd': 'uptime',
    'mobile.term.chip2.label': '磁盘',
    'mobile.term.chip2.cmd': 'df -h',
    'mobile.term.chip3.label': '内存',
    'mobile.term.chip3.cmd': 'free -m',
    'mobile.term.chip4.label': '端口',
    'mobile.term.chip4.cmd': 'ss -tlnp',
    'mobile.term.chip5.label': '日志',
    'mobile.term.chip5.cmd': 'tail -n 50 /var/log/syslog'
  },
  'en': {
    'mobile.term.title': 'Terminal',
    'mobile.term.menu.disconnect': 'Disconnect',
    'mobile.term.menu.reconnect': 'Reconnect',
    'mobile.term.menu.copyMode': 'Copy mode',
    'mobile.term.menu.clear': 'Clear screen',
    'mobile.term.menu.font': 'Font size',
    'mobile.term.menu.skin': 'Skin',
    'mobile.term.menu.sftp': 'SFTP files',
    'mobile.term.menu.export': 'Export output',
    'mobile.term.menu.inputMode': 'Input box mode',
    'mobile.term.copy.copySel': 'Copy selection',
    'mobile.term.copy.exit': 'Exit copy mode',
    'mobile.term.copy.empty': 'No text selected',
    'mobile.term.copy.done': 'Selection copied',
    'mobile.term.find.placeholder': 'Find…',
    'mobile.term.input.placeholder': 'Type a command…',
    'mobile.term.input.send': 'Send',
    'mobile.term.chips.title': 'Quick commands',
    'mobile.term.chips.manage': 'Manage quick commands',
    'mobile.term.chips.add': 'Add',
    'mobile.term.chips.labelPh': 'Label',
    'mobile.term.chips.cmdPh': 'Command',
    'mobile.term.chips.empty': 'No quick commands yet — tap "Add"',
    'mobile.term.chips.save': 'Done',
    'mobile.term.skin.title': 'Terminal skin',
    'mobile.term.skin.dracula': 'Dracula',
    'mobile.term.skin.black': 'Pure black',
    'mobile.term.skin.solarized': 'Solarized',
    'mobile.term.skin.light': 'Light',
    'mobile.term.skin.matrix': 'Matrix',
    'mobile.term.font.title': 'Terminal font size',
    'mobile.term.font.reset': 'Default',
    'mobile.term.drawer.newConn': 'New connection',
    'mobile.term.reconnect.cancel': 'Cancel',
    'mobile.term.broadcast.on': 'Broadcast mode on',
    'mobile.term.broadcast.off': 'Broadcast mode off',
    'mobile.term.broadcast.hint': 'Single session: broadcast needs multiple active sessions',
    'mobile.term.export.ok': 'Exported: {0}',
    'mobile.term.export.empty': 'Terminal is empty, nothing to export',
    'mobile.term.sftp.needConn': 'Connect a session first',
    'mobile.term.chip1.label': 'Load',
    'mobile.term.chip1.cmd': 'uptime',
    'mobile.term.chip2.label': 'Disk',
    'mobile.term.chip2.cmd': 'df -h',
    'mobile.term.chip3.label': 'Memory',
    'mobile.term.chip3.cmd': 'free -m',
    'mobile.term.chip4.label': 'Ports',
    'mobile.term.chip4.cmd': 'ss -tlnp',
    'mobile.term.chip5.label': 'Logs',
    'mobile.term.chip5.cmd': 'tail -n 50 /var/log/syslog'
  },
  'ko': {
    'mobile.term.title': '터미널',
    'mobile.term.menu.disconnect': '연결 끊기',
    'mobile.term.menu.reconnect': '재연결',
    'mobile.term.menu.copyMode': '복사 모드',
    'mobile.term.menu.clear': '화면 지우기',
    'mobile.term.menu.font': '글자 크기',
    'mobile.term.menu.skin': '스킨',
    'mobile.term.menu.sftp': 'SFTP 파일',
    'mobile.term.menu.export': '출력 내보내기',
    'mobile.term.menu.inputMode': '입력창 모드',
    'mobile.term.copy.copySel': '선택 영역 복사',
    'mobile.term.copy.exit': '복사 모드 종료',
    'mobile.term.copy.empty': '선택된 텍스트 없음',
    'mobile.term.copy.done': '선택 영역 복사됨',
    'mobile.term.find.placeholder': '찾기…',
    'mobile.term.input.placeholder': '명령어 입력…',
    'mobile.term.input.send': '전송',
    'mobile.term.chips.title': '빠른 명령',
    'mobile.term.chips.manage': '빠른 명령 관리',
    'mobile.term.chips.add': '추가',
    'mobile.term.chips.labelPh': '이름',
    'mobile.term.chips.cmdPh': '명령어',
    'mobile.term.chips.empty': '빠른 명령이 없습니다 — 「추가」를 누르세요',
    'mobile.term.chips.save': '완료',
    'mobile.term.skin.title': '터미널 스킨',
    'mobile.term.skin.dracula': 'Dracula',
    'mobile.term.skin.black': '순흑',
    'mobile.term.skin.solarized': 'Solarized',
    'mobile.term.skin.light': '라이트',
    'mobile.term.skin.matrix': 'Matrix',
    'mobile.term.font.title': '터미널 글자 크기',
    'mobile.term.font.reset': '기본',
    'mobile.term.drawer.newConn': '새 연결',
    'mobile.term.reconnect.cancel': '취소',
    'mobile.term.broadcast.on': '브로드캐스트 모드 켜짐',
    'mobile.term.broadcast.off': '브로드캐스트 모드 꺼짐',
    'mobile.term.broadcast.hint': '단일 세션: 브로드캐스트는 여러 활성 세션이 필요합니다',
    'mobile.term.export.ok': '내보냄: {0}',
    'mobile.term.export.empty': '터미널이 비어 있어 내보낼 출력이 없습니다',
    'mobile.term.sftp.needConn': '먼저 세션에 연결하세요',
    'mobile.term.chip1.label': '부하',
    'mobile.term.chip1.cmd': 'uptime',
    'mobile.term.chip2.label': '디스크',
    'mobile.term.chip2.cmd': 'df -h',
    'mobile.term.chip3.label': '메모리',
    'mobile.term.chip3.cmd': 'free -m',
    'mobile.term.chip4.label': '포트',
    'mobile.term.chip4.cmd': 'ss -tlnp',
    'mobile.term.chip5.label': '로그',
    'mobile.term.chip5.cmd': 'tail -n 50 /var/log/syslog'
  },
  /* tw 段（i18n-quad 真繁体；getLang() 返回 'tw' 时 mt() 直接命中本段） */
  'tw': {
    'mobile.term.title': '終端',
    'mobile.term.menu.disconnect': '中斷連線',
    'mobile.term.menu.reconnect': '重新連線',
    'mobile.term.menu.copyMode': '複製模式',
    'mobile.term.menu.clear': '清屏',
    'mobile.term.menu.font': '字號',
    'mobile.term.menu.skin': '外觀主題',
    'mobile.term.menu.sftp': 'SFTP 檔案',
    'mobile.term.menu.export': '匯出輸出',
    'mobile.term.menu.inputMode': '輸入框模式',
    'mobile.term.copy.copySel': '複製所選',
    'mobile.term.copy.exit': '結束複製',
    'mobile.term.copy.empty': '未選取文字',
    'mobile.term.copy.done': '已複製所選文字',
    'mobile.term.find.placeholder': '尋找…',
    'mobile.term.input.placeholder': '在此輸入命令…',
    'mobile.term.input.send': '傳送',
    'mobile.term.chips.title': '快捷命令',
    'mobile.term.chips.manage': '管理快捷命令',
    'mobile.term.chips.add': '新增',
    'mobile.term.chips.labelPh': '名稱',
    'mobile.term.chips.cmdPh': '命令',
    'mobile.term.chips.empty': '暫無快捷命令，點「新增」添加',
    'mobile.term.chips.save': '完成',
    'mobile.term.skin.title': '終端外觀主題',
    'mobile.term.skin.dracula': 'Dracula',
    'mobile.term.skin.black': '純黑',
    'mobile.term.skin.solarized': 'Solarized',
    'mobile.term.skin.light': '淺色',
    'mobile.term.skin.matrix': 'Matrix',
    'mobile.term.font.title': '終端字號',
    'mobile.term.font.reset': '預設',
    'mobile.term.drawer.newConn': '新增連線',
    'mobile.term.reconnect.cancel': '取消',
    'mobile.term.broadcast.on': '廣播模式已開啟',
    'mobile.term.broadcast.off': '廣播模式已關閉',
    'mobile.term.broadcast.hint': '單一會話：廣播模式需多個活躍會話',
    'mobile.term.export.ok': '已匯出：{0}',
    'mobile.term.export.empty': '終端為空，無輸出可匯出',
    'mobile.term.sftp.needConn': '請先連線會話',
    'mobile.term.chip1.label': '負載',
    'mobile.term.chip1.cmd': 'uptime',
    'mobile.term.chip2.label': '磁碟',
    'mobile.term.chip2.cmd': 'df -h',
    'mobile.term.chip3.label': '記憶體',
    'mobile.term.chip3.cmd': 'free -m',
    'mobile.term.chip4.label': '連接埠',
    'mobile.term.chip4.cmd': 'ss -tlnp',
    'mobile.term.chip5.label': '日誌',
    'mobile.term.chip5.cmd': 'tail -n 50 /var/log/syslog'
  }
};

/** mobile.term.* 查词：当前语言 → zh 回落 → 通用 t() 回落 */
export function mt(key: string): string {
  const lang = getLang();
  const tbl: MobileTermDictTable | undefined = MOBILE_TERM_DICT[lang];
  if (tbl !== undefined && tbl[key] !== undefined) {
    return tbl[key];
  }
  const zh: MobileTermDictTable | undefined = MOBILE_TERM_DICT['zh'];
  if (zh !== undefined && zh[key] !== undefined) {
    return zh[key];
  }
  return t(key);
}

/** SshSession 本地类型面（.so d.ts 的类在 ArkTS 检查器下视为 any，需显式接口） */
interface SshSessionApi {
  shell(cols: number | undefined, rows: number | undefined,
    onData: (err: Error | null, msg: string) => void): void;
  write(data: string): void;
  resize(cols: number, rows: number): void;
  disconnect(reason: string | undefined): void;
}

/** GatewayTunnel 本地类型面 */
interface GatewayTunnelApi {
  localPort: number;
  status: string;
}

/* ============================================================
 * hm-int 集成：AppStorage 活跃会话参数栈（会话抽屉驱动，简化语义）
 * - 栈元素 = HostList 连接过的主机完整连接参数（含网关参数）；
 * - HostList.connect 经 addTermSession 登记（同 id 幂等置顶，栈首=当前会话）；
 * - onSwitchSession 简化语义 = 断开当前 → 按目标参数重连（单 TerminalPage
 *   实例承载"当前会话"，非真正多活并存）；
 * - onCreateSession = 广播 nav.tab=0 + router.back 跳回主机列表（Index 切 Tab）。
 * ============================================================ */

export interface TermSessionParam {
  id: string;        // = HostRecord.id
  name: string;
  note: string;
  colorIdx: number;
  host: string;
  port: number;
  user: string;
  pass: string;
  authMode: string;  // password | key | ppk
  key64: string;     // 私钥/PPK 文本 base64（与 termKey64 通道一致）
  keyPass: string;
  fp: string;        // known_hosts 期望指纹（可空）
  mode: string;      // direct | gateway
  token: string;     // 网关长期 token（gateway 模式）
  gwRes: string;     // 网关资源 ID（逐主机，可空=全局）
  gwPass: string;    // 网关 SSH 密码（可空=用主机密码）
}

const TERM_SESSIONS_KEY: string = 'term.sessions';
const TERM_SESSION_IDX_KEY: string = 'term.sessionIdx';

/** 读会话栈（AppStorage JSON；缺省/损坏回退空栈） */
export function getTermSessions(): TermSessionParam[] {
  const raw = AppStorage.get<string>(TERM_SESSIONS_KEY);
  if (raw === undefined || raw.length === 0) {
    return [];
  }
  try {
    const arr = JSON.parse(raw) as TermSessionParam[];
    return Array.isArray(arr) ? arr : [];
  } catch (e) {
    return [];
  }
}

/** 写会话栈（截断上限 20 条，防 AppStorage 膨胀） */
function setTermSessions(list: TermSessionParam[]): void {
  AppStorage.setOrCreate(TERM_SESSIONS_KEY, JSON.stringify(list));
}

/** HostList 连接时登记：同 id 幂等覆盖并置顶（栈首=最近连接=当前会话），currentIndex=0 */
export function addTermSession(p: TermSessionParam): void {
  const list = getTermSessions().filter((x: TermSessionParam) => x.id !== p.id);
  list.unshift(p);
  setTermSessions(list.slice(0, 20));
  AppStorage.setOrCreate(TERM_SESSION_IDX_KEY, 0);
}

/** E4 SFTP 目录条目（Rust sftpLs JSON 数组元素） */
interface SftpItem {
  name: string;
  isDir: boolean;
  size: number;
  mtime: number;
}

/** T1 本地上传候选（filesDir/sftp 目录下的文件） */
interface SftpLocalItem {
  name: string;
  size: number;
}

/** §6.7 命令面板条目：id 稳定（过滤/执行键），label 为当前语言文案，hint 为快捷键/图标提示 */
interface PaletteCmd {
  id: string;
  label: string;
  hint: string;
}

function gwSleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: (v: void) => void) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

/** H2 终端桥：持有 SshSession，泵送 xterm ↔ russh 双向字节流（直连与网关双模）。 */
class NTermBridge {
  private controller: webview.WebviewController;
  private b64: util.Base64Helper = new util.Base64Helper();
  private decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
  private session: SshSessionApi | null = null;
  private mode: string = 'direct';
  // 直连目标
  private host: string = '';
  private port: number = 22;
  private user: string = '';
  private pass: string = '';
  // H3 认证（口令/私钥/PPK 三选；直连网关共用）
  private authMode: string = 'password'; // password | key | ppk
  private keyText: string = '';          // OpenSSH PEM 或 PPK 文本（native 自动识别）
  private keyPass: string = '';          // 私钥 passphrase（可选）
  private fingerprint: string = '';      // known_hosts 期望指纹（空=首次采集）
  private khPrefKey: string = '';        // preferences 键：kh.<host:port> / kh.gw.<resourceId>
  // 网关模式（2.3）
  private gwBase: string = '';
  private gwToken: string = '';
  private gwResource: string = '';
  private gwUser: string = '';
  private gwPass: string = '';
  private cols: number = 80;
  private rows: number = 24;
  private cmd64: string = '';
  private cmdSent: boolean = false;
  private pending: string[] = [];
  private flushTimer: number = -1;
  // H3 断线重连状态
  private manualClosed: boolean = false;      // 用户点断开 → 不自动重连
  private reconnectAttempt: number = 0;       // 0=非重连路径
  private reconnecting: boolean = false;      // 防重入
  onEvent: ((kind: string, msg: string) => void) | null = null;
  // §6.3 UI 层回传通道（查找计数 / 复制文本 / 导出文本；javaScriptProxy methodList 暴露）
  onUiEvent: ((kind: string, msg: string) => void) | null = null;
  // E4 SFTP：UIAbility 上下文（下载落盘 filesDir）
  private ctx: common.UIAbilityContext | null = null;

  constructor(controller: webview.WebviewController) {
    this.controller = controller;
  }

  setContext(ctx: common.UIAbilityContext): void {
    this.ctx = ctx;
  }

  setTarget(host: string, port: number, user: string, pass: string, cmd64: string): void {
    this.host = host;
    this.port = port;
    this.user = user;
    this.pass = pass;
    this.cmd64 = cmd64;
  }

  setAuth(authMode: string, keyText: string, keyPass: string): void {
    this.authMode = authMode;
    this.keyText = keyText;
    this.keyPass = keyPass;
  }

  setGateway(gwBase: string, gwToken: string, gwResource: string,
    gwUser: string, gwPass: string): void {
    this.gwBase = gwBase.trim();
    this.gwToken = gwToken.trim();
    this.gwResource = gwResource.trim();
    this.gwUser = gwUser.trim();
    this.gwPass = gwPass;
  }

  setMode(mode: string): void {
    this.mode = mode;
  }

  /** H3 known_hosts：连接前的期望指纹（preferences 已存 / 手动输入），并记录偏好键 */
  prepareKnownHosts(manualFp: string, prefs: preferences.Preferences): void {
    if (this.mode === 'gateway') {
      this.khPrefKey = `kh.gw.${this.gwResource}`;
    } else {
      this.khPrefKey = `kh.${this.host}:${this.port}`;
    }
    const manual = manualFp.trim();
    if (manual.length > 0) {
      this.fingerprint = manual; // 手动输入优先（验收：篡改一位即拒连）
      return;
    }
    try {
      const saved = prefs.getSync(this.khPrefKey, '') as string;
      this.fingerprint = saved;
    } catch (e) {
      this.fingerprint = '';
    }
  }

  /** H3 首次连接成功后采集指纹落盘（known_hosts 首次信任），返回提示文案或 '' */
  captureFingerprint(prefs: preferences.Preferences): string {
    if (this.fingerprint.length > 0 || this.khPrefKey.length === 0) {
      return '';
    }
    try {
      const fp: string | null = bridgeMod.sshLastHostFingerprint();
      if (fp !== null && fp !== undefined && fp.length > 0) {
        prefs.putSync(this.khPrefKey, fp);
        prefs.flush();
        this.fingerprint = fp;
        return fp;
      }
    } catch (e) {
      hilog.warn(0, TAG, 'capture fingerprint failed: %{public}s', (e as Error).message);
    }
    return '';
  }

  /* ---------- 页面可调用（javaScriptProxy methodList） ---------- */

  connect(): string {
    if (this.session !== null) {
      return 'already';
    }
    this.manualClosed = false;
    this.reconnectAttempt = 0;
    this.reconnecting = false;
    if (this.mode === 'gateway') {
      if (this.gwBase.length === 0 || this.gwToken.length === 0 || this.gwResource.length === 0) {
        this.notifyPage('error', t('gw.cfgMissing'));
        return 'no-target';
      }
      this.cmdSent = false;
      this.notifyPage('connecting', tf('gw.tunnelConnecting', [this.gwResource]));
      this.establish();
      return 'started';
    }
    if (this.host.length === 0) {
      this.notifyPage('error', t('term.hostEmpty'));
      return 'no-target';
    }
    this.cmdSent = false;
    this.notifyPage('connecting', `${this.host}:${this.port}`);
    this.establish();
    return 'started';
  }

  disconnect(): string {
    const s = this.session;
    this.manualClosed = true; // 用户意图优先：运行中断线自动重连不再触发
    SftpSessionHub.clear(); // hm-int 集成：手动断开，清传输 Tab 共享句柄
    if (s === null) {
      return 'not-open';
    }
    this.session = null;
    try {
      s.disconnect('user');
    } catch (e) {
      hilog.error(0, TAG, 'disconnect threw: %{public}s', (e as Error).message);
    }
    this.notifyPage('closed', t('common.manualClosed'));
    return 'ok';
  }

  sendB64(data: string): string {
    const s = this.session;
    if (s === null) {
      return 'not-open';
    }
    if (data.length === 0) {
      return 'empty';
    }
    try {
      const u8 = this.b64.decodeSync(data);
      const text = this.decoder.decodeWithStream(u8);
      s.write(text);
      return 'ok';
    } catch (e) {
      return 'send-fail';
    }
  }

  size(cols: number, rows: number): string {
    if (cols < 2 || rows < 2) {
      return 'bad-size';
    }
    this.cols = cols;
    this.rows = rows;
    const s = this.session;
    if (s !== null) {
      try {
        s.resize(cols, rows);
      } catch (e) {
        hilog.warn(0, TAG, 'resize failed: %{public}s', (e as Error).message);
      }
    }
    return 'ok';
  }

  ping(): string {
    return 'pong';
  }

  /* ---------- §6.3 UI 层（纯新增，不改数据面已有方法） ---------- */

  /** 手动取消自动重连（顶栏黄条「取消」）：置 manualClosed → 退避循环自然短路退出 */
  cancelReconnect(): string {
    if (this.reconnectAttempt === 0 && !this.reconnecting) {
      return 'idle';
    }
    this.manualClosed = true;
    this.fire('closed', t('common.manualClosed'));
    return 'ok';
  }

  /** 查找结果回传（注入 JS 经 window.nterm.noteSearchResult 调用），"total|current" */
  noteSearchResult(total: string, current: string): string {
    if (this.onUiEvent !== null) {
      this.onUiEvent('search', `${total}|${current}`);
    }
    return 'ok';
  }

  /** xterm 选区文本回传（复制模式「复制所选」） */
  noteCopiedText(text: string): string {
    if (this.onUiEvent !== null) {
      this.onUiEvent('copied', text);
    }
    return 'ok';
  }

  /** 终端缓冲全量文本回传（溢出菜单「导出输出」） */
  noteExportText(text: string): string {
    if (this.onUiEvent !== null) {
      this.onUiEvent('export', text);
    }
    return 'ok';
  }

  /* ---------- E4 SFTP（连接成功后 UI 面板调用；走同一 SshSession 开独立 sftp 子系统通道） ---------- */

  /** 列远端目录：返回 JSON 文本（数组成功 / {error} 失败），不抛异常便于 UI 直接渲染 */
  async sftpLs(path: string): Promise<string> {
    const s = this.session;
    if (s === null) {
      return JSON.stringify({ error: t('sftp.notOpen') });
    }
    try {
      const raw: string = await bridgeMod.sftpLs(s, path.trim());
      return typeof raw === 'string' ? raw : JSON.stringify(raw);
    } catch (e) {
      return JSON.stringify({ error: (e as Error).message });
    }
  }

  /** 下载远端文件到 <filesDir>/sftp/<name>；返回 "OK|本地路径|字节数" 或 "ERR|原因" */
  async sftpDownload(remote: string): Promise<string> {
    const s = this.session;
    if (s === null) {
      return `ERR|${t('sftp.notOpen')}`;
    }
    const ctx = this.ctx;
    if (ctx === null) {
      return 'ERR|no context';
    }
    const name = remote.split('/').filter((x: string) => x.length > 0).pop() ?? 'file';
    const dir = `${ctx.filesDir}/sftp`;
    try {
      fileIo.mkdirSync(dir, true);
    } catch (e) {
      // 已存在时忽略
    }
    const local = `${dir}/${name}`;
    try {
      // F-22 修复：改走 TransferHub（8GiB 上限 + .part 断点续传 + 真实进度 + 队列暂停/继续）
      // 6.4.6（P1-6）：后台长时任务已收敛到 TransferHub.pump()（真正开跑时申请），
      // 上下文在 aboutToAppear 绑定一次——调用点不再各自 bind/start，避免漏路径。
      const id: number = TransferHub.enqueue('down', name, remote.trim(), local, 0, s);
      // 失败可见（F-33）：入队被拒（id<=0）时旧代码照样返回 OK → 面板显示「下载完成」但队列里没有任务，
      // 是典型静默失效；此处改为显式失败并落日志。
      if (id <= 0) {
        hilog.error(0, TAG, 'sftp dl enqueue rejected id=%{public}d %{public}s', id, remote.trim());
        return `ERR|${mt('mobile.term.err.enqueue')}`;
      }
      hilog.info(0, TAG, 'sftp dl enqueue id=%{public}d %{public}s', id, remote.trim());
      return `OK|${local}|0`;
    } catch (e) {
      const msg: string = (e as Error).message;
      hilog.error(0, TAG, 'sftp dl enqueue throw: %{public}s', msg);
      return `ERR|${tf('mobile.term.err.enqueueEx', [msg])}`;
    }
  }

  /** T1 上传本地 <filesDir>/sftp/<localName> 到远端 remoteFullPath（可指定远端名）；
   *  返回 "OK|远端路径|字节数" 或 "ERR|原因"（Rust 侧 16MB 上限+分块写入） */
  async sftpUpload(localName: string, remoteFullPath: string): Promise<string> {
    const s = this.session;
    if (s === null) {
      return `ERR|${t('sftp.notOpen')}`;
    }
    const ctx = this.ctx;
    if (ctx === null) {
      return 'ERR|no context';
    }
    const local = `${ctx.filesDir}/sftp/${localName}`;
    try {
            // F-22 同源修复：上传也改走 TransferHub（8GiB + 远端续写 + 队列暂停/继续）
      const nm: string = remoteFullPath.split('/').filter((x: string) => x.length > 0).pop() ?? 'file';
      const id: number = TransferHub.enqueue('up', nm, remoteFullPath.trim(), local, 0, s);
      // 失败可见（F-33）：同下载——入队被拒必须显式失败，不能报「上传完成」却无任务。
      if (id <= 0) {
        hilog.error(0, TAG, 'sftp ul enqueue rejected id=%{public}d %{public}s', id, remoteFullPath.trim());
        return `ERR|${mt('mobile.term.err.enqueue')}`;
      }
      hilog.info(0, TAG, 'sftp ul enqueue id=%{public}d %{public}s', id, remoteFullPath.trim());
      return `OK|${remoteFullPath}|0`;
    } catch (e) {
      const msg: string = (e as Error).message;
      hilog.error(0, TAG, 'sftp ul enqueue throw: %{public}s', msg);
      return `ERR|${tf('mobile.term.err.enqueueEx', [msg])}`;
    }
  }

  /* ---------- 连接实现（直连/网关统一入口；失败交由调用方决定重连或终止） ---------- */

  /** 认证参数：口令模式返回密码，私钥/PPK 模式密码位空（公钥认证走 keyText） */
  private authPassword(): string {
    return this.authMode === 'password' ? this.pass : '';
  }

  /** 认证参数：私钥/PPK 模式返回密钥文本，口令模式 null */
  private authKeyText(): string | null {
    if (this.authMode === 'password') {
      return null;
    }
    return this.keyText.trim().length > 0 ? this.keyText : null;
  }

  private async establish(): Promise<void> {
    await this.establishOnce(false);
  }

  /** 单次建立（KEX+认证+shell）。成功 true；失败已发通知并返回 false。
   *  inRetry：网关 GW_UNREACHABLE 有限重试循环内为 true（避免递归重试）。 */
  private async establishOnce(inRetry: boolean): Promise<boolean> {
    hilog.info(0, TAG, 'connect %s:%d user=%s auth=%{public}s fp=%{public}s',
      this.mode === 'gateway' ? '127.0.0.1(tunnel)' : this.host, this.port, this.user,
      this.authMode, this.fingerprint.length > 0 ? 'set' : 'first-trust');
    try {
      let s: SshSessionApi;
      if (this.mode === 'gateway') {
        const t: GatewayTunnelApi = await bridgeMod.sshConnectViaGateway(
          this.gwBase, this.gwToken, this.gwResource, this.gwUser, this.authPassword(),
          GW_STAGE_TIMEOUT_MS, this.authKeyText());
        hilog.info(0, TAG, 'gateway tunnel ready port=%{public}d status=%{public}s', t.localPort, t.status);
        this.notifyPage('connecting', tf('term.tunnelReady', [String(t.localPort), this.gwUser]));
        s = await bridgeMod.sshConnect('127.0.0.1', t.localPort, this.gwUser, this.authPassword(),
          CONNECT_TIMEOUT_MS, this.fingerprint, this.authKeyText(), this.keyPass);
      } else {
        s = await bridgeMod.sshConnect(this.host, this.port, this.user, this.authPassword(),
          CONNECT_TIMEOUT_MS, this.fingerprint, this.authKeyText(), this.keyPass);
      }
      // 手动断开竞态防护：建立成功前用户已点断开 → 立即释放，不进 shell
      if (this.manualClosed) {
        this.session = null;
        SftpSessionHub.clear(); // hm-int 集成：会话未生效，清传输 Tab 共享句柄
        try {
          s.disconnect('user');
        } catch (e) {
        }
        return false;
      }
      this.session = s;
      // hm-int 集成：连接建立 → 注入 SFTP 传输 Tab 共享会话（label 优先 HostList 会话名）
      const lbl = AppStorage.get<string>('termName');
      const fb = this.mode === 'gateway' ? this.gwResource : `${this.user}@${this.host}`;
      SftpSessionHub.set(s as HubSshSessionApi,
        lbl !== undefined && lbl.length > 0 ? lbl : fb);
      s.shell(this.cols, this.rows, (err: Error | null, msg: string) => {
        if (err !== null) {
          this.onTsfn(`s:error:${err.message}`);
          return;
        }
        this.onTsfn(msg);
      });
      return true;
    } catch (e) {
      const er = e as Error;
      const msg = er.message === undefined ? String(e) : er.message;
      this.session = null;
      SftpSessionHub.clear(); // hm-int 集成：连接失败，清传输 Tab 共享句柄
      hilog.error(0, TAG, 'connect failed: %{public}s', msg);
      if (this.reconnectAttempt > 0) {
        // 重连路径：黄字追加（不 reset），交给 scheduleReconnect 继续退避
        this.notifyPage('reconnect-fail', msg);
        return false;
      }
      // 首次连接失败：分类呈现（HOST_KEY_MISMATCH 红字 MITM；GW token 过期引导卡）
      if (this.mode === 'gateway' && msg.startsWith('GW_AUTH_DENIED')) {
        this.fire('token-invalid', msg);
        this.notifyPage('error-token', t('gw.tokenInvalidHint'));
        return false;
      }
      if (this.mode === 'gateway' && msg.startsWith('GW_OTP_REQUIRED')) {
        this.fire('otp-required', msg);
        this.notifyPage('otp-required', t('gw.otpRequiredShort'));
        return false;
      }
      if (!inRetry && this.mode === 'gateway'
        && (msg.startsWith('GW_UNREACHABLE') || msg.startsWith('GW_TIMEOUT')
          || msg.startsWith('GW_BACKEND') || msg.startsWith('GW_TLS'))) {
        // 网关不可达保留 2.1 有限重试（1s/2s/4s）后停止
        const done = await this.gatewayBoundedRetry();
        return done;
      }
      // HOST_KEY_MISMATCH / KEY_DECODE / AUTH_* / connect:* / GW_ARG|GW_RESOURCE|GW_HTTP → 红字
      this.fire('closed', msg);
      this.notifyPage('error', msg);
      return false;
    }
  }

  /** 2.1 网关 GW_UNREACHABLE 有限重试（保留 H1 行为：1s/2s/4s 退避后停止） */
  private async gatewayBoundedRetry(): Promise<boolean> {
    let attempt = 0;
    while (attempt < GW_MAX_ATTEMPTS) {
      attempt += 1;
      this.notifyPage('connecting', tf('gw.retryIn', [String(attempt * 1000), String(attempt), String(GW_MAX_ATTEMPTS)]));
      await gwSleep(attempt * 1000);
      const ok = await this.establishOnce(true);
      if (ok || this.manualClosed) {
        return ok;
      }
    }
    this.fire('closed', 'gateway unreachable');
    this.notifyPage('error', tf('gw.unreachableExhausted', [String(GW_MAX_ATTEMPTS), String(GW_MAX_ATTEMPTS)]));
    return false;
  }

  /** H3 断线重连：指数退避 1/2/4/8/16s…上限 30s，最多 5 次；凭据与指纹内存重用 */
  private async scheduleReconnect(why: string): Promise<void> {
    if (this.manualClosed) {
      this.fire('closed', why);
      return;
    }
    if (this.reconnecting) {
      return;
    }
    this.reconnecting = true;
    try {
      while (this.reconnectAttempt < RECONNECT_MAX_ATTEMPTS) {
        this.reconnectAttempt += 1;
        const n = this.reconnectAttempt;
        const backoff = Math.min(1000 * Math.pow(2, n - 1), RECONNECT_BACKOFF_CAP_MS);
        // T3 验收取证：退避升级时间线（attempt/退避时长逐条落 hilog）
        hilog.info(0, TAG, 'reconnect attempt %{public}d/%{public}d backoff=%{public}dms',
          n, RECONNECT_MAX_ATTEMPTS, backoff);
        this.notifyPage('reconnecting',
          tf('term.reconnectIn', [why, String(Math.round(backoff / 1000)), String(n), String(RECONNECT_MAX_ATTEMPTS)]));
        // §6.3 结构化事件：黄条动态倒计时 + 徽章 n/5（xterm 侧文案保持原样）
        this.fire('reconnect-wait', `${Math.round(backoff / 1000)}|${n}|${RECONNECT_MAX_ATTEMPTS}|${why}`);
        await gwSleep(backoff);
        if (this.manualClosed) {
          this.fire('closed', t('common.manualClosed'));
          return;
        }
        const ok = await this.establishOnce(false);
        if (ok) {
          return; // s:open → reopened 提示（onTsfn）
        }
        if (this.manualClosed) {
          this.fire('closed', t('common.manualClosed'));
          return;
        }
      }
      this.fire('closed', tf('term.reconnectFailed', [String(RECONNECT_MAX_ATTEMPTS), why]));
      // T3：5 次退避耗尽 → 停止重连 + 红字提示（状态条红；xterm 已由 closed reset）
      this.notifyPage('error',
        tf('term.reconnectFailed', [String(RECONNECT_MAX_ATTEMPTS), why]) + t('term.reconnectManualHint'));
    } finally {
      this.reconnecting = false;
    }
  }

  /** TSFN 消息分发："d:<base64>" 数据 / "s:<状态>" 状态 */
  private onTsfn(msg: string): void {
    if (msg.startsWith('d:')) {
      this.queuePush(msg.substring(2));
      return;
    }
    if (msg === 's:open') {
      if (this.reconnectAttempt > 0) {
        const n = this.reconnectAttempt;
        this.reconnectAttempt = 0;
        this.fire('reopened', String(n));
        // 重连后 shell 重建：验收命令重新注入（证明重连后命令继续可用）
        this.cmdSent = false;
      } else {
        this.fire('open', '');
      }
      hilog.info(0, TAG, 'shell open (%dx%d) mode=%{public}s', this.cols, this.rows, this.mode);
      this.scheduleInject();
      return;
    }
    if (msg.startsWith('s:closed:')) {
      const why = msg.substring(9);
      this.session = null;
      SftpSessionHub.clear(); // hm-int 集成：运行中断线（重连成功后 establishOnce 重新注入）
      if (why === 'user disconnect' || why === 'user') {
        // 手动断开：disconnect() 传 'user'（Rust 原样回显），notifyPage 已通知 xterm reset，
        // 此处仅回推宿主更新状态条，避免第二条「已断开」横幅（2.2 去重实测缺陷修复）
        if (this.onEvent !== null) {
          this.onEvent('closed', t('common.manualClosed'));
        }
        hilog.info(0, TAG, 'closed: manual');
        return;
      }
      hilog.info(0, TAG, 'closed: %{public}s → auto-reconnect', why);
      // H3 运行中断线 → 自动重连（xterm 缓冲保持，仅插分隔行）
      this.scheduleReconnect(why);
      return;
    }
    if (msg.startsWith('s:error:')) {
      this.fire('error', msg.substring(8));
      return;
    }
    if (msg.startsWith('s:exit:')) {
      hilog.info(0, TAG, 'remote exit %{public}s', msg.substring(7));
      return;
    }
  }

  /** 验收注入：--ps termCmd64 里的命令在 shell 就绪后延迟敲入（含回车） */
  private scheduleInject(): void {
    if (this.cmd64.length === 0 || this.cmdSent) {
      return;
    }
    this.cmdSent = true;
    let cmd = '';
    try {
      cmd = this.decoder.decodeWithStream(this.b64.decodeSync(this.cmd64));
    } catch (e) {
      hilog.error(0, TAG, 'cmd decode failed: %{public}s', (e as Error).message);
      return;
    }
    const s = this.session;
    if (s === null) {
      return;
    }
    hilog.info(0, TAG, 'inject cmd in %dms', INJECT_DELAY_MS);
    setTimeout(() => {
      const cur = this.session;
      if (cur === null) {
        return;
      }
      try {
        cur.write(cmd + '\r');
        hilog.info(0, TAG, 'cmd injected (%{public}d bytes)', cmd.length);
      } catch (e) {
        hilog.error(0, TAG, 'inject failed: %{public}s', (e as Error).message);
      }
    }, INJECT_DELAY_MS);
  }

  /* ---------- 下行泵（russh → xterm，16ms 合帧） ---------- */

  private queuePush(chunkB64: string): void {
    this.pending.push(chunkB64);
    if (this.flushTimer < 0) {
      this.flushTimer = setTimeout(() => {
        this.flush();
      }, 16);
    }
  }

  private flush(): void {
    this.flushTimer = -1;
    if (this.pending.length === 0) {
      return;
    }
    const merged = this.pending.join(',');
    this.pending = [];
    this.runJs(`window.__ntermPush(${JSON.stringify(merged)})`);
  }

  /* ---------- 基础工具 ---------- */

  /** 宿主通道：known_hosts 采集提示等经此同步推送到 xterm + 状态条 */
  emitInfo(kind: string, msg: string): void {
    this.fire(kind, msg);
  }

  private fire(kind: string, msg: string): void {
    if (this.onEvent !== null) {
      this.onEvent(kind, msg);
    }
    this.notifyPage(kind, msg);
  }

  private runJs(code: string): void {
    try {
      this.controller.runJavaScript(code);
    } catch (e) {
      // 页面尚未就绪时静默丢弃
    }
  }

  private notifyPage(state: string, msg: string): void {
    this.runJs(`window.__ntermState(${JSON.stringify(state)}, ${JSON.stringify(msg)})`);
  }
}

@Entry
@Component
struct TerminalPage {
  @State mode: string = 'direct';
  @State host: string = 'la.trae.show';
  @State portText: string = '4685';
  @State user: string = 'hmtest';
  @State pass: string = 'HmTest2026!';
  // H3 认证方式（直连/网关共用）：password | key | ppk
  @State authMode: string = 'password';
  @State keyText: string = '';
  @State keyPass: string = '';
  @State fpText: string = '';
  @State fpHint: string = '';
  @State gwBase: string = 'https://easyssh.cn';
  @State gwToken: string = '';
  @State gwResource: string = 'ssh-la01';
  @State gwUser: string = 'hmtest';
  @State gwPass: string = 'HmTest2026!';
  @State statusText: string = t('term.readyDirect');
  @State statusError: boolean = false;
  @State statusWarn: boolean = false;
  @State connected: boolean = false;
  @State busy: boolean = false;
  // E4 SFTP 面板（connected 时显示）
  // F-21：默认路径写死 /etc 会让首次打开必报 read_dir 失败（多数服务端无此目录），改为 / 
  @State sftpPath: string = '/';
  @State sftpItems: SftpItem[] = [];
  @State sftpTotal: number = 0;
  @State sftpStatus: string = '';
  @State sftpBusy: boolean = false;
  private sftpAuto: boolean = false; // E4 --ps termSftpAuto：open 后自动 ls + 下载 hostname
  // T1 本地上传面板 + --ps termSftpUploadAuto 自动验收链（下载 → 上传 → 服务端比对）
  @State sftpLocalItems: SftpLocalItem[] = [];
  @State sftpLocalListed: boolean = false;
  private sftpUploadAuto: boolean = false;
  // T3 横屏 SFTP 抽屉：landscape 时面板移入右侧 42% 浮层（不挤占表单 Scroll 高度）
  @State sftpDrawerOpen: boolean = false;
  // 横屏断点：orientation landscape → 网关表单两列网格；直连表单本就横排不变
  @State isLandscape: boolean = false;
  private mqListener: mediaquery.MediaQueryListener | null = null;
  controller: webview.WebviewController = new webview.WebviewController();
  private bridge: NTermBridge = new NTermBridge(this.controller);
  // T1 Web 层 i18n：javaScriptProxy 同步语言桥（页面脚本执行前可用，$rawfile 不支持 ?lang= query）
  private uiLang: UiLangProxy = new UiLangProxy();

  /* ================= §6.3 UI 层状态（交互升级；数据面状态字段上方原样保留） ================= */
  // 状态徽章：off○灰 / conn●绿 / recon◐黄(n/5) / fp▲红（§6.3 状态语言）
  @State statusKind: string = 'off';
  @State reconnectAttemptN: number = 0;
  @State reconnectTotal: number = RECONNECT_MAX_ATTEMPTS;
  @State countdownSec: number = -1; // -1 = 无倒计时（黄条动态秒数）
  // 会话抽屉（▾）：单会话自描述；多会话由 TabNav 层经回调接口注入
  @State sessions: TermSessionInfo[] = [];
  @State currentSessionId: string = 'local';
  @State sessionDrawerOpen: boolean = false;
  // 溢出菜单 / 子面板：'' | 'font' | 'skin' | 'chips'
  @State menuOpen: boolean = false;
  @State subMenu: string = '';
  // 查找条
  @State findOpen: boolean = false;
  @State findTotal: number = 0;
  @State findCurrent: number = 0;
  // 复制模式（长按进入；条上「复制所选」写 pasteboard）
  @State selectionMode: boolean = false;
  // 可选输入框模式（E10；preferences 'term.inputMode'）
  @State inputMode: boolean = false;
  // 快捷命令 chips（Windows quickbar 语义 label+command；preferences 'term.quickCmds'）
  @State quickCmds: QuickCmd[] = [];
  @State chipsCollapsed: boolean = false;
  @State chipsDraft: QuickCmd[] = [];
  // 字号（捏合 12~24；preferences 'term.fontSize'）与皮肤（五套；preferences 'term.skin'）
  @State fontSize: number = FONT_DEFAULT;
  @State skinKey: string = 'black';
  @State fontSizeBadgeVisible: boolean = false;
  // 广播图标（多会话广播开关位；单会话提示占位）
  @State broadcastOn: boolean = false;
  // 竖屏 SFTP 覆盖层（溢出菜单 SFTP 跳转；横屏仍走原 sftpDrawerOpen 抽屉）
  @State sftpOverlayOpen: boolean = false;
  /** F-25：任务区刷新滴答（递增即触发重建） */
  @State xferTick: number = 0;
  /** F-25b：任务快照（@State 数组赋值才会触发重建；直接读静态类不会） */
  @State xferTasks: XferTask[] = [];
  /** P1-10：监听列表需要稳定引用才能在 aboutToDisappear 精确退订 */
  private xferListener: (() => void) | null = null;
  // §6.7 命令面板（顶栏 ⌘ → bindContentCover 内容弹层；查询串大小写不敏感包含匹配）
  @State paletteOpen: boolean = false;
  @State paletteQuery: string = '';
  // TabNav 层回调接口：多会话宿主注入；null = 单会话（左右滑切换手势禁用）
  // hm-int 集成：null 时 aboutToAppear 注入默认实现（AppStorage 会话栈驱动，简化语义）
  onSwitchSession: ((id: string) => void) | null = null;
  onCreateSession: (() => void) | null = null;
  // hm-int 集成：HostList 会话参数注入（会话显示名 / 备注 / 颜色标签，UI 层展示用）
  @State sessionName: string = '';
  @State sessionNote: string = '';
  @State sessionColor: string = '';
  // 内部计时/节流句柄
  private countdownTimer: number = -1;
  private findThrottleTimer: number = -1;
  private lastFindQuery: string = '';
  private pinchBaseFont: number = FONT_DEFAULT;

  aboutToAppear(): void {
    this.initBreakpoint();
    this.bridge.setContext(getContext(this) as common.UIAbilityContext);
    // 6.4.6（P1-6）：传输后台长时任务的 UIAbilityContext 在此绑定一次，
    // 由 TransferHub.pump() 在任务真正开跑时统一 startXferBackground()。
    bindXferContext(getContext(this) as common.UIAbilityContext);
    // P1-10：SFTP 弹层任务区订阅队列变化（监听列表，与「传输」Tab 各自退订互不影响）
    this.xferTasks = TransferHub.all();
    if (this.xferListener === null) {
      this.xferListener = (): void => {
        this.xferTasks = TransferHub.all();
      };
      TransferHub.addListener(this.xferListener);
    }
    // --ps 注入覆盖（EntryAbility 写入 AppStorage）
    const th = AppStorage.get<string>('termHost');
    if (th && th.length > 0) { this.host = th; }
    const tp = AppStorage.get<string>('termPort');
    if (tp && tp.length > 0) { this.portText = tp; }
    const tu = AppStorage.get<string>('termUser');
    if (tu && tu.length > 0) { this.user = tu; }
    const tw = AppStorage.get<string>('termPass');
    if (tw && tw.length > 0) { this.pass = tw; }
    const ta = AppStorage.get<string>('termAuth');
    if (ta === 'key' || ta === 'ppk' || ta === 'password') { this.authMode = ta; }
    const tk64 = AppStorage.get<string>('termKey64');
    if (tk64 && tk64.length > 0) {
      try {
        this.keyText = this.decodeUtf8(tk64);
      } catch (e) {
        hilog.error(0, TAG, 'termKey64 decode failed: %{public}s', (e as Error).message);
      }
    }
    const tkp = AppStorage.get<string>('termKeyPass');
    if (tkp && tkp.length > 0) { this.keyPass = tkp; }
    const tfp = AppStorage.get<string>('termFp');
    if (tfp && tfp.length > 0) { this.fpText = tfp; }
    const tm = AppStorage.get<string>('termMode');
    if (tm === 'gateway') {
      this.mode = 'gateway';
      this.statusText = t('term.readyGateway');
      // E1：网关模式下 --ps termUser 同时预填网关 SSH 用户（后端账号与直连账号可不同）
      const tu2 = AppStorage.get<string>('termUser');
      if (tu2 && tu2.length > 0) { this.gwUser = tu2; }
    }
    // hm-int 集成：HostList 网关参数注入（置于 prefs 全局预填之前，覆盖优先级最高，
    // 保证下方 khKey 用逐主机 gwResourceId 计算 known_hosts 提示）
    const tgwres = AppStorage.get<string>('termGwRes');
    if (tgwres && tgwres.length > 0) { this.gwResource = tgwres; }
    const tgwpass = AppStorage.get<string>('termGwPass');
    if (tgwpass && tgwpass.length > 0) { this.gwPass = tgwpass; }
    // E4：--ps termSftpAuto 1 → shell 就绪后自动 sftpLs(sftpPath) 并自动下载 hostname（验收自动化路径）
    const tsa = AppStorage.get<string>('termSftpAuto');
    this.sftpAuto = tsa === '1';
    // T1：--ps termSftpUploadAuto 1 → open 后自动 /tmp 列目录 → 下载 1KB 测试文件 → 上传为 /tmp/hmtest-upload-test
    const tsu = AppStorage.get<string>('termSftpUploadAuto');
    this.sftpUploadAuto = tsu === '1';
    // 网关参数预填：ConfigPage 保存过的 preferences 优先
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
      const gb = prefs.getSync('gw.base', '') as string;
      if (gb.length > 0) { this.gwBase = gb; }
      const gt = prefs.getSync('gw.token', '') as string;
      if (gt.length > 0) { this.gwToken = gt; }
      const gr = prefs.getSync('gw.resourceId', '') as string;
      if (gr.length > 0) { this.gwResource = gr; }
      // H3 known_hosts：显示当前目标已存指纹提示
      const khKey = this.mode === 'gateway' ? `kh.gw.${this.gwResource}` : `kh.${this.host}:${parseInt(this.portText) || 22}`;
      const savedFp = prefs.getSync(khKey, '') as string;
      this.fpHint = savedFp.length > 0 ? tf('kh.saved', [savedFp]) : t('kh.noneFirst');
    } catch (e) {
      hilog.warn(0, TAG, 'gw prefs prefill failed: %{public}s', (e as Error).message);
    }
    // --ps termToken 注入覆盖（验收 2.1 损坏/过期 token 原子路径；置于 prefs 预填之后确保最高优先）
    const tt = AppStorage.get<string>('termToken');
    if (tt && tt.length > 0) { this.gwToken = tt; }

    // hm-int 集成：HostList 会话参数注入（仅参数注入行；会话展示参数，不触碰数据面逻辑）
    const tname = AppStorage.get<string>('termName');
    if (tname && tname.length > 0) { this.sessionName = tname; }
    const tnote = AppStorage.get<string>('termNote');
    if (tnote && tnote.length > 0) { this.sessionNote = tnote; }
    const tcolor = AppStorage.get<string>('termColor');
    if (tcolor && tcolor.length > 0) { this.sessionColor = tcolor; }

    this.pushTarget();
    // §6.3 UI 层回传（查找/复制/导出）接线
    this.bridge.onUiEvent = (kind: string, msg: string) => {
      this.onUiEventMsg(kind, msg);
    };
    this.bridge.onEvent = (kind: string, msg: string) => {
      if (kind === 'token-invalid') {
        this.markGatewayFlag('gw.tokenInvalid', true);
      } else if (kind === 'otp-required') {
        this.markGatewayFlag('gw.otpRequired', true);
      } else if (kind === 'open') {
        // H3：首次连接成功 → known_hosts 指纹采集落盘（bridge.captureFingerprint）
        try {
          const ctx = getContext(this) as common.UIAbilityContext;
          const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
          const fp = this.bridge.captureFingerprint(prefs);
          if (fp.length > 0) {
            this.fpHint = tf('kh.saved', [fp]);
            this.bridge.emitInfo('kh-trust', fp);
            hilog.info(0, TAG, 'known_hosts captured: %{public}s', fp);
          }
        } catch (e) {
          hilog.warn(0, TAG, 'kh capture failed: %{public}s', (e as Error).message);
        }
        // E4 验收自动化：open 后 2s（等注入命令完成）自动列目录 + 下载 hostname
        if (this.sftpAuto) {
          setTimeout(() => {
            this.onSftpLs();
            setTimeout(() => {
              this.onSftpDownload('hostname');
            }, 2500);
          }, 2000);
        }
        // T1 验收自动化：open 后 4s 列 /tmp → 7s 下载 hm-upload-src-1024.bin → 10s 上传为 /tmp/hmtest-upload-test
        if (this.sftpUploadAuto) {
          setTimeout(() => {
            this.sftpPath = '/tmp';
            this.onSftpLs();
            setTimeout(() => {
              this.onSftpDownload('hm-upload-src-1024.bin');
              setTimeout(() => {
                this.onSftpUploadTo('hm-upload-src-1024.bin', '/tmp/hmtest-upload-test');
              }, 3000);
            }, 3000);
          }, 4000);
        }
      }
      this.applyStatus(kind, msg);
      this.updateUiState(kind, msg);
    };
    const cmd64 = AppStorage.get<string>('termCmd64');
    const auto = AppStorage.get<string>('termAuto');
    hilog.info(0, TAG, 'TerminalPage ready mode=%{public}s %s:%d auto=%{public}s cmd=%{public}s auth=%{public}s',
      this.mode, this.host, parseInt(this.portText) || 22, auto ?? '-',
      cmd64 !== undefined && cmd64.length > 0 ? 'yes' : 'no', this.authMode);
    if (auto === '1') {
      // 等 Web 组件加载完成后自动连接（验收自动化路径；手动点击同样生效）
      setTimeout(() => {
        this.onConnect();
      }, 1200);
    }
    // §6.3 UI 层初始化：字号/皮肤/输入模式/chips preferences + 会话自描述
    this.initTermUiPrefs();
    // hm-int 集成：默认会话抽屉回调（router 独立页无 TabNav 宿主注入时生效；简化语义）
    if (this.onSwitchSession === null) {
      this.onSwitchSession = (id: string): void => {
        this.switchSessionById(id);
      };
    }
    if (this.onCreateSession === null) {
      this.onCreateSession = (): void => {
        // 新建会话 = 跳回主机列表：nav.tabReq 事件键（时间戳，重复点击也触发 Index @Watch）
        AppStorage.setOrCreate('nav.tabReq', Date.now());
        router.back();
      };
    }
  }

  private decodeUtf8(b64Text: string): string {
    const b64: util.Base64Helper = new util.Base64Helper();
    const u8 = b64.decodeSync(b64Text);
    const dec: util.TextDecoder = util.TextDecoder.create('utf-8');
    return dec.decodeWithStream(u8);
  }

  /** 断点监听：orientation landscape → isLandscape；旋转/窗口 resize 由系统重算回调 */
  private initBreakpoint(): void {
    try {
      this.mqListener = mediaquery.matchMediaSync('(orientation: landscape)');
      this.mqListener.on('change', (res: mediaquery.MediaQueryResult) => {
        this.isLandscape = res.matches;
        if (!res.matches) {
          this.sftpDrawerOpen = false; // T3：转竖屏时收回抽屉（面板回到表单 Scroll 原位）
        }
        this.logBreakpoint('change');
      });
      this.isLandscape = this.mqListener.matches;
      this.logBreakpoint('init');
    } catch (e) {
      hilog.warn(0, TAG, 'mediaquery init failed: %{public}s', (e as Error).message);
    }
  }

  /** hilog 断点证据：orientation + 显示器宽高 + 密度 */
  private logBreakpoint(when: string): void {
    try {
      const d = display.getDefaultDisplaySync();
      hilog.info(0, TAG,
        'h2term bp[%{public}s] landscape=%{public}s display=%{public}dx%{public}d density=%{public}f',
        when, String(this.isLandscape), d.width, d.height, d.densityPixels);
    } catch (e) {
      hilog.warn(0, TAG, 'bp log failed: %{public}s', (e as Error).message);
    }
  }

  aboutToDisappear(): void {
    if (this.xferListener !== null) {
      TransferHub.removeListener(this.xferListener);
      this.xferListener = null;
    }
    if (this.mqListener !== null) {
      this.mqListener.off('change');
      this.mqListener = null;
    }
    // §6.3 UI 层定时器清理（黄条倒计时 / 查找节流）
    this.stopCountdown();
    if (this.findThrottleTimer >= 0) {
      clearTimeout(this.findThrottleTimer);
      this.findThrottleTimer = -1;
    }
  }

  /** 同步表单状态到 bridge */
  private pushTarget(): void {
    const port = Number.isFinite(parseInt(this.portText)) ? parseInt(this.portText) : 22;
    this.bridge.setMode(this.mode);
    this.bridge.setTarget(this.host, port, this.user, this.pass,
      AppStorage.get<string>('termCmd64') ?? '');
    this.bridge.setAuth(this.authMode, this.keyText, this.keyPass);
    this.bridge.setGateway(this.gwBase, this.gwToken, this.gwResource, this.gwUser, this.gwPass);
  }

  /** 2.1：跨页标记（ConfigPage 读 preferences 渲染引导卡 / OTP 聚焦） */
  private markGatewayFlag(key: string, value: boolean): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
      prefs.putSync(key, value);
      prefs.flush();
    } catch (e) {
      hilog.warn(0, TAG, 'mark flag %{public}s failed: %{public}s', key, (e as Error).message);
    }
  }

  /** H3：连接前把 known_hosts 期望指纹（手动输入 > preferences 已存）灌入 bridge */
  private prepareKnownHosts(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
      this.bridge.prepareKnownHosts(this.fpText, prefs);
    } catch (e) {
      hilog.warn(0, TAG, 'kh prepare failed: %{public}s', (e as Error).message);
    }
  }

  private applyStatus(kind: string, msg: string): void {
    if (kind === 'connecting') {
      this.busy = true;
      this.connected = false;
      this.statusError = false;
      this.statusWarn = false;
      this.statusText = tf('term.connecting', [msg]);
    } else if (kind === 'open') {
      this.busy = false;
      this.connected = true;
      this.statusError = false;
      this.statusWarn = false;
      this.statusText = this.mode === 'gateway'
        ? tf('term.connectedGw', [this.gwResource])
        : t('term.connectedDirect');
    } else if (kind === 'reconnecting') {
      this.busy = true;
      this.connected = false;
      this.statusError = false;
      this.statusWarn = true;
      this.statusText = msg;
    } else if (kind === 'reconnect-fail') {
      this.busy = true;
      this.connected = false;
      this.statusError = false;
      this.statusWarn = true;
      this.statusText = tf('term.reconnectAttemptFail', [msg]);
    } else if (kind === 'reopened') {
      this.busy = false;
      this.connected = true;
      this.statusError = false;
      this.statusWarn = false;
      this.statusText = tf('term.reconnected', [msg]);
    } else if (kind === 'closed') {
      this.busy = false;
      this.connected = false;
      this.statusError = false;
      this.statusWarn = false;
      this.statusText = msg.length > 0 ? tf('term.disconnectedWhy', [msg]) : t('term.disconnected');
    } else if (kind === 'error-token' || kind === 'token-invalid') {
      this.busy = false;
      this.connected = false;
      this.statusError = true;
      this.statusText = msg.length > 0 ? msg : t('gw.tokenInvalidHint');
    } else if (kind === 'otp-required') {
      this.busy = false;
      this.connected = false;
      this.statusError = true;
      this.statusText = msg;
    } else if (kind === 'error') {
      this.busy = false;
      this.connected = false;
      this.statusError = true;
      this.statusText = tf('term.error', [msg]);
    }
  }

  private onConnect(): void {
    if (this.busy || this.connected) {
      return;
    }
    this.pushTarget();
    this.prepareKnownHosts();
    const r = this.bridge.connect();
    hilog.info(0, TAG, 'connect(%{public}s) -> %{public}s', this.mode, r);
  }

  /** H3：私钥/PPK 粘贴（复用 ConfigPage 剪贴板模式，独立实现不触碰 bootstrap） */
  private async pasteKey(): Promise<void> {
    try {
      const pb = pasteboard.getSystemPasteboard();
      const data = await pb.getData();
      const txt = data.getPrimaryText();
      if (txt !== undefined && txt !== null && txt.trim().length > 0) {
        this.keyText = txt.trim();
        const kind = this.keyText.includes('PuTTY-User-Key-File') ? 'PPK' : 'OpenSSH';
        this.fpHint = tf('term.pastedKey', [String(this.keyText.length), kind]);
      } else {
        this.fpHint = t('common.clipEmpty');
      }
    } catch (e) {
      this.fpHint = tf('common.clipReadFail', [(e as Error).message]);
    }
  }

  /* ============================================================
   * §6.3 UI 层方法（交互升级；不触碰 NTermBridge 数据面逻辑）
   * ============================================================ */

  /** UI 状态机：由数据面事件驱动徽章/黄条/会话状态（statusKind 仅 UI 层语义） */
  private updateUiState(kind: string, msg: string): void {
    if (kind === 'open' || kind === 'reopened') {
      this.statusKind = 'conn';
      this.stopCountdown();
      this.reconnectAttemptN = 0;
    } else if (kind === 'connecting') {
      this.statusKind = 'off';
      this.stopCountdown();
    } else if (kind === 'reconnect-wait') {
      // 结构化事件："sec|n|total|why"
      const parts = msg.split('|');
      const sec = parseInt(parts[0]) || 0;
      this.reconnectAttemptN = parseInt(parts[1]) || 0;
      this.reconnectTotal = parseInt(parts[2]) || RECONNECT_MAX_ATTEMPTS;
      this.statusKind = 'recon';
      this.startCountdown(sec);
    } else if (kind === 'reconnecting' || kind === 'reconnect-fail') {
      this.statusKind = 'recon';
    } else if (kind === 'error' && msg.indexOf('HOST_KEY_MISMATCH') >= 0) {
      this.statusKind = 'fp'; // ▲ 指纹告警（MITM 警示）
      this.stopCountdown();
    } else if (kind === 'closed' || kind === 'error' || kind === 'error-token' || kind === 'otp-required') {
      this.statusKind = 'off';
      this.stopCountdown();
      this.reconnectAttemptN = 0;
    }
    this.syncSessionState();
  }

  /** 黄条动态倒计时（1s 步进；到 0 暂停等待下一轮 reconnect-wait 刷新） */
  private startCountdown(sec: number): void {
    this.stopCountdown();
    this.countdownSec = sec;
    if (sec <= 0) {
      return;
    }
    this.countdownTimer = setInterval(() => {
      this.countdownSec -= 1;
      if (this.countdownSec <= 0) {
        if (this.countdownTimer >= 0) {
          clearInterval(this.countdownTimer);
          this.countdownTimer = -1;
        }
      }
    }, 1000);
  }

  private stopCountdown(): void {
    if (this.countdownTimer >= 0) {
      clearInterval(this.countdownTimer);
      this.countdownTimer = -1;
    }
    this.countdownSec = -1;
  }

  /** 会话抽屉状态点与 statusKind 同步（单会话自描述） */
  private syncSessionState(): void {
    if (this.sessions.length === 0) {
      return;
    }
    const s = this.sessions[0];
    let st: TermConnState = 'closed';
    if (this.statusKind === 'conn') {
      st = 'connected';
    } else if (this.statusKind === 'recon') {
      st = 'reconnecting';
    } else if (this.statusKind === 'fp') {
      st = 'fingerprint';
    }
    if (s.state !== st) {
      const upd: TermSessionInfo = {
        id: s.id, name: s.name, host: s.host, port: s.port, latencyMs: s.latencyMs, state: st
      };
      this.sessions = [upd];
    }
  }

  /** 字号/皮肤/输入模式/chips preferences 载入 + 会话自描述（--ps 覆盖完成后调用） */
  private initTermUiPrefs(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
      const fs = prefs.getSync('term.fontSize', FONT_DEFAULT) as number;
      this.fontSize = Math.min(FONT_MAX, Math.max(FONT_MIN, fs));
      const sk = prefs.getSync('term.skin', 'black') as string;
      this.skinKey = skinByKey(sk) !== null ? sk : 'black';
      this.inputMode = prefs.getSync('term.inputMode', false) as boolean;
      this.chipsCollapsed = prefs.getSync('term.chipsCollapsed', false) as boolean;
      this.loadQuickCmds();
    } catch (e) {
      hilog.warn(0, TAG, 'term ui prefs init failed: %{public}s', (e as Error).message);
    }
    this.pinchBaseFont = this.fontSize;
    const port = Number.isFinite(parseInt(this.portText)) ? parseInt(this.portText) : 22;
    const self: TermSessionInfo = {
      id: 'local',
      // hm-int 集成：HostList 注入的会话显示名优先（termName），缺省回落 host/资源 ID
      name: this.sessionName.length > 0 ? this.sessionName
        : (this.mode === 'gateway' ? this.gwResource : this.host),
      host: this.mode === 'gateway' ? this.gwBase.replace('https://', '').replace('http://', '') : this.host,
      port: port,
      latencyMs: -1,
      state: 'closed'
    };
    this.sessions = [self];
    // hm-int 集成：会话抽屉展示 AppStorage 会话栈（栈首=当前会话，替换自描述条目）；
    // syncSessionState 只更新 sessions[0] 状态点，与"栈首=当前"语义一致
    const stack = getTermSessions();
    if (stack.length > 0) {
      const items: TermSessionInfo[] = [];
      for (let i = 0; i < stack.length; i++) {
        const p: TermSessionParam = stack[i];
        const it: TermSessionInfo = {
          id: p.id,
          name: p.name.length > 0 ? p.name : (p.gwRes.length > 0 ? p.gwRes : p.host),
          host: p.host,
          port: p.port,
          latencyMs: -1,
          state: 'closed'
        };
        items.push(it);
      }
      items[0] = self; // 栈首替换为当前实例自描述（含实时状态）
      this.sessions = items;
    }
  }

  /** hm-int 集成：会话切换（简化语义）——断开当前 → 按 AppStorage 会话栈目标参数重连。
   *  目标参数写入组件状态（与 --ps 注入同一批字段）→ pushTarget/prepareKnownHosts →
   *  bridge.connect()（数据面 connect 自动复位 manualClosed）；非多活并存。 */
  private switchSessionById(id: string): void {
    const list = getTermSessions();
    let idx = -1;
    let target: TermSessionParam | null = null;
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === id) {
        target = list[i];
        idx = i;
        break;
      }
    }
    if (target === null) {
      return;
    }
    AppStorage.setOrCreate(TERM_SESSION_IDX_KEY, idx);
    if (this.connected || this.busy) {
      // 第一步：断开当前（manualClosed 置位；connect() 自动复位）
      this.bridge.disconnect();
    }
    // 等 closed 事件落定（xterm reset）后按目标参数重连
    const tg: TermSessionParam = target;
    setTimeout(() => {
      this.applySessionParams(tg);
      this.onConnect();
    }, 400);
  }

  /** hm-int 集成：把会话栈参数写入组件状态（仅参数注入，等价于重跑 aboutToAppear 注入段） */
  private applySessionParams(p: TermSessionParam): void {
    this.sessionName = p.name;
    this.sessionNote = p.note;
    this.sessionColor = `${p.colorIdx}`;
    this.host = p.host;
    this.portText = `${p.port}`;
    this.user = p.user;
    this.pass = p.pass;
    if (p.authMode === 'key' || p.authMode === 'ppk' || p.authMode === 'password') {
      this.authMode = p.authMode;
    }
    if (p.key64.length > 0) {
      try {
        this.keyText = this.decodeUtf8(p.key64);
      } catch (e) {
        this.keyText = '';
        hilog.error(0, TAG, 'session key64 decode failed: %{public}s', (e as Error).message);
      }
    } else {
      this.keyText = '';
    }
    this.keyPass = p.keyPass;
    this.fpText = p.fp;
    this.mode = p.mode === 'gateway' ? 'gateway' : 'direct';
    this.gwToken = p.token;
    if (p.gwRes.length > 0) {
      this.gwResource = p.gwRes;
    }
    if (p.gwPass.length > 0) {
      this.gwPass = p.gwPass;
    }
    if (this.mode === 'gateway' && p.user.length > 0) {
      this.gwUser = p.user;
    }
    this.statusText = this.mode === 'gateway' ? t('term.readyGateway') : t('term.readyDirect');
  }

  /** preferences 通用写（UI 层键：term.*） */
  private savePref(key: string, v: number | boolean | string): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
      prefs.putSync(key, v);
      prefs.flush();
    } catch (e) {
      hilog.warn(0, TAG, 'pref %{public}s save failed: %{public}s', key, (e as Error).message);
    }
  }

  /** 默认 chips（it-s3：与 Windows 端 ui/js/state.js DEFAULT_QUICK_CMDS 全 11 条对齐；
   *  label 固定中文与 Windows 同源，命令字面量不翻译） */
  private defaultQuickCmds(): QuickCmd[] {
    const items: QuickCmd[] = [
      { label: '系统信息', command: 'uname -a && cat /etc/os-release 2>/dev/null | head -2' },
      { label: '磁盘占用', command: 'df -h' },
      { label: '内存使用', command: 'free -h' },
      { label: '负载/运行时长', command: 'uptime' },
      { label: '监听端口', command: 'ss -tlnp' },
      { label: '耗资源进程', command: 'ps aux --sort=-%cpu | head -11' },
      { label: 'TOP 监控', command: 'top' },
      { label: '最近登录', command: 'last -n 10' },
      { label: '网络连通', command: 'ping -c 4 223.5.5.5' },
      { label: '重启 sshd', command: 'systemctl restart sshd' },
      { label: '清屏', command: 'clear' }
    ];
    return items;
  }

  /** it-s3：旧版词典示例种子识别（chip1-5 五条，zh/en/ko 任一语言全等）。
   *  命中视为"用户未自定义"，静默迁移到 Windows 11 条默认种子；
   *  用户显式清空([])或自定义过则完全尊重，不迁移。 */
  private matchesLegacyChipSeed(list: QuickCmd[]): boolean {
    if (list.length !== 5) {
      return false;
    }
    const langs: string[] = ['zh', 'en', 'ko'];
    for (const lg of langs) {
      const d: MobileTermDictTable | undefined = MOBILE_TERM_DICT[lg];
      if (d === undefined) {
        continue;
      }
      let match = true;
      for (let i = 1; i <= 5; i++) {
        const it = list[i - 1];
        const lbl: string = d[`mobile.term.chip${i}.label`];
        const cmd: string = d[`mobile.term.chip${i}.cmd`];
        if (it.label !== lbl || it.command !== cmd) {
          match = false;
          break;
        }
      }
      if (match) {
        return true;
      }
    }
    return false;
  }

  private loadQuickCmds(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const prefs = preferences.getPreferencesSync(ctx, { name: PREF_NAME });
      const raw = prefs.getSync('term.quickCmds', '') as string;
      if (raw.length > 0) {
        const parsed: object = JSON.parse(raw) as object;
        if (Array.isArray(parsed)) {
          const rawArr = parsed as QuickCmd[];
          const items: QuickCmd[] = [];
          for (const it of rawArr) {
            if (it !== undefined && it.label !== undefined && it.command !== undefined) {
              items.push({ label: it.label, command: it.command });
            }
          }
          // it-s3 播种语义：仅未自定义的旧词典种子迁移为 Windows 11 条；
          // 显式清空([])与用户自定义数据完全尊重
          if (this.matchesLegacyChipSeed(items)) {
            this.quickCmds = this.defaultQuickCmds();
            this.saveQuickCmds();
            return;
          }
          this.quickCmds = items;
          return;
        }
      }
    } catch (e) {
      hilog.warn(0, TAG, 'quickCmds load failed: %{public}s', (e as Error).message);
    }
    this.quickCmds = this.defaultQuickCmds();
    this.saveQuickCmds(); // 首次落盘（preferences 存储）
  }

  private saveQuickCmds(): void {
    this.savePref('term.quickCmds', JSON.stringify(this.quickCmds));
  }

  /* ---------- WebView 注入（window.__ntermTerm hook；未就位自动 no-op） ---------- */

  private runPageJs(code: string): void {
    try {
      this.controller.runJavaScript(code);
    } catch (e) {
      // 页面尚未就绪时静默丢弃
    }
  }

  /** 注入 JS 并回读返回值（需判定成败的入口专用，如清屏）。
   *  正常返回脚本自身返回值（"ok" / "no-hook" / "err:…"）；控制台/页面异常统一折成
   *  "throw:<msg>" 字符串返回，本方法自身永不 reject，调用方只处理字符串分支。 */
  private runPageJsResult(code: string): Promise<string> {
    try {
      return this.controller.runJavaScript(code)
        .then((r: string) => (typeof r === 'string' ? r : ''))
        .catch((e: Error) => `throw:${(e as Error).message}`);
    } catch (e) {
      return Promise.resolve(`throw:${(e as Error).message}`);
    }
  }

  /** 控制序列注入（与 xterm onData 终态一致：sendB64 → session.write；序列全 ASCII） */
  private sendRawB64(seq: string): void {
    const bytes: number[] = new Array(seq.length);
    for (let i = 0; i < seq.length; i++) {
      bytes[i] = seq.charCodeAt(i) & 0xff;
    }
    try {
      const b64enc: util.Base64Helper = new util.Base64Helper();
      // hm-int 集成修正：encodeSync 返回 Uint8Array，sendB64 参数为 string，需 encodeToStringSync
      this.bridge.sendB64(b64enc.encodeToStringSync(new Uint8Array(bytes)));
    } catch (e) {
      hilog.warn(0, TAG, 'sendRawB64 failed: %{public}s', (e as Error).message);
    }
  }

  private jsSetFont(px: number): void {
    // xterm v4(setOption) / v5(options) 双兼容；改字号后派发 resize 复用页面既有 fit 链路
    this.runPageJs(`(function(){ var t = window.__ntermTerm; if (!t) { return; } ` +
      `if (t.setOption) { try { t.setOption('fontSize', ${px}); } catch (err) { } } ` +
      `else if (t.options) { t.options.fontSize = ${px}; } ` +
      `try { window.dispatchEvent(new Event('resize')); } catch (err) { } })();`);
  }

  private jsSetTheme(): void {
    const skin = skinByKey(this.skinKey);
    if (skin === null) {
      return;
    }
    const themeJson = JSON.stringify(skin.theme);
    this.runPageJs(`(function(){ var t = window.__ntermTerm; if (!t) { return; } ` +
      `if (t.setOption) { try { t.setOption('theme', ${themeJson}); } catch (err) { } } ` +
      `else if (t.options) { t.options.theme = ${themeJson}; } })();`);
  }

  /** Web 页加载完成（含重载）后应用持久化字号/皮肤 */
  private applyTermUiToWeb(): void {
    this.jsSetFont(this.fontSize);
    this.jsSetTheme();
  }

  private onMenuClear(): void {
    // F-32：清屏必须在本地 xterm 上做。此前只调 t.reset()，但 window.__ntermTerm 从未赋值 → 静默失效，
    // 兜底又把 ANSI 发给远端 shell（远端不认，屏幕不变）。现改为：t.clear()（清 scrollback+当前屏）
    // + t.reset() 兜底，**不再向远端发 ANSI**。
    // 失败可见（F-33）：注入结果分 "ok" / "no-hook" / "err:…" 三态，必须回读判定并落到状态条，
    // 不能再 fire-and-forget（hook 缺失时点「清屏」毫无反应 = F-26/F-27/F-32 同型静默失效）。
    this.runPageJsResult('(function(){ var t = window.__ntermTerm; if (!t) { return "no-hook"; } ' +
      'try { if (typeof t.clear === "function") { t.clear(); } else { t.reset(); } return "ok"; } ' +
      'catch (err) { return "err:" + err; } })();').then((r: string) => {
      const res: string = typeof r === 'string' ? r : '';
      if (res === 'ok') {
        this.statusError = false;
        this.statusWarn = false;
        hilog.info(0, TAG, 'term clear ok');
        return;
      }
      this.statusError = true;
      if (res === 'no-hook') {
        this.statusText = mt('mobile.term.err.clearNoHook');
        hilog.error(0, TAG, 'term clear fail: hook missing (window.__ntermTerm not set)');
        return;
      }
      const why: string = res.length > 0 ? res : 'no-return-value';
      this.statusText = tf('mobile.term.err.clearJs', [why]);
      hilog.error(0, TAG, 'term clear fail: %{public}s', why);
    }).catch((e: Error) => {
      // 兜底：runPageJsResult 已把异常折成字符串，这里只防回调自身抛错导致 unhandled rejection
      this.statusError = true;
      this.statusText = tf('mobile.term.err.clearJs', [(e as Error).message]);
      hilog.error(0, TAG, 'term clear callback fail: %{public}s', (e as Error).message);
    });
  }

  private onCopySelected(): void {
    this.runPageJs('(function(){ var t = window.__ntermTerm; ' +
      'if (t && window.nterm && window.nterm.noteCopiedText) { window.nterm.noteCopiedText(t.getSelection() || \'\'); } })();');
  }

  private onExportOutput(): void {
    this.runPageJs('(function(){ var t = window.__ntermTerm; ' +
      'if (!t || !window.nterm || !window.nterm.noteExportText) { return; } ' +
      'var b = t.buffer ? t.buffer.active : null; if (!b) { window.nterm.noteExportText(\'\'); return; } ' +
      'var lines = []; for (var i = 0; i < b.length; i++) { var l = b.getLine(i); ' +
      'lines.push(l ? l.translateToString(true) : \'\'); } ' +
      'window.nterm.noteExportText(lines.join(\'\\n\')); })();');
  }

  /** 查找：无 search addon（rawfile 未打包且禁改）→ DOM 扫描 .xterm-rows + scrollToLine；
   *  计数经 noteSearchResult 桥回传。dir: 0=新查询 1=下一个 -1=上一个 */
  private jsFind(query: string, dir: number): void {
    if (query.length === 0) {
      this.findTotal = 0;
      this.findCurrent = 0;
      return;
    }
    const qJson = JSON.stringify(query);
    const code = `(function(){
      var t = window.__ntermTerm;
      if (!t || !window.nterm || !window.nterm.noteSearchResult) { return; }
      var q = ${qJson};
      var dir = ${dir};
      var rowsEl = t.element ? t.element.querySelector('.xterm-rows') : null;
      if (!rowsEl) { window.nterm.noteSearchResult('0', '0'); return; }
      var st = window.__ntermSearchState;
      if (!st) { st = window.__ntermSearchState = { q: '', matches: [], idx: -1 }; }
      if (st.q !== q) { st.q = q; st.matches = []; st.idx = -1; }
      if (q.length > 0 && st.matches.length === 0) {
        var rows = rowsEl.children;
        for (var i = 0; i < rows.length; i++) {
          var txt = rows[i].textContent || '';
          if (txt.indexOf(q) >= 0) { st.matches.push(i); }
        }
      }
      if (st.matches.length === 0) { window.nterm.noteSearchResult('0', '0'); return; }
      if (dir === 0) { st.idx = 0; }
      else if (dir > 0) { st.idx = (st.idx + 1) % st.matches.length; }
      else { st.idx = (st.idx - 1 + st.matches.length) % st.matches.length; }
      try { t.scrollToLine(st.matches[st.idx]); } catch (err) { }
      window.nterm.noteSearchResult(String(st.matches.length), String(st.idx + 1));
    })();`;
    this.runPageJs(code);
  }

  private jsFocusTerm(): void {
    this.runPageJs('(function(){ var t = window.__ntermTerm; if (t && t.focus) { try { t.focus(); } catch (err) { } } })();');
  }

  /** UI 事件回传（查找计数/复制/导出） */
  private onUiEventMsg(kind: string, msg: string): void {
    if (kind === 'search') {
      const parts = msg.split('|');
      this.findTotal = parseInt(parts[0]) || 0;
      this.findCurrent = parseInt(parts[1]) || 0;
    } else if (kind === 'copied') {
      if (msg.length === 0) {
        this.statusText = mt('mobile.term.copy.empty');
        return;
      }
      try {
        const pb = pasteboard.getSystemPasteboard();
        const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, msg);
        pb.setData(data).then(() => {
          this.statusText = mt('mobile.term.copy.done');
        }).catch((e: Error) => {
          this.statusText = tf('common.clipReadFail', [(e as Error).message]);
        });
      } catch (e) {
        this.statusText = tf('common.clipReadFail', [(e as Error).message]);
      }
    } else if (kind === 'export') {
      this.writeExportFile(msg);
    }
  }

  /** 导出会话输出 → <filesDir>/export/term-<ts>.log */
  private writeExportFile(text: string): void {
    if (text.length === 0) {
      this.statusText = mt('mobile.term.export.empty');
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const dir = `${ctx.filesDir}/export`;
      try {
        fileIo.mkdirSync(dir, true);
      } catch (e) {
        // 已存在时忽略
      }
      const path = `${dir}/term-${Date.now()}.log`;
      const f = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      fileIo.writeSync(f.fd, text);
      fileIo.closeSync(f.fd);
      this.statusText = tf('mobile.term.export.ok', [path]);
      hilog.info(0, TAG, 'term export ok: %{public}s (%{public}d chars)', path, text.length);
    } catch (e) {
      this.statusText = tf('term.error', [(e as Error).message]);
    }
  }

  /* ---------- 顶栏 / 徽章 / 菜单动作 ---------- */

  private currentSessionName(): string {
    if (this.sessions.length > 0) {
      return this.sessions[0].name;
    }
    return mt('mobile.term.title');
  }

  private badgeChar(): string {
    if (this.statusKind === 'conn') {
      return '●';
    }
    if (this.statusKind === 'recon') {
      return '◐';
    }
    if (this.statusKind === 'fp') {
      return '▲';
    }
    return '○';
  }

  private badgeColor(): string {
    if (this.statusKind === 'conn') {
      return '#34d399';
    }
    if (this.statusKind === 'recon') {
      return '#fbbf24';
    }
    if (this.statusKind === 'fp') {
      return '#f87171';
    }
    return '#5f7382';
  }

  private badgeBg(): string {
    if (this.statusKind === 'conn') {
      return '#0f2418';
    }
    if (this.statusKind === 'recon') {
      return '#2a2313';
    }
    if (this.statusKind === 'fp') {
      return '#2a1414';
    }
    return '#101922';
  }

  private onTopBarBack(): void {
    if (this.connected || this.busy) {
      this.bridge.disconnect(); // 终端态返回 = 结束会话回表单（§4.1 语义的单会话适配）
    }
  }

  private onMenuDisconnect(): void {
    this.menuOpen = false;
    this.bridge.disconnect();
  }

  private onMenuReconnect(): void {
    this.menuOpen = false;
    if (this.busy) {
      return;
    }
    if (!this.connected) {
      this.onConnect(); // 复用既有连接路径（重置重连计数、known_hosts 准备等）
    }
  }

  private onFontDelta(delta: number): void {
    const v = this.fontSize + delta;
    if (v < FONT_MIN || v > FONT_MAX) {
      return;
    }
    this.fontSize = v;
    this.pinchBaseFont = v;
    this.jsSetFont(v);
    this.savePref('term.fontSize', v);
  }

  private onSkinPick(key: string): void {
    this.skinKey = key;
    this.jsSetTheme();
    this.savePref('term.skin', key);
    this.subMenu = '';
  }

  private onOpenSftp(): void {
    hilog.info(0, TAG, 'onOpenSftp connected=%{public}s landscape=%{public}s', String(this.connected), String(this.isLandscape));
    if (!this.connected) {
      this.statusText = mt('mobile.term.sftp.needConn');
      return;
    }
    if (this.isLandscape) {
      this.sftpDrawerOpen = true; // 横屏沿用原抽屉
    } else {
      this.refreshXfer();
      this.sftpOverlayOpen = true;
    }
  }

  /* ---------- §6.7 命令面板（⌘）：只调度页面既有方法，不新增功能面 ---------- */

  /** 面板命令清单（文案走 common/i18n.ets 的 mobile.term.palette.*；hint 为图标/快捷键提示） */
  private paletteItems(): PaletteCmd[] {
    return [
      { id: 'sftp', label: t('mobile.term.palette.sftp'), hint: '📁' },
      { id: 'xfer', label: t('mobile.term.palette.xfer'), hint: '⇅' },
      { id: 'copyAll', label: t('mobile.term.palette.copyAll'), hint: '⇪' },
      { id: 'paste', label: t('mobile.term.palette.paste'), hint: '📋' },
      { id: 'ctrlc', label: t('mobile.term.palette.ctrlc'), hint: '^C' },
      { id: 'clear', label: t('mobile.term.palette.clear'), hint: '⌫' },
      { id: 'disconnect', label: t('mobile.term.palette.disconnect'), hint: '⏻' }
    ];
  }

  /** 过滤：名称大小写不敏感包含匹配（空串=全量）；无匹配由调用方渲染「无匹配命令」 */
  private paletteFiltered(): PaletteCmd[] {
    const q: string = this.paletteQuery.trim().toLowerCase();
    const all: PaletteCmd[] = this.paletteItems();
    if (q.length === 0) {
      return all;
    }
    return all.filter((it: PaletteCmd): boolean => it.label.toLowerCase().indexOf(q) >= 0);
  }

  /** 执行一项：先关面板，再走既有动作；SFTP/传输区延迟 60ms 开，避免两个 cover 同帧抢栈 */
  private onPaletteRun(id: string): void {
    this.paletteOpen = false;
    this.paletteQuery = '';
    if (id === 'sftp' || id === 'xfer') {
      setTimeout(() => {
        this.onOpenSftp();
      }, 60);
      return;
    }
    if (id === 'disconnect') {
      this.onMenuDisconnect();
      return;
    }
    if (id === 'clear') {
      this.onMenuClear();
      return;
    }
    if (id === 'copyAll') {
      this.onCopyAllOutput();
      return;
    }
    if (id === 'paste') {
      this.onPalettePaste();
      return;
    }
    if (id === 'ctrlc') {
      this.sendRawB64('\x03');
    }
  }

  /** 复制全部输出：xterm 全缓冲区 → 既有 noteCopiedText 桥（pasteboard 由 onUiEventMsg('copied') 写入） */
  private onCopyAllOutput(): void {
    this.runPageJs('(function(){ var t = window.__ntermTerm; ' +
      'if (!t || !window.nterm || !window.nterm.noteCopiedText) { return; } ' +
      'var b = t.buffer ? t.buffer.active : null; if (!b) { window.nterm.noteCopiedText(\'\'); return; } ' +
      'var lines = []; for (var i = 0; i < b.length; i++) { var l = b.getLine(i); ' +
      'lines.push(l ? l.translateToString(true) : \'\'); } ' +
      'window.nterm.noteCopiedText(lines.join(\'\\n\')); })();');
  }

  /** 粘贴：系统剪贴板 → 既有 sendB64 数据面（UTF-8 编码，与 xterm onData 终态一致） */
  private async onPalettePaste(): Promise<void> {
    try {
      const pb = pasteboard.getSystemPasteboard();
      const data = await pb.getData();
      const txt = data.getPrimaryText();
      if (txt === undefined || txt === null || txt.length === 0) {
        this.statusText = t('common.clipEmpty');
        return;
      }
      const b64enc: util.Base64Helper = new util.Base64Helper();
      this.bridge.sendB64(b64enc.encodeToStringSync(new util.TextEncoder().encodeInto(txt)));
    } catch (e) {
      this.statusText = tf('common.clipReadFail', [(e as Error).message]);
    }
  }

  private onBroadcastToggle(): void {
    if (this.sessions.length <= 1) {
      this.broadcastOn = false;
      this.statusText = mt('mobile.term.broadcast.hint');
      return;
    }
    this.broadcastOn = !this.broadcastOn;
    this.statusText = this.broadcastOn
      ? mt('mobile.term.broadcast.on')
      : mt('mobile.term.broadcast.off');
  }

  private toggleFind(): void {
    this.findOpen = !this.findOpen;
    if (!this.findOpen) {
      this.findTotal = 0;
      this.findCurrent = 0;
      this.lastFindQuery = '';
      this.runPageJs('(function(){ window.__ntermSearchState = null; })();');
    }
  }

  private toggleInputMode(): void {
    this.inputMode = !this.inputMode;
    this.savePref('term.inputMode', this.inputMode);
  }

  private toggleChipsCollapsed(): void {
    this.chipsCollapsed = !this.chipsCollapsed;
    this.savePref('term.chipsCollapsed', this.chipsCollapsed);
  }

  /** chips 点击 / 输入框发送：注入 command+\r（终端行结束 Enter 语义；任务语义"+\n"） */
  private onChipRun(command: string): void {
    this.sendRawB64(`${command}\r`);
  }

  private onFindQuery(q: string): void {
    this.lastFindQuery = q;
    if (this.findThrottleTimer >= 0) {
      clearTimeout(this.findThrottleTimer);
    }
    this.findThrottleTimer = setTimeout(() => {
      this.findThrottleTimer = -1;
      this.jsFind(this.lastFindQuery, 0);
    }, 250);
  }

  /* ---------- chips 管理面板（草稿数组编辑，保存落盘） ---------- */

  private openChipsManager(): void {
    const draft: QuickCmd[] = [];
    for (const c of this.quickCmds) {
      draft.push({ label: c.label, command: c.command });
    }
    this.chipsDraft = draft;
    this.menuOpen = false;
    this.subMenu = 'chips';
  }

  private updateQuickCmd(index: number, label: string, command: string): void {
    if (index < 0 || index >= this.chipsDraft.length) {
      return;
    }
    const upd: QuickCmd = { label: label, command: command };
    const draft: QuickCmd[] = [];
    for (let i = 0; i < this.chipsDraft.length; i++) {
      draft.push(i === index ? upd : this.chipsDraft[i]);
    }
    this.chipsDraft = draft;
  }

  private addQuickCmd(): void {
    const draft: QuickCmd[] = [];
    for (const c of this.chipsDraft) {
      draft.push(c);
    }
    draft.push({ label: mt('mobile.term.chips.labelPh'), command: '' });
    this.chipsDraft = draft;
  }

  private removeQuickCmd(index: number): void {
    if (index < 0 || index >= this.chipsDraft.length) {
      return;
    }
    const draft: QuickCmd[] = [];
    for (let i = 0; i < this.chipsDraft.length; i++) {
      if (i !== index) {
        draft.push(this.chipsDraft[i]);
      }
    }
    this.chipsDraft = draft;
  }

  /** it-s3：排序（dir=-1 上移 / +1 下移），边界位无操作 */
  private moveQuickCmd(index: number, dir: number): void {
    const target = index + dir;
    if (index < 0 || index >= this.chipsDraft.length || target < 0 || target >= this.chipsDraft.length) {
      return;
    }
    const draft: QuickCmd[] = [];
    for (const c of this.chipsDraft) {
      draft.push({ label: c.label, command: c.command });
    }
    const tmp = draft[index];
    draft[index] = draft[target];
    draft[target] = tmp;
    this.chipsDraft = draft;
  }

  private saveChipsDraft(): void {
    const items: QuickCmd[] = [];
    for (const c of this.chipsDraft) {
      if (c.label.trim().length > 0 && c.command.trim().length > 0) {
        items.push({ label: c.label.trim(), command: c.command.trim() });
      }
    }
    this.quickCmds = items;
    this.saveQuickCmds();
    this.subMenu = '';
  }

  /* ---------- 手势（§7 E2）：左右滑切会话 / 双指捏合字号 / 长按复制模式 / 下滑收键盘 / 点击收输入框 ---------- */

  private switchSessionGesture(dir: number): void {
    if (this.sessions.length < 2 || this.onSwitchSession === null) {
      return; // 单会话手势禁用（TabNav 层约定）
    }
    const idx = 0; // 本页自持第 0 个；多会话由 TabNav 注入完整列表
    const next = (idx + dir + this.sessions.length) % this.sessions.length;
    this.onSwitchSession(this.sessions[next].id);
  }

  private onTermPanEnd(e: GestureEvent): void {
    const dx = e.offsetX;
    const dy = e.offsetY;
    if (Math.abs(dx) > 80 && Math.abs(dx) > Math.abs(dy) * 2) {
      this.switchSessionGesture(dx < 0 ? 1 : -1); // 左滑 = 下一个，右滑 = 上一个
      return;
    }
    if (dy > 70 && Math.abs(dy) > Math.abs(dx) * 2) {
      this.hideSoftKeyboard(); // 终端区下滑收起软键盘
    }
  }

  private hideSoftKeyboard(): void {
    // hm-int 集成修正：本 SDK @kit.ArkUI 无 focusControl 导出，收键盘走 WebView blur 兜底
    this.runPageJs('(function(){ if (document.activeElement && document.activeElement.blur) { document.activeElement.blur(); } })();');
  }

  private onPinchStart(): void {
    this.pinchBaseFont = this.fontSize;
  }

  private onPinchUpdate(e: GestureEvent): void {
    const v = Math.round(this.pinchBaseFont * e.scale);
    const clamped = Math.min(FONT_MAX, Math.max(FONT_MIN, v));
    if (clamped !== this.fontSize) {
      this.fontSize = clamped;
      this.fontSizeBadgeVisible = true;
    }
  }

  private onPinchEnd(): void {
    this.pinchBaseFont = this.fontSize;
    this.fontSizeBadgeVisible = false;
    this.jsSetFont(this.fontSize);
    this.savePref('term.fontSize', this.fontSize);
  }

  private onTermLongPress(): void {
    if (this.connected) {
      this.selectionMode = true; // 长按进入选择复制模式（复制条出现）
    }
  }

  private onTermTap(): void {
    if (this.inputMode) {
      this.inputMode = false; // 点击终端区收起输入框
      this.savePref('term.inputMode', false);
    }
    this.jsFocusTerm(); // 聚焦 xterm
  }

  /** 系统返回：终端态断开回表单；表单态交系统默认 */
  onBackPress(): boolean {
    // F-24：返回键先关浮层（SFTP 弹层/菜单/子菜单/会话抽屉），不要顺带断开会话
    if (this.sftpOverlayOpen) {
      this.sftpOverlayOpen = false;
      return true;
    }
    if (this.subMenu !== '') {
      this.subMenu = '';
      return true;
    }
    if (this.menuOpen) {
      this.menuOpen = false;
      return true;
    }
    if (this.sessionDrawerOpen) {
      this.sessionDrawerOpen = false;
      return true;
    }
    if (this.connected || this.busy) {
      this.bridge.disconnect();
      return true;
    }
    return false;
  }

  /* ---------- E4 SFTP 面板动作 ---------- */

  private onSftpLs(): void {
    if (this.sftpBusy) {
      return;
    }
    this.sftpBusy = true;
    this.sftpStatus = t('sftp.loading');
    hilog.info(0, TAG, 'sftp ls begin path=%{public}s', this.sftpPath);
    this.bridge.sftpLs(this.sftpPath).then((raw: string) => {
      this.sftpBusy = false;
      let v: object = JSON.parse(raw) as object;
      if (Array.isArray(v)) {
        const items = v as SftpItem[];
        this.sftpItems = items;
        this.sftpTotal = items.length;
        this.sftpStatus = `✔ ${this.sftpPath} · ${items.length}`;
        this.statusText = tf('sftp.lsOkStatus', [this.sftpPath, String(items.length)]);
        hilog.info(0, TAG, 'sftp ls ok items=%{public}d', items.length);
      } else {
        const err = (v as Record<string, string>)['error'] ?? raw;
        this.sftpItems = [];
        this.sftpTotal = 0;
        this.sftpStatus = `✘ ${err}`;
        hilog.error(0, TAG, 'sftp ls fail: %{public}s', err);
      }
    }).catch((e: Error) => {
      this.sftpBusy = false;
      this.sftpStatus = `✘ ${(e as Error).message}`;
      hilog.error(0, TAG, 'sftp ls throw: %{public}s', (e as Error).message);
    });
  }

  private onSftpDownload(name: string): void {
    if (this.sftpBusy) {
      // E4 自动验收链：ls 尚未完成时延迟重试（避免静默丢弃下载）
      setTimeout(() => { this.onSftpDownload(name); }, 1500);
      return;
    }
    this.sftpBusy = true;
    const base = this.sftpPath.endsWith('/') ? this.sftpPath : `${this.sftpPath}/`;
    const remote = `${base}${name}`;
    this.sftpStatus = `… ${name}`;
    hilog.info(0, TAG, 'sftp dl begin %{public}s', remote);
    this.bridge.sftpDownload(remote).then((r: string) => {
      this.sftpBusy = false;
      if (r.startsWith('OK|')) {
        const parts = r.split('|');
        // P1-7：入队成功只是「已排队」，不再宣称「下载完成」也不再显示 0B；
        // 完成态由任务区/通知给出（与安卓 SftpBrowseScreen 口径一致）。
        this.sftpStatus = `✔ ${t('mobile.term.sftp.enqueued')}`;
        this.statusText = `SFTP ⇣ ${name} → files/sftp/${name}`;
        hilog.info(0, TAG, 'sftp dl queued %{public}s -> %{public}s', remote, parts[1]);
      } else {
        this.sftpStatus = `✘ ${t('sftp.fail')}: ${r.substring(4)}`;
        hilog.error(0, TAG, 'sftp dl fail: %{public}s', r.substring(4));
      }
    }).catch((e: Error) => {
      this.sftpBusy = false;
      this.sftpStatus = `✘ ${t('sftp.fail')}: ${(e as Error).message}`;
      hilog.error(0, TAG, 'sftp dl throw: %{public}s', (e as Error).message);
    });
  }

  /** T1：列本地 <filesDir>/sftp 下的文件（上传候选；上传目标=远端当前路径框） */
  private onSftpLocalList(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const dir = `${ctx.filesDir}/sftp`;
      try {
        fileIo.mkdirSync(dir, true);
      } catch (e) {
        // F-27：目录已存在时 mkdirSync 会抛 File exists，不能让它打断列目录
        hilog.warn(0, TAG, 'mkdir sftp dir: %{public}s', (e as Error).message);
      }
      const names: string[] = fileIo.listFileSync(dir);
      const items: SftpLocalItem[] = [];
      for (const n of names) {
        try {
          const st = fileIo.statSync(`${dir}/${n}`);
          if (!st.isDirectory()) {
            items.push({ name: n, size: st.size });
          }
        } catch (e) {
          // 单个 stat 失败跳过
        }
      }
      items.sort((a: SftpLocalItem, b: SftpLocalItem) => a.name.localeCompare(b.name));
      this.sftpLocalItems = items;
      this.sftpLocalListed = true;
      hilog.info(0, TAG, 'sftp local list: %{public}d file(s)', items.length);
    } catch (e) {
      // 失败可见（F-33）：listFileSync 失败时旧代码只把裸 message 塞进状态条（缺「列本地失败」语义，
      // 且本地列表停留在上一次结果，用户会以为列到的就是当前目录）。现清空列表 + 明确文案 + error 日志。
      const msg: string = (e as Error).message;
      this.sftpLocalItems = [];
      this.sftpLocalListed = false;
      this.sftpStatus = tf('mobile.term.err.localList', [msg]);
      hilog.error(0, TAG, 'sftp local list fail: %{public}s', msg);
    }
  }

  /** T1：上传本地文件到远端当前路径（remote 名 = 本地名） */
  private onSftpUpload(name: string): void {
    const base = this.sftpPath.endsWith('/') ? this.sftpPath : `${this.sftpPath}/`;
    this.doSftpUpload(name, `${base}${name}`);
  }

  /** T1 自动验收链：指定远端全路径上传（远端名可与本地名不同） */
  private onSftpUploadTo(name: string, remoteFullPath: string): void {
    this.doSftpUpload(name, remoteFullPath);
  }

  private doSftpUpload(name: string, remote: string): void {
    if (this.sftpBusy) {
      // 自动验收链：busy 时延迟重试（与下载链一致，避免静默丢弃）
      setTimeout(() => { this.doSftpUpload(name, remote); }, 1500);
      return;
    }
    this.sftpBusy = true;
    this.sftpStatus = `… ${name} ↑`;
    hilog.info(0, TAG, 'sftp up begin %{public}s -> %{public}s', name, remote);
    this.bridge.sftpUpload(name, remote).then((r: string) => {
      this.sftpBusy = false;
      if (r.startsWith('OK|')) {
        // P1-7：同下载——只报「已入队」，不报「上传完成」，不拼 0B。
        this.sftpStatus = `✔ ${t('mobile.term.sftp.enqueued')}`;
        this.statusText = `SFTP ⇡ ${name} → ${remote}`;
        hilog.info(0, TAG, 'sftp ul queued %{public}s -> %{public}s', name, remote);
      } else {
        this.sftpStatus = `✘ ${t('sftp.fail')}: ${r.substring(4)}`;
        hilog.error(0, TAG, 'sftp up fail: %{public}s', r.substring(4));
      }
    }).catch((e: Error) => {
      this.sftpBusy = false;
      this.sftpStatus = `✘ ${t('sftp.fail')}: ${(e as Error).message}`;
      hilog.error(0, TAG, 'sftp up throw: %{public}s', (e as Error).message);
    });
  }

  /**
   * B（v5.3.9）：表单值读取点。形参只有常量字段键，Builder 内按键直接读 @State，
   * 避免 TextInput 的 text 变成按值快照（回填/清空时不刷新）。
   */
  private gwValue(field: string): string {
    if (field === 'gwBase') {
      return this.gwBase;
    }
    if (field === 'gwToken') {
      return this.gwToken;
    }
    if (field === 'gwResource') {
      return this.gwResource;
    }
    if (field === 'gwUser') {
      return this.gwUser;
    }
    if (field === 'gwPass') {
      return this.gwPass;
    }
    return this.keyPass;
  }

  /** B：密码类字段（常量映射，与状态无关）。 */
  private gwSecret(field: string): boolean {
    return field === 'gwToken' || field === 'gwPass' || field === 'keyPass';
  }

  /** B：gwField(label, field, onChange) —— label 为常量文案，值/类型在 Builder 内解析。 */
  @Builder
  gwField(label: string, field: string, onChange: (v: string) => void) {
    Row({ space: 6 }) {
      Text(label).fontSize(12).fontColor('#8aa0b4').width(58)
      TextInput({ text: this.gwValue(field) })
        .fontSize(13).height(34).layoutWeight(1)
        .type(this.gwSecret(field) ? InputType.Password : InputType.Normal)
        .onChange((v: string) => { onChange(v); })
    }
    .width('100%')
    .margin({ top: 5 })
  }

  /** E4/T3 SFTP 面板（竖屏：表单 Scroll 内原位；横屏：右侧抽屉浮层内部自滚动） */
  @Builder
  sftpPanel() {
    Column() {
      Row({ space: 6 }) {
        Text(t('sftp.title')).fontSize(12).fontColor('#34d399').width(58)
        TextInput({ text: this.sftpPath, placeholder: t('sftp.pathPlaceholder') })
          .fontSize(12).height(30).layoutWeight(1)
          .onChange((v: string) => { this.sftpPath = v; })
        Button(t('sftp.ls'))
          .fontSize(11).height(28)
          .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
          .fontColor('#34d399')
          .enabled(!this.sftpBusy)
          .onClick(() => { this.onSftpLs(); })
      }
      .width('100%')
      .margin({ top: 8 })

      if (this.sftpStatus.length > 0) {
        Text(this.sftpStatus)
          .fontSize(10)
          .fontColor(this.sftpStatus.startsWith('✔') ? '#34d399'
            : (this.sftpStatus.startsWith('…') ? '#fbbf24' : '#f87171'))
          .width('100%').margin({ top: 2 }).maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }

      ForEach(this.sftpItems.slice(0, 50), (it: SftpItem) => {
        Row({ space: 6 }) {
          Text(it.isDir ? 'DIR' : '   ').fontSize(10).fontColor('#5f7382').width(30)
          Text(it.name).fontSize(11).fontColor('#c8d6e2').layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(it.isDir ? '' : `${it.size}B`).fontSize(10).fontColor('#5f7382').width(56).textAlign(TextAlign.End)
          if (!it.isDir) {
            Button(t('sftp.download'))
              .fontSize(10).height(24)
              .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
              .fontColor('#34d399')
              .enabled(!this.sftpBusy)
              .onClick(() => { this.onSftpDownload(it.name); })
          }
        }
        .width('100%')
        .margin({ top: 2 })
      }, (it: SftpItem) => `${it.name}:${it.size}`)

      if (this.sftpItems.length === 0 && this.sftpStatus.length === 0) {
        Text(t('sftp.empty')).fontSize(10).fontColor('#5f7382').width('100%').margin({ top: 4 })
      }
      if (this.sftpTotal > 50) {
        Text(`… +${this.sftpTotal - 50}`).fontSize(10).fontColor('#5f7382').width('100%').margin({ top: 2 })
      }

      // ---- T1 本地上传（files/sftp 目录文件 → 远端当前路径） ----
      Row({ space: 6 }) {
        Text(t('sftp.localTitle')).fontSize(11).fontColor('#fbbf24').width(58)
        Button(t('sftp.localList'))
          .fontSize(10).height(24)
          .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
          .fontColor('#fbbf24')
          .enabled(!this.sftpBusy)
          .onClick(() => { this.onSftpLocalList(); })
        Text(`${this.sftpLocalItems.length}`).fontSize(10).fontColor('#5f7382')
      }
      .width('100%')
      .margin({ top: 4 })

      ForEach(this.sftpLocalItems.slice(0, 20), (it: SftpLocalItem) => {
        Row({ space: 6 }) {
          Text('LOC').fontSize(10).fontColor('#fbbf24').width(30)
          Text(it.name).fontSize(11).fontColor('#c8d6e2').layoutWeight(1)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`${it.size}B`).fontSize(10).fontColor('#5f7382').width(56).textAlign(TextAlign.End)
          Button(t('sftp.upload'))
            .fontSize(10).height(24)
            .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
            .fontColor('#fbbf24')
            .enabled(!this.sftpBusy)
            .onClick(() => { this.onSftpUpload(it.name); })
        }
        .width('100%')
        .margin({ top: 2 })
      }, (it: SftpLocalItem) => `loc:${it.name}:${it.size}`)

      if (this.sftpLocalListed && this.sftpLocalItems.length === 0) {
        Text(t('sftp.noLocal')).fontSize(10).fontColor('#5f7382').width('100%').margin({ top: 2 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .constraintSize({ minWidth: '100%' })
  }

  /** 原 POC 主布局降级为 formBlock：表单 Scroll + 状态条（数据面 UI 逐行保留） */
  @Builder
  formBlock() {
    Column() {
      // ---- 表单区（可滚动；横屏 360vp 下 key/ppk 表单较高，Scroll 保 xterm 至少 ~50% 视口，
      //      否则 Web 组件被压扁、xterm 渲染进缝隙——H3-D 实测踩坑） ----
      Scroll() {
        Column() {
      // ---- 连接方式（2.3） ----
      Row({ space: 6 }) {
        Text(t('term.connMode')).fontSize(12).fontColor('#8aa0b4').width(58)
        Button(t('term.direct'))
          .fontSize(12).height(28).layoutWeight(1)
          .backgroundColor(this.mode === 'direct' ? '#123528' : '#101922')
          .borderColor(this.mode === 'direct' ? '#1d5c41' : '#22303d').borderWidth(1)
          .fontColor(this.mode === 'direct' ? '#34d399' : '#8aa0b4')
          .onClick(() => {
            this.mode = 'direct';
            this.statusText = t('term.readyDirect');
            this.statusError = false;
          })
        Button(t('term.gatewayTunnel'))
          .fontSize(12).height(28).layoutWeight(1)
          .backgroundColor(this.mode === 'gateway' ? '#123528' : '#101922')
          .borderColor(this.mode === 'gateway' ? '#1d5c41' : '#22303d').borderWidth(1)
          .fontColor(this.mode === 'gateway' ? '#34d399' : '#8aa0b4')
          .onClick(() => {
            this.mode = 'gateway';
            this.statusText = t('term.readyGateway');
            this.statusError = false;
          })
      }
      .width('100%')

      // ---- H3 认证方式（三选：口令 / 私钥 / PPK；直连与网关共用） ----
      Row({ space: 6 }) {
        Text(t('common.authMethod')).fontSize(12).fontColor('#8aa0b4').width(58)
        Button(t('term.password'))
          .fontSize(12).height(28).layoutWeight(1)
          .backgroundColor(this.authMode === 'password' ? '#123528' : '#101922')
          .borderColor(this.authMode === 'password' ? '#1d5c41' : '#22303d').borderWidth(1)
          .fontColor(this.authMode === 'password' ? '#34d399' : '#8aa0b4')
          .onClick(() => { this.authMode = 'password'; })
        Button(t('term.privateKey'))
          .fontSize(12).height(28).layoutWeight(1)
          .backgroundColor(this.authMode === 'key' ? '#123528' : '#101922')
          .borderColor(this.authMode === 'key' ? '#1d5c41' : '#22303d').borderWidth(1)
          .fontColor(this.authMode === 'key' ? '#34d399' : '#8aa0b4')
          .onClick(() => { this.authMode = 'key'; })
        Button('PPK')
          .fontSize(12).height(28).layoutWeight(1)
          .backgroundColor(this.authMode === 'ppk' ? '#123528' : '#101922')
          .borderColor(this.authMode === 'ppk' ? '#1d5c41' : '#22303d').borderWidth(1)
          .fontColor(this.authMode === 'ppk' ? '#34d399' : '#8aa0b4')
          .onClick(() => { this.authMode = 'ppk'; })
      }
      .width('100%')
      .margin({ top: 6 })

      if (this.mode === 'direct') {
        Row({ space: 6 }) {
          Text(t('term.host')).fontSize(12).fontColor('#8aa0b4').width(34)
          TextInput({ text: this.host })
            .fontSize(13).height(34).layoutWeight(1)
            .onChange((v: string) => { this.host = v; })
          Text(t('term.port')).fontSize(12).fontColor('#8aa0b4').width(34).margin({ left: 6 })
          TextInput({ text: this.portText })
            .fontSize(13).height(34).width(64)
            .type(InputType.NUMBER_DECIMAL)
            .onChange((v: string) => { this.portText = v; })
        }
        .width('100%')
        .margin({ top: 6 })

        Row({ space: 6 }) {
          Text(t('term.user')).fontSize(12).fontColor('#8aa0b4').width(34)
          TextInput({ text: this.user })
            .fontSize(13).height(34).layoutWeight(1)
            .onChange((v: string) => { this.user = v; })
          if (this.authMode === 'password') {
            Text(t('term.passLabel')).fontSize(12).fontColor('#8aa0b4').width(34).margin({ left: 6 })
            TextInput({ text: this.pass })
              .fontSize(13).height(34).width(120)
              .type(InputType.Password)
              .onChange((v: string) => { this.pass = v; })
          } else {
            Text(t('term.passphrase')).fontSize(12).fontColor('#8aa0b4').width(52).margin({ left: 6 })
            TextInput({ text: this.keyPass, placeholder: t('common.optional') })
              .fontSize(13).height(34).width(102)
              .type(InputType.Password)
              .onChange((v: string) => { this.keyPass = v; })
          }
        }
        .width('100%')
        .margin({ top: 6 })

        if (this.authMode !== 'password') {
          // H3/T2 私钥/PPK 粘贴框（PPK v2/v3 支持口令加密——passphrase 由上方口令短语框输入）
          TextArea({ text: this.keyText,
            placeholder: this.authMode === 'ppk' ? t('term.pastePpkPh') : t('term.pasteOpensshPh') })
            .fontSize(11).height(56).layoutWeight(1)
            .onChange((v: string) => { this.keyText = v; })
            .backgroundColor('#101922').borderColor('#22303d').fontColor('#c8d6e2')
            .width('100%')
            .margin({ top: 6 })
          Button(tf('term.pasteClipKey', [this.authMode === 'ppk' ? 'PPK' : t('term.privateKey')]))
            .fontSize(11).height(26).width('100%')
            .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
            .fontColor('#34d399')
            .margin({ top: 4 })
            .onClick(() => { this.pasteKey(); })
        }

        // H3 known_hosts：主机指纹（可选，留空=首次采集并信任）
        Row({ space: 6 }) {
          Text(t('term.fingerprint')).fontSize(12).fontColor('#8aa0b4').width(34)
          TextInput({ text: this.fpText, placeholder: t('term.fpPlaceholder') })
            .fontSize(11).height(30).layoutWeight(1)
            .onChange((v: string) => { this.fpText = v; })
        }
        .width('100%')
        .margin({ top: 6 })
        if (this.fpHint.length > 0) {
          Text(this.fpHint).fontSize(10).fontColor('#5f7382').width('100%').margin({ top: 2 })
        }
      } else {
        if (this.isLandscape) {
          // 横屏：网关表单两列网格（Row 双 Column layoutWeight(1)），压缩纵向占高给 xterm
          Row({ space: 14 }) {
            Column() {
              this.gwField(t('gw.baseLabel'), 'gwBase', (v: string) => { this.gwBase = v; })
              this.gwField('Token', 'gwToken', (v: string) => { this.gwToken = v; })
              this.gwField(t('cfg.resourceLabelFull'), 'gwResource', (v: string) => { this.gwResource = v; })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Column() {
              this.gwField(t('term.sshUser'), 'gwUser', (v: string) => { this.gwUser = v; })
              if (this.authMode === 'password') {
                this.gwField(t('term.sshPass'), 'gwPass', (v: string) => { this.gwPass = v; })
              } else {
                this.gwField(t('term.passphrase'), 'keyPass', (v: string) => { this.keyPass = v; })
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        } else {
          this.gwField(t('gw.baseLabel'), 'gwBase', (v: string) => { this.gwBase = v; })
          this.gwField('Token', 'gwToken', (v: string) => { this.gwToken = v; })
          this.gwField(t('cfg.resourceLabelFull'), 'gwResource', (v: string) => { this.gwResource = v; })
          this.gwField(t('term.sshUser'), 'gwUser', (v: string) => { this.gwUser = v; })
          if (this.authMode === 'password') {
            this.gwField(t('term.sshPass'), 'gwPass', (v: string) => { this.gwPass = v; })
          } else {
            this.gwField(t('term.passphrase'), 'keyPass', (v: string) => { this.keyPass = v; })
          }
        }
        if (this.authMode !== 'password') {
          // H3/T2 网关模式同样支持私钥/PPK（sshKey 参数直通 russh；PPK 支持口令加密）
          TextArea({ text: this.keyText,
            placeholder: this.authMode === 'ppk' ? t('term.pastePpkPh') : t('term.pasteOpensshPh') })
            .fontSize(11).height(52).layoutWeight(1)
            .onChange((v: string) => { this.keyText = v; })
            .backgroundColor('#101922').borderColor('#22303d').fontColor('#c8d6e2')
            .width('100%')
            .margin({ top: 6 })
          Button(tf('term.pasteClipKey', [this.authMode === 'ppk' ? 'PPK' : t('term.privateKey')]))
            .fontSize(11).height(26).width('100%')
            .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
            .fontColor('#34d399')
            .margin({ top: 4 })
            .onClick(() => { this.pasteKey(); })
        }
      }

      // ---- E4 SFTP 面板（直连/网关共用同一会话；T3：竖屏原位在表单 Scroll 末尾，
      //      横屏移入右侧抽屉浮层（build 尾部），不再挤占表单 Scroll 高度 ----
      if (this.connected && !this.isLandscape) {
        this.sftpPanel()
      }

      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .constraintSize({ minWidth: '100%' })
      }
      .width('100%')
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
      .constraintSize({ maxHeight: '40%' })

      // ---- 状态条 + 连接/断开 ----
      Row({ space: 8 }) {
        Circle({ width: 9, height: 9 })
          .fill(this.connected ? '#34d399' : (this.busy ? '#fbbf24' : '#f87171'))
        Text(this.statusText)
          .fontSize(12)
          .fontColor(this.statusError ? '#f87171' : (this.statusWarn ? '#fbbf24' : '#c8d6e2'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.isLandscape && this.connected) {
          // T3：横屏 SFTP 面板入口（抽屉开关；竖屏面板仍在表单 Scroll 内原位）
          Button(this.sftpDrawerOpen ? '✕' : t('sftp.title'))
            .fontSize(11).height(30)
            .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
            .fontColor('#fbbf24')
            .enabled(!this.busy)
            .onClick(() => { this.sftpDrawerOpen = !this.sftpDrawerOpen; })
        }
        Button(this.connected ? t('common.disconnect') : t('common.connect'))
          .fontSize(12).height(30)
          .backgroundColor(this.connected ? '#101922' : '#123528')
          .borderColor(this.connected ? '#22303d' : '#1d5c41')
          .borderWidth(1)
          .fontColor(this.connected ? '#f87171' : '#34d399')
          .enabled(!this.busy)
          .onClick(() => {
            if (this.connected) {
              this.bridge.disconnect();
            } else {
              this.onConnect();
            }
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .margin({ top: 8 })
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 6 })
    .alignItems(HorizontalAlign.Start)
  }

  /** xterm WebView（数据面常驻实例；__ntermTerm hook 注入 + UI 回传 methodList） */
  @Builder
  termWeb() {
      // ---- xterm 终端（H2 数据面） ----
      Web({ src: $rawfile('nterm/index.html'), controller: this.controller })
        .javaScriptProxy({
          object: this.bridge,
          name: 'nterm',
          methodList: ['connect', 'disconnect', 'sendB64', 'size', 'ping', 'noteSearchResult', 'noteCopiedText', 'noteExportText'],
          controller: this.controller
        })
        .javaScriptProxy({
          object: this.uiLang,
          name: 'uilang',
          methodList: ['getLang'],
          controller: this.controller
        })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(true)
        .javaScriptOnDocumentStart([{ script: NTERM_HOOK_JS, scriptRules: [] }])
        .onPageEnd(() => { this.applyTermUiToWeb(); })
        .backgroundColor(Color.Black)
        .width('100%')
        .height('100%') // 在手势 Stack 内由外层 layoutWeight(1) 提供高度，Web 铺满
  }

  /** §6.3 新主布局：顶栏/黄条/查找条 + 表单|终端 + chips/辅助键条/输入条 + 浮层 Stack */
  build() {
    Stack() {
    Column() {
      this.termTopBar()

      if (this.statusKind === 'recon') {
        this.reconnectBanner()
      }
      if (this.selectionMode) {
        this.copyBar()
      }
      if (this.findOpen) {
        this.findRow()
      }

      if (!this.connected && !this.busy) {
        this.formBlock()
      }

      // 终端区手势（§7 E2）：与 Web 触摸并行不互斥
      Stack() {
        this.termWeb()
      }
      .width('100%')
      .layoutWeight(1)
      .parallelGesture(PanGesture({ fingers: 1, direction: PanDirection.All, distance: 24 })
        .onActionEnd((e: GestureEvent) => { this.onTermPanEnd(e); }))
      .parallelGesture(PinchGesture({ fingers: 2 })
        .onActionStart(() => { this.onPinchStart(); })
        .onActionUpdate((e: GestureEvent) => { this.onPinchUpdate(e); })
        .onActionEnd(() => { this.onPinchEnd(); }))
      .parallelGesture(LongPressGesture({ duration: 500, repeat: false })
        .onAction(() => { this.onTermLongPress(); }))
      .parallelGesture(TapGesture({ count: 1 })
        .onAction(() => { this.onTermTap(); }))

      if (this.connected) {
        QuickChips({
          chips: this.quickCmds,
          collapsed: this.chipsCollapsed,
          titleLabel: mt('mobile.term.chips.title'),
          onRun: (cmd: string): void => { this.onChipRun(cmd); },
          onManage: (): void => { this.openChipsManager(); },
          onToggle: (): void => { this.toggleChipsCollapsed(); }
        })
        ExtraKeysBar({
          onSeq: (seq: string): void => { this.sendRawB64(seq); }
        })
        if (this.inputMode) {
          TermInputBar({
            placeholder: mt('mobile.term.input.placeholder'),
            sendLabel: mt('mobile.term.input.send'),
            onSend: (text: string): void => { this.onChipRun(text); },
            onClose: (): void => { this.toggleInputMode(); }
          })
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0a0f14')

    // ---- T3 横屏 SFTP 抽屉：右侧 42% 宽浮层（不挤占表单 Scroll 与 xterm；面板内部滚动） ----
    if (this.isLandscape && this.connected && this.sftpDrawerOpen) {
      Column() {
        Row({ space: 6 }) {
          Text(t('sftp.title')).fontSize(13).fontWeight(FontWeight.Medium).fontColor('#34d399').layoutWeight(1)
          Button('✕')
            .fontSize(12).height(26).width(34)
            .backgroundColor('#101922').borderColor('#22303d').borderWidth(1)
            .fontColor('#f87171')
            .onClick(() => { this.sftpDrawerOpen = false; })
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 10 })

        Scroll() {
          this.sftpPanel()
        }
        .width('100%')
        .align(Alignment.Top)
        .scrollBar(BarState.Auto)
        .layoutWeight(1)
        .padding({ left: 10, right: 10, bottom: 10 })
      }
      .width('42%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)
      .backgroundColor('#0d151d')
      .border({ width: { left: 1 }, color: { left: '#1b2833' } })
    }

    // ---- §6.3 UI 浮层：会话抽屉 / 溢出菜单 / 字号 / 皮肤 / chips 管理 / SFTP 覆盖 / 字号角标 ----
    if (this.sessionDrawerOpen) {
      this.drawerOverlay()
    }
    if (this.menuOpen) {
      this.menuOverlay()
    }
    if (this.subMenu === 'font') {
      this.fontOverlay()
    }
    if (this.subMenu === 'skin') {
      this.skinOverlay()
    }
    if (this.subMenu === 'chips') {
      this.chipsOverlay()
    }
    if (this.sftpOverlayOpen && this.connected && !this.isLandscape) {
      this.sftpOverlay()
    }
    if (this.fontSizeBadgeVisible) {
      this.fontSizeBadge()
    }
    }
    .alignContent(Alignment.TopStart)
  }

  /* ================= §6.3 顶栏 / 黄条 / 查找 / 复制条 Builder ================= */

  /** 顶栏（§6.3）：返回 · 会话▾ · 名称 · 状态徽章 · 广播 · 查找 · 溢出菜单 */
  @Builder
  termTopBar() {
    Row({ space: 8 }) {
      Row() {
        Text('←')
          .fontSize(17).fontColor('#c8d6e2').textAlign(TextAlign.Center)
      }
      .width(30).height(36).justifyContent(FlexAlign.Center)
      .onClick(() => { this.onTopBarBack(); })
      Row() {
        Text('▾')
          .fontSize(15).fontColor('#34d399').textAlign(TextAlign.Center)
      }
      .width(24).height(36).justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.sessionDrawerOpen = !this.sessionDrawerOpen;
        this.menuOpen = false;
      })
      Text(this.currentSessionName())
        .fontSize(14).fontWeight(FontWeight.Medium).fontColor('#e6eef5')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      // 状态徽章：●绿 / ◐黄(n/5) / ○灰 / ▲红（§6.3 状态语言；固定宽不与文本抢位 §5.5）
      Row({ space: 3 }) {
        Text(this.badgeChar()).fontSize(11).fontColor(this.badgeColor())
        if (this.statusKind === 'recon' && this.reconnectAttemptN > 0) {
          Text(`${this.reconnectAttemptN}/${this.reconnectTotal}`)
            .fontSize(10).fontColor('#fbbf24')
        }
      }
      .width(this.statusKind === 'recon' ? 62 : 26)
      .height(24)
      .borderRadius(12)
      .backgroundColor(this.badgeBg())
      .alignItems(VerticalAlign.Center)
      .justifyContent(FlexAlign.Center)
      Row() {
        Text('📢')
          .fontSize(13).fontColor(this.broadcastOn ? '#34d399' : '#8aa0b4').textAlign(TextAlign.Center)
      }
      .width(30).height(36).justifyContent(FlexAlign.Center)
      .onClick(() => { this.onBroadcastToggle(); })
      Row() {
        Text('⌕')
          .fontSize(15).fontColor(this.findOpen ? '#34d399' : '#8aa0b4').textAlign(TextAlign.Center)
      }
      .width(26).height(36).justifyContent(FlexAlign.Center)
      .onClick(() => { this.toggleFind(); })
      Row() {
        Text('📁')
          .fontSize(14).fontColor('#fbbf24').textAlign(TextAlign.Center)
      }
      .width(28).height(36).justifyContent(FlexAlign.Center)
      .onClick(() => { this.onOpenSftp(); })
      .bindContentCover($$this.sftpOverlayOpen, this.sftpSheet(), { modalTransition: ModalTransition.DEFAULT })
      // F-31：真机上 Text.onClick 常不触发（同 F-19），入口包进 Row 才可靠
      Row() {
        Text('⌘')
          .fontSize(14).fontColor(this.paletteOpen ? '#34d399' : '#8aa0b4').textAlign(TextAlign.Center)
      }
      .width(28).height(36).justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.paletteQuery = '';
        this.paletteOpen = true;
      })
      .bindContentCover($$this.paletteOpen, this.paletteSheet(), { modalTransition: ModalTransition.DEFAULT })
      Row() {
        Text('⋮')
          .fontSize(15).fontColor('#c8d6e2').textAlign(TextAlign.Center)
      }
      .width(26).height(36).justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.menuOpen = !this.menuOpen;
        this.subMenu = '';
        this.sessionDrawerOpen = false;
      })
    }
    .width('100%')
    .height(46)
    .padding({ left: 6, right: 8 })
    .backgroundColor('#0d151d')
    .border({ width: { bottom: 1 }, color: { bottom: '#1b2833' } })
    .alignItems(VerticalAlign.Center)
  }

  /** 重连黄条：动态倒计时（s）+ 原因文案 + 手动取消（退避 1/2/4/8/16s ×5 保留） */
  @Builder
  reconnectBanner() {
    Row({ space: 8 }) {
      Text('◐').fontSize(12).fontColor('#fbbf24')
      Text(this.countdownSec >= 0 ? `${this.countdownSec}s` : '…')
        .fontSize(12).fontColor('#fbbf24').width(34)
      Text(this.statusText)
        .fontSize(11).fontColor('#fbbf24')
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
      Button(mt('mobile.term.reconnect.cancel'))
        .fontSize(11).height(28)
        .backgroundColor('#2a2313').borderColor('#fbbf24').borderWidth(1).fontColor('#fbbf24')
        .onClick(() => { this.bridge.cancelReconnect(); })
    }
    .width('100%')
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .backgroundColor('#2a2313')
    .alignItems(VerticalAlign.Center)
  }

  /** 复制模式条（长按终端进入）：复制所选（xterm selection → pasteboard）/ 退出 */
  @Builder
  copyBar() {
    Row({ space: 8 }) {
      Text('⇱').fontSize(13).fontColor('#34d399')
      Blank()
      Button(mt('mobile.term.copy.copySel'))
        .fontSize(12).height(30)
        .backgroundColor('#123528').borderColor('#1d5c41').borderWidth(1).fontColor('#34d399')
        .onClick(() => { this.onCopySelected(); })
      Button(mt('mobile.term.copy.exit'))
        .fontSize(12).height(30)
        .backgroundColor('#101922').borderColor('#22303d').borderWidth(1).fontColor('#8aa0b4')
        .onClick(() => { this.selectionMode = false; })
    }
    .width('100%')
    .height(38)
    .padding({ left: 10, right: 10 })
    .backgroundColor('#0d151d')
    .border({ width: { bottom: 1 }, color: { bottom: '#1b2833' } })
    .alignItems(VerticalAlign.Center)
  }

  /** 查找条（顶栏 ⌕ 展开）：注入 DOM 扫描 + scrollToLine，计数桥回传 */
  @Builder
  findRow() {
    TermFindBar({
      total: this.findTotal,
      current: this.findCurrent,
      placeholder: mt('mobile.term.find.placeholder'),
      onQuery: (q: string): void => { this.onFindQuery(q); },
      onNav: (dir: number): void => { this.jsFind(this.lastFindQuery, dir); },
      onClose: (): void => { this.toggleFind(); }
    })
  }

  /* ================= §6.3 浮层 Builder ================= */

  /** 会话切换抽屉（▾ 下拉）：活跃会话卡片 + 新建连接快捷位 */
  @Builder
  drawerOverlay() {
    Column() {
      Row().width('100%').height(46) // 顶栏占位
      Column() {
        SessionDrawer({
          sessions: this.sessions,
          currentId: this.currentSessionId,
          newConnLabel: mt('mobile.term.drawer.newConn'),
          onSelect: (id: string): void => {
            this.sessionDrawerOpen = false;
            if (id !== this.currentSessionId && this.onSwitchSession !== null) {
              this.onSwitchSession(id);
            }
          },
          onCreate: (): void => {
            this.sessionDrawerOpen = false;
            if (this.onCreateSession !== null) {
              this.onCreateSession();
            } else if (this.connected || this.busy) {
              this.bridge.disconnect(); // 单会话：新建 = 断开回表单
            }
          }
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
      .hitTestBehavior(HitTestMode.Block)
      Column()
        .layoutWeight(1)
        .width('100%')
        .onClick(() => { this.sessionDrawerOpen = false; })
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * B（v5.3.9）：菜单项颜色唯一读取点。形参只收常量色键（'danger'/'success'/'warn'/'muted'/
   * 'inputMode'），状态派生色在 Builder 内解析（inputMode 需要跟随输入框模式刷新）。
   */
  private menuColor(key: string): string {
    if (key === 'danger') {
      return '#f87171';
    }
    if (key === 'success') {
      return '#34d399';
    }
    if (key === 'warn') {
      return '#fbbf24';
    }
    if (key === 'inputMode') {
      return this.inputMode ? '#34d399' : '#8aa0b4';
    }
    return '#8aa0b4';
  }

  /** B：menuItem(label, colorKey, action) —— label 为常量文案，色值改为 Builder 内按键解析。 */
  @Builder
  menuItem(label: string, colorKey: string, action: () => void) {
    // 鸿蒙坑位：菜单项点击必须挂在容器上（Text.onClick 在 @Builder 弹层内常不触发）
    Row() {
      Text(label)
        .fontSize(13)
        .fontColor(this.menuColor(colorKey))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
    }
    .width('100%')
    .height(48)
    .padding({ left: 12, right: 12 })
    .onClick(() => { action(); })
  }

  /** 溢出菜单（⋮）：断开/重连/复制模式/清屏/字号/皮肤/SFTP/导出输出/输入框模式 */
  @Builder
  menuOverlay() {
    Column() {
      Row().width('100%').height(46) // 顶栏占位
        .onClick(() => { this.menuOpen = false; })
      Row() {
        Blank()
        Column({ space: 2 }) {
          this.menuItem(mt('mobile.term.menu.disconnect'), 'danger', (): void => { this.onMenuDisconnect(); })
          this.menuItem(mt('mobile.term.menu.reconnect'), 'success', (): void => { this.onMenuReconnect(); })
          this.menuItem(mt('mobile.term.menu.copyMode'), 'muted', (): void => {
            this.menuOpen = false;
            this.selectionMode = true;
          })
          this.menuItem(mt('mobile.term.menu.clear'), 'muted', (): void => {
            this.menuOpen = false;
            this.onMenuClear();
          })
          this.menuItem(mt('mobile.term.menu.font'), 'muted', (): void => {
            this.menuOpen = false;
            this.subMenu = 'font';
          })
          this.menuItem(mt('mobile.term.menu.skin'), 'muted', (): void => {
            this.menuOpen = false;
            this.subMenu = 'skin';
          })
          this.menuItem(mt('mobile.term.menu.sftp'), 'warn', (): void => {
            this.menuOpen = false;
            this.onOpenSftp();
          })
          this.menuItem(mt('mobile.term.menu.export'), 'muted', (): void => {
            this.menuOpen = false;
            this.onExportOutput();
          })
          this.menuItem(mt('mobile.term.menu.inputMode'), 'inputMode', (): void => {
            this.menuOpen = false;
            this.toggleInputMode();
          })
        }
        .width(200)
        .padding(6)
        .borderRadius(12)
        .backgroundColor('#0d151d')
        .border({ width: 1, color: '#22303d' })
        .shadow({ radius: 16, color: 'rgba(0,0,0,0.55)', offsetY: 4 })
        .hitTestBehavior(HitTestMode.Block)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding({ left: 12, right: 10 })
      .layoutWeight(1)
      .alignItems(VerticalAlign.Top)
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 字号面板（12~24，±/默认；preferences 'term.fontSize'） */
  @Builder
  fontOverlay() {
    Column() {
      Column({ space: 12 }) {
        Row({ space: 8 }) {
          Text(mt('mobile.term.font.title'))
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor('#e6eef5').layoutWeight(1)
          Row() {
            Text('✕').fontSize(13).fontColor('#8aa0b4').textAlign(TextAlign.Center)
          }
          .width(28).height(36).justifyContent(FlexAlign.Center)
          .onClick(() => { this.subMenu = ''; })
        }
        .width('100%')

        Row({ space: 12 }) {
          Button('−')
            .fontSize(16).width(44).height(40)
            .backgroundColor('#101922').borderColor('#22303d').borderWidth(1).fontColor('#e6eef5')
            .onClick(() => { this.onFontDelta(-1); })
          Text(`${this.fontSize}`)
            .fontSize(18).fontColor('#34d399').width(44).textAlign(TextAlign.Center)
          Button('+')
            .fontSize(16).width(44).height(40)
            .backgroundColor('#101922').borderColor('#22303d').borderWidth(1).fontColor('#e6eef5')
            .onClick(() => { this.onFontDelta(1); })
          Button(mt('mobile.term.font.reset'))
            .fontSize(12).height(40)
            .backgroundColor('#101922').borderColor('#22303d').borderWidth(1).fontColor('#8aa0b4')
            .onClick(() => {
              this.fontSize = FONT_DEFAULT;
              this.pinchBaseFont = FONT_DEFAULT;
              this.jsSetFont(FONT_DEFAULT);
              this.savePref('term.fontSize', FONT_DEFAULT);
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
      }
      .width(300)
      .padding(14)
      .borderRadius(12)
      .backgroundColor('#0d151d')
      .border({ width: 1, color: '#22303d' })
      .hitTestBehavior(HitTestMode.Block)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('rgba(0,0,0,0.45)')
    .onClick(() => { this.subMenu = ''; })
  }

  /** 皮肤面板（Dracula/纯黑/Solarized/浅色/Matrix；xterm theme 注入 + preferences 持久化） */
  @Builder
  skinOverlay() {
    Column() {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text(mt('mobile.term.skin.title'))
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor('#e6eef5').layoutWeight(1)
          Row() {
            Text('✕').fontSize(13).fontColor('#8aa0b4').textAlign(TextAlign.Center)
          }
          .width(28).height(36).justifyContent(FlexAlign.Center)
          .onClick(() => { this.subMenu = ''; })
        }
        .width('100%')

        ForEach(TERM_SKINS, (s: TermSkin) => {
          Row({ space: 10 }) {
            Text(this.skinKey === s.key ? '●' : '○')
              .fontSize(12).fontColor('#34d399').width(18).textAlign(TextAlign.Center)
            Row() {
              Text('Aa')
                .fontSize(13)
                .fontColor(s.theme['foreground'] ?? '#e6eef5')
            }
            .justifyContent(FlexAlign.Center)
            .width(44)
            .height(28)
            .borderRadius(6)
            .backgroundColor(s.theme['background'] ?? '#000000')

            Text(mt(`mobile.term.skin.${s.key}`))
              .fontSize(13)
              .fontColor(this.skinKey === s.key ? '#34d399' : '#c8d6e2')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
          .height(44)
          .padding({ left: 10, right: 10 })
          .borderRadius(10)
          .backgroundColor(this.skinKey === s.key ? '#123528' : '#101922')
          .onClick(() => { this.onSkinPick(s.key); })
        }, (s: TermSkin) => s.key)
      }
      .width(300)
      .padding(14)
      .borderRadius(12)
      .backgroundColor('#0d151d')
      .border({ width: 1, color: '#22303d' })
      .hitTestBehavior(HitTestMode.Block)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('rgba(0,0,0,0.45)')
    .onClick(() => { this.subMenu = ''; })
  }

  /** chips 管理面板（长按 chips / ▸ 进入；label+command 草稿编辑，保存落盘） */
  @Builder
  chipsOverlay() {
    Column() {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text(mt('mobile.term.chips.manage'))
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor('#e6eef5').layoutWeight(1)
          Row() {
            Text('✕').fontSize(13).fontColor('#8aa0b4').textAlign(TextAlign.Center)
          }
          .width(28).height(36).justifyContent(FlexAlign.Center)
          .onClick(() => { this.subMenu = ''; })
        }
        .width('100%')

        Scroll() {
          Column({ space: 6 }) {
            ForEach(this.chipsDraft, (c: QuickCmd, idx: number) => {
              Row({ space: 6 }) {
                TextInput({ text: c.label, placeholder: mt('mobile.term.chips.labelPh') })
                  .fontSize(12).height(34).width(96)
                  .backgroundColor('#101922').borderColor('#22303d').fontColor('#c8d6e2')
                  .onChange((v: string) => { this.updateQuickCmd(idx, v, c.command); })
                TextInput({ text: c.command, placeholder: mt('mobile.term.chips.cmdPh') })
                  .fontSize(12).height(34).layoutWeight(1)
                  .backgroundColor('#101922').borderColor('#22303d').fontColor('#c8d6e2')
                  .onChange((v: string) => { this.updateQuickCmd(idx, c.label, v); })
                Row() {
                  Text('↑')
                    .fontSize(12).fontColor('#8aa0b4').textAlign(TextAlign.Center)
                }
                .width(24).height(36).justifyContent(FlexAlign.Center)
                .onClick(() => { this.moveQuickCmd(idx, -1); })
                Row() {
                  Text('↓')
                    .fontSize(12).fontColor('#8aa0b4').textAlign(TextAlign.Center)
                }
                .width(24).height(36).justifyContent(FlexAlign.Center)
                .onClick(() => { this.moveQuickCmd(idx, 1); })
                Row() {
                  Text('✕')
                    .fontSize(12).fontColor('#f87171').textAlign(TextAlign.Center)
                }
                .width(24).height(36).justifyContent(FlexAlign.Center)
                .onClick(() => { this.removeQuickCmd(idx); })
              }
              .width('100%')
            }, (c: QuickCmd, idx: number) => `${idx}`)
            if (this.chipsDraft.length === 0) {
              Text(mt('mobile.term.chips.empty'))
                .fontSize(11).fontColor('#5f7382').width('100%')
            }
          }
          .width('100%')
        }
        .width('100%')
        .align(Alignment.Top)
        .scrollBar(BarState.Auto)
        .constraintSize({ maxHeight: 320 })

        Row({ space: 8 }) {
          Button(`+ ${mt('mobile.term.chips.add')}`)
            .fontSize(12).height(32).layoutWeight(1)
            .backgroundColor('#101922').borderColor('#22303d').borderWidth(1).fontColor('#34d399')
            .onClick(() => { this.addQuickCmd(); })
          Button(mt('mobile.term.chips.save'))
            .fontSize(12).height(32).layoutWeight(1)
            .backgroundColor('#123528').borderColor('#1d5c41').borderWidth(1).fontColor('#34d399')
            .onClick(() => { this.saveChipsDraft(); })
        }
        .width('100%')
      }
      .width(320)
      .padding(14)
      .borderRadius(12)
      .backgroundColor('#0d151d')
      .border({ width: 1, color: '#22303d' })
      .hitTestBehavior(HitTestMode.Block)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('rgba(0,0,0,0.45)')
    .onClick(() => { this.subMenu = ''; })
  }

  /** §6.7 命令面板：系统内容弹层（bindContentCover，同 sftpSheet 写法，不塞进 Column 流式布局） */
  @Builder
  paletteSheet() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text(t('mobile.term.palette.title'))
          .fontSize(13).fontWeight(FontWeight.Medium).fontColor('#34d399').layoutWeight(1)
        Row() {
          Text('✕')
            .fontSize(16).fontColor('#c8d6e2')
            .height(44).textAlign(TextAlign.Center)
        }
        .width(44).height(44).justifyContent(FlexAlign.Center)
        .onClick(() => { this.paletteOpen = false; })
      }
      .width('100%')
      TextInput({ text: this.paletteQuery, placeholder: t('mobile.term.palette.ph') })
        .height(40)
        .fontSize(13)
        .fontColor('#e6eef5')
        .placeholderColor('#6b7b8a')
        .backgroundColor('#101922')
        .borderRadius(8)
        .padding({ left: 10, right: 10 })
        .onChange((v: string) => { this.paletteQuery = v; })
      Scroll() {
        Column({ space: 2 }) {
          // 鸿蒙坑位：列表项必须 Row{Text}.onClick（Text 自身 onClick 在真机常不触发）
          ForEach(this.paletteFiltered(), (it: PaletteCmd) => {
            Row() {
              Text(it.label)
                .fontSize(13).fontColor('#e6eef5')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text(it.hint).fontSize(12).fontColor('#8aa0b4')
            }
            .width('100%')
            .height(44)
            .padding({ left: 10, right: 10 })
            .border({ width: { bottom: 1 }, color: { bottom: '#16212b' } })
            .onClick(() => { this.onPaletteRun(it.id); })
          }, (it: PaletteCmd) => it.id)
          if (this.paletteFiltered().length === 0) {
            Text(t('mobile.term.palette.empty'))
              .fontSize(12).fontColor('#6b7b8a')
              .width('100%').height(44)
              .padding({ left: 10 })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%').align(Alignment.Top).scrollBar(BarState.Auto).layoutWeight(1)
    }
    .width('100%').height('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 10 })
    .backgroundColor('#0d151d')
    .alignItems(HorizontalAlign.Start)
  }

  /** F-20 正解：SFTP 面板用系统内容弹层（bindContentCover），彻底脱离 Column 流式布局 */
  @Builder
  sftpSheet() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text(t('sftp.title'))
          .fontSize(13).fontWeight(FontWeight.Medium).fontColor('#34d399').layoutWeight(1)
        Row() {
          Text('✕')
            .fontSize(16).fontColor('#c8d6e2')
            .height(44).textAlign(TextAlign.Center)
        }
        .width(44).height(44).justifyContent(FlexAlign.Center)
        .onClick(() => { this.sftpOverlayOpen = false; })
      }
      .width('100%')
      Scroll() {
        Column() { this.sftpPanel() }.width('100%').alignItems(HorizontalAlign.Start)
      }
      .width('100%').align(Alignment.Top).scrollBar(BarState.Auto).layoutWeight(1)
      // F-25：终端路由到不了底部「传输」Tab —— 队列与暂停/继续在这里给
      this.xferSection()
    }
    .width('100%').height('100%')
    .padding({ left: 10, right: 10, top: 8, bottom: 10 })
    .backgroundColor('#0d151d')
    .alignItems(HorizontalAlign.Start)
  }

  /** F-25：SFTP 弹层内的传输任务区（进度 + 暂停/继续/取消），替代不可达的「传输」Tab */
  @Builder
  xferSection() {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text(t('mobile.transfer.title'))
          .fontSize(13).fontWeight(FontWeight.Medium).fontColor('#fbbf24').layoutWeight(1)
        Row() {
          Text(t('mobile.transfer.refresh')).fontSize(12).fontColor('#8aa0b4')
        }
        .width(64).height(36)
        .justifyContent(FlexAlign.Center)
        .onClick(() => {
          this.xferTick = this.xferTick + 1;
          this.refreshXfer();
        })
      }
      .width('100%')

      ForEach(this.xferTasks, (it: XferTask) => {
        Row({ space: 8 }) {
          Text(`${it.direction === 'down' ? '↓' : '↑'} ${it.name}`)
            .fontSize(12).fontColor('#e6eef5').maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
          Text(`${it.progress}% · ${this.fmtB(it.transferred)}/${this.fmtB(it.total)}`)
            .fontSize(11).fontColor(it.state === XferState.Error ? '#f87171' : '#8aa0b4')
            .maxLines(1)
          if (it.state === XferState.Running || it.state === XferState.Queued) {
            // P1-10：Queued 行不再渲染「继续」（resume() 只处理 Paused → 点了零状态变化），
            // 改为「暂停」：TransferHub.pause() 对 Queued 直接置 Paused，按钮必有效果。
            Row() {
              Text(t('mobile.transfer.actPause')).fontSize(11).fontColor('#fbbf24')
            }
            .width(52).height(36).justifyContent(FlexAlign.Center)
            .onClick(() => { TransferHub.pause(it.id); this.refreshXfer(); })
          }
          if (it.state === XferState.Paused) {
            Row() {
              Text(t('mobile.transfer.actResume')).fontSize(11).fontColor('#34d399')
            }
            .width(52).height(36).justifyContent(FlexAlign.Center)
            .onClick(() => { TransferHub.resume(it.id); this.refreshXfer(); })
          }
          // P1-10：取消只对「可取消」的三态给入口；Error/Done/Canceled 上 cancel() 无效果，
          // 不再渲染成点了没反应的死按钮（失败任务请到「传输」页重试/移除）。
          if (it.state === XferState.Running || it.state === XferState.Queued
            || it.state === XferState.Paused) {
            Row() {
              Text(t('mobile.transfer.actCancel')).fontSize(11).fontColor('#8aa0b4')
            }
            .width(52).height(36).justifyContent(FlexAlign.Center)
            .onClick(() => { TransferHub.cancel(it.id); this.refreshXfer(); })
          }
        }
        .width('100%').padding({ top: 2, bottom: 2 })
      }, (it: XferTask) => `${it.id}-${it.state}-${it.progress}`)

      if (this.xferTasks.length === 0) {
        Text(t('mobile.transfer.empty')).fontSize(11).fontColor('#6b7b8a').width('100%')
          .maxLines(2)
      }
    }
    .width('100%')
    .padding(8)
    .borderRadius(10)
    .backgroundColor('#101922')
    .alignItems(HorizontalAlign.Start)
    .visibility(this.xferTick >= 0 ? Visibility.Visible : Visibility.Visible)
  }

  /** F-25b：拉一次任务快照（刷新按钮与打开弹层时调用） */
  private refreshXfer(): void {
    this.xferTasks = TransferHub.all();
    hilog.info(0, TAG, 'xfer snapshot n=%{public}d tick=%{public}d',
      this.xferTasks.length, this.xferTick);
  }

  private fmtB(n: number): string {
    if (!Number.isFinite(n) || n <= 0) {
      return '0B';
    }
    if (n >= 1048576) {
      return `${(n / 1048576).toFixed(1)}MB`;
    }
    return `${Math.max(1, Math.round(n / 1024))}KB`;
  }

  /** 竖屏 SFTP 覆盖层（溢出菜单 SFTP 跳转；复用原 sftpPanel builder，数据面不变） */
  @Builder
  sftpOverlay() {
    Column() {
      Column()
        .layoutWeight(1)
        .width('100%')
        .onClick(() => { this.sftpOverlayOpen = false; })
      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Text(t('sftp.title'))
            .fontSize(13).fontWeight(FontWeight.Medium).fontColor('#34d399').layoutWeight(1)
          Row() {
            Text('✕')
              .fontSize(13).fontColor('#8aa0b4').textAlign(TextAlign.Center)
          }
          .width(28).height(36).justifyContent(FlexAlign.Center)
          .onClick(() => { this.sftpOverlayOpen = false; })
        }
        .width('100%')

        Scroll() {
          Column() {
            this.sftpPanel()
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .align(Alignment.Top)
        .scrollBar(BarState.Auto)
        .layoutWeight(1)
      }
      .width('100%')
      .height('58%')
      .padding({ left: 10, right: 10, top: 8, bottom: 10 })
      .backgroundColor('#0d151d')
      .border({ width: { top: 1 }, color: { top: '#1b2833' } })
      .alignItems(HorizontalAlign.Start)
      .hitTestBehavior(HitTestMode.Block)
    }
    .width('100%')
    .height('100%')
  }

  /** 捏合字号角标（终端区左上，不拦截触摸） */
  @Builder
  fontSizeBadge() {
    Column() {
      Text(`${this.fontSize}px`)
        .fontSize(11)
        .fontColor('#34d399')
        .padding({ left: 8, right: 8, top: 3, bottom: 3 })
        .backgroundColor('rgba(13,21,29,0.85)')
        .borderRadius(10)
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Start)
    .margin({ top: 52, left: 12 })
    .hitTestBehavior(HitTestMode.None)
  }
}
