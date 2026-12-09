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
import { mediaquery, display } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import { t, tf } from '../common/i18n';
import { UiLangProxy } from '../common/ui-lang';

const TAG: string = 'easyssh-h2term';
const CONNECT_TIMEOUT_MS: number = 15000;
const GW_STAGE_TIMEOUT_MS: number = 20000;
const INJECT_DELAY_MS: number = 3000;   // shell 就绪后等 MOTD/提示符稳定再注入命令
const GW_MAX_ATTEMPTS: number = 3;
const PREF_NAME: string = 'gateway_cfg';
// H3 断线重连：指数退避 1/2/4/8/16s…上限 30s，最多 5 次
const RECONNECT_MAX_ATTEMPTS: number = 5;
const RECONNECT_BACKOFF_CAP_MS: number = 30000;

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
      const n: number = await bridgeMod.sftpDownload(s, remote.trim(), local, 16 * 1024 * 1024);
      return `OK|${local}|${n}`;
    } catch (e) {
      return `ERR|${(e as Error).message}`;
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
      const n: number = await bridgeMod.sftpUpload(s, remoteFullPath.trim(), local, 16 * 1024 * 1024);
      return `OK|${remoteFullPath}|${n}`;
    } catch (e) {
      return `ERR|${(e as Error).message}`;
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
        try {
          s.disconnect('user');
        } catch (e) {
        }
        return false;
      }
      this.session = s;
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
  @State sftpPath: string = '/etc';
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

  aboutToAppear(): void {
    this.initBreakpoint();
    this.bridge.setContext(getContext(this) as common.UIAbilityContext);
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

    this.pushTarget();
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
    if (this.mqListener !== null) {
      this.mqListener.off('change');
      this.mqListener = null;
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
        this.sftpStatus = `✔ ${t('sftp.done')} ${parts[2]}B · ${t('sftp.savedTo')} ${parts[1]}`;
        this.statusText = `SFTP ✔ ${name} ${parts[2]}B → files/sftp/${name}`;
        hilog.info(0, TAG, 'sftp downloaded %{public}s -> %{public}s (%{public}sB)', remote, parts[1], parts[2]);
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
      fileIo.mkdirSync(dir, true);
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
      this.sftpStatus = `✘ ${(e as Error).message}`;
      hilog.error(0, TAG, 'sftp local list fail: %{public}s', (e as Error).message);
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
        const parts = r.split('|');
        this.sftpStatus = `✔ ${t('sftp.uploadDone')} ${parts[2]}B → ${parts[1]}`;
        this.statusText = `SFTP ✔ ${name} ${parts[2]}B → ${remote}`;
        hilog.info(0, TAG, 'sftp uploaded %{public}s -> %{public}s (%{public}sB)', name, remote, parts[2]);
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

  @Builder
  gwField(label: string, value: string, isPass: boolean, onChange: (v: string) => void) {
    Row({ space: 6 }) {
      Text(label).fontSize(12).fontColor('#8aa0b4').width(58)
      TextInput({ text: value })
        .fontSize(13).height(34).layoutWeight(1)
        .type(isPass ? InputType.Password : InputType.Normal)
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

  build() {
    // T3：Stack 承载横屏 SFTP 抽屉浮层；主 Column（表单+状态条+xterm）结构不变
    Stack() {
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
              this.gwField(t('gw.baseLabel'), this.gwBase, false, (v: string) => { this.gwBase = v; })
              this.gwField('Token', this.gwToken, true, (v: string) => { this.gwToken = v; })
              this.gwField(t('cfg.resourceLabelFull'), this.gwResource, false, (v: string) => { this.gwResource = v; })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Column() {
              this.gwField(t('term.sshUser'), this.gwUser, false, (v: string) => { this.gwUser = v; })
              if (this.authMode === 'password') {
                this.gwField(t('term.sshPass'), this.gwPass, true, (v: string) => { this.gwPass = v; })
              } else {
                this.gwField(t('term.passphrase'), this.keyPass, true, (v: string) => { this.keyPass = v; })
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
        } else {
          this.gwField(t('gw.baseLabel'), this.gwBase, false, (v: string) => { this.gwBase = v; })
          this.gwField('Token', this.gwToken, true, (v: string) => { this.gwToken = v; })
          this.gwField(t('cfg.resourceLabelFull'), this.gwResource, false, (v: string) => { this.gwResource = v; })
          this.gwField(t('term.sshUser'), this.gwUser, false, (v: string) => { this.gwUser = v; })
          if (this.authMode === 'password') {
            this.gwField(t('term.sshPass'), this.gwPass, true, (v: string) => { this.gwPass = v; })
          } else {
            this.gwField(t('term.passphrase'), this.keyPass, true, (v: string) => { this.keyPass = v; })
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

      // ---- xterm 终端（H2 数据面） ----
      Web({ src: $rawfile('nterm/index.html'), controller: this.controller })
        .javaScriptProxy({
          object: this.bridge,
          name: 'nterm',
          methodList: ['connect', 'disconnect', 'sendB64', 'size', 'ping'],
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
        .backgroundColor(Color.Black)
        .layoutWeight(1)
        .margin({ top: 8 })
    }
    .width('100%')
    .height('100%')
    .padding(10)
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
    }
    .alignContent(Alignment.End)
  }
}
