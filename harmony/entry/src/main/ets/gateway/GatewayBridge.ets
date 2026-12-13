/* EasySSH 鸿蒙 · 网关隧道桥（javaScriptProxy 对象，供 rawfile/terminal/index.html 页面调用）。
 *
 * 架构（协议实读结论驱动，见 easyssh-gateway/src/auth.rs auth_guard 与 tunnel.rs）：
 * - 网关 auth_guard 只认 `Authorization: Bearer <JWT>` 请求头，无 query/cookie 备用通道；
 *   ArkWeb 页面内原生 WebSocket 无法携带自定义头 → 页面内直连 WSS 必然 401。
 * - 因此数据面在 ArkTS 侧：@ohos.net.webSocket（connect 支持 WebSocketRequestOptions.header）
 *   承担 WSS 隧道，页面 xterm.js 只做终端 UI，双向数据经 javaScriptProxy/runJavaScript 泵送。
 * - 帧协议（tunnel.rs 双泵实读）：WS Binary 帧 = SSH 字节流透传，无分帧头；
 *   Text 帧网关忽略；Close = 会话结束。
 * - 每次 connect 都先 POST /api/auth/login 换新短期 JWT（600s，token 直登生产路径），
 *   再用 `Authorization: Bearer` 头升级 WSS /tunnel/<resource_id>。
 *
 * 2.1 token 生命周期治理（本类为重连策略唯一拥有者，页面不再自行重连）：
 * - auth_placeholder_denied / auth_failed（token 无效/过期）→ 立即停止重连，
 *   notify('error-token') + preferences 置 gw.tokenInvalid（配置页引导卡数据源）；
 * - otp_required → 停止重连 + 置 gw.otpRequired（配置页聚焦 OTP）；
 * - UNREACHABLE/网络断开 → 有限重试 3 次（1s/2s/4s 指数退避），超限停止并提示；
 * - 手动「重连」按钮重置计数；连接成功重置计数。
 *
 * 2.2 断开状态同步：closeQuiet 同步清空下行 pending 队列与合帧定时器（泵停止），
 * 避免断开后迟到数据帧继续推入 xterm；迟到的 WS close/error 事件被忽略。
 *
 * 下行：ws message → base64 → runJavaScript("window.__gwPush('b1,b2,...')")（16ms 合帧）
 * 上行：easyssh.sendB64(b64) → decode → ws.send(ArrayBuffer)
 * 状态：notify('connecting'|'open'|'error'|'error-token'|'otp-required'|'reconnecting'|
 *       'closed'|'closed-manual', msg) → window.__gwState
 */

import { webSocket } from '@kit.NetworkKit';
import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { GatewayApi, GatewayBase } from './GatewayApi';
import { t, tf } from '../common/i18n';

const PREF_NAME = 'gateway_cfg';
const RECONNECT_MAX = 3;

export interface BridgeCfg {
  base: string;
  gb: GatewayBase;
  authType: string;
  token: string;
  username: string;
  password: string;
  resourceId: string;
  otp: string;
}

export class GatewayBridge {
  private controller: webview.WebviewController;
  private b64: util.Base64Helper = new util.Base64Helper();
  private cfg: BridgeCfg | null = null;
  private ws: webSocket.WebSocket | null = null;
  private wantClose: boolean = false;
  private pending: string[] = [];
  private flushTimer: number = -1;
  // 2.1 重连策略状态
  private attempts: number = 0;
  private reconTimer: number = -1;
  private ctx: common.UIAbilityContext | null = null;
  /** 宿主 UI 回调（Index 终端态红条/引导跳转用） */
  onEvent: ((kind: string, msg: string) => void) | null = null;

  constructor(controller: webview.WebviewController) {
    this.controller = controller;
  }

  /** 宿主组件注入 UIAbilityContext（preferences 标记写入用） */
  setContext(ctx: common.UIAbilityContext): void {
    this.ctx = ctx;
  }

  private markFlag(key: string, value: boolean): void {
    if (this.ctx === null) {
      return;
    }
    try {
      const prefs = preferences.getPreferencesSync(this.ctx, { name: PREF_NAME });
      prefs.putSync(key, value);
      prefs.flush();
    } catch (e) {
    }
  }

  /** 由宿主组件在读取 preferences 后注入配置 */
  configure(base: string, authType: string, token: string, username: string,
    password: string, resourceId: string, otp: string): boolean {
    const gb = GatewayApi.parseBase(base);
    if (gb === null) {
      return false;
    }
    const c: BridgeCfg = {
      base: base.trim(),
      gb: gb,
      authType: authType,
      token: token,
      username: username,
      password: password,
      resourceId: resourceId.trim(),
      otp: otp.trim()
    };
    this.cfg = c;
    return true;
  }

  /* ---------- 页面可调用（javaScriptProxy methodList） ---------- */

  /** 连接流程入口（异步执行；成败经 __gwState 回推页面；返回值仅表示已受理）。
   *  手动发起视为用户意志：重置重连计数与退避定时器。 */
  connect(): string {
    this.wantClose = false;
    this.stopReconTimer();
    this.attempts = 0;
    this.doConnect();
    return 'started';
  }

  /** 主动断开（不触发任何自动重连） */
  disconnect(): string {
    this.wantClose = true;
    this.stopReconTimer();
    this.closeQuiet();
    this.notify('closed-manual', t('common.manualClosed'));
    return 'ok';
  }

  /** 上行：页面键盘数据（UTF-8 字节的 base64）→ WS Binary */
  sendB64(data: string): string {
    const ws = this.ws;
    if (ws === null) {
      return 'not-open';
    }
    if (data.length === 0) {
      return 'empty';
    }
    try {
      const u8 = this.b64.decodeSync(data);
      if (u8.length === 0) {
        return 'empty';
      }
      const buf = u8.buffer as ArrayBuffer;
      ws.send(buf, (err: BusinessError) => {
      });
      return 'ok';
    } catch (e) {
      return 'send-fail';
    }
  }

  ping(): string {
    return 'pong';
  }

  /* ---------- 2.1 重连策略 ---------- */

  private stopReconTimer(): void {
    if (this.reconTimer >= 0) {
      clearTimeout(this.reconTimer);
      this.reconTimer = -1;
    }
  }

  /** 网络类失败（UNREACHABLE/中途断开）：有限重试 3 次，1s/2s/4s 指数退避 */
  private scheduleRetry(reason: string): void {
    if (this.wantClose) {
      return;
    }
    this.stopReconTimer();
    this.attempts += 1;
    if (this.attempts > RECONNECT_MAX) {
      this.notify('error', tf('gw.unreachableExhaustedWhy', [String(this.attempts - 1), String(RECONNECT_MAX), reason]));
      this.fire('retry-exhausted', reason);
      return;
    }
    const n = this.attempts;
    const delay = 1000 * Math.pow(2, n - 1);
    this.notify('reconnecting', tf('gw.attempt', [String(n), String(RECONNECT_MAX)]));
    this.fire('reconnecting', `${n}/${RECONNECT_MAX}`);
    this.reconTimer = setTimeout(() => {
      this.reconTimer = -1;
      if (!this.wantClose) {
        this.doConnect();
      }
    }, delay);
  }

  /** 登录失败分类驱动策略（2.1a） */
  private handleLoginFailure(errKind: string, message: string): void {
    this.stopReconTimer();
    if (errKind === 'GATEWAY_AUTH_PLACEHOLDER_DENIED' || errKind === 'GATEWAY_AUTH_FAILED') {
      // token 无效/过期：立即停止重连，打 gw-admin 引导卡标记
      this.markFlag('gw.tokenInvalid', true);
      this.notify('error-token', t('gw.tokenInvalidHint'));
      this.fire('token-invalid', errKind);
      return;
    }
    if (errKind === 'GATEWAY_OTP_REQUIRED') {
      this.markFlag('gw.otpRequired', true);
      this.notify('otp-required', t('gw.otpRequiredCfg'));
      this.fire('otp-required', errKind);
      return;
    }
    if (errKind === 'GATEWAY_UNREACHABLE') {
      this.scheduleRetry(t('gw.reasonUnreachable'));
      return;
    }
    // RESOURCE_NOT_FOUND / UNKNOWN：重连无意义，直接停止
    this.notify('error', message);
    this.fire('closed', errKind);
  }

  private fire(kind: string, msg: string): void {
    if (this.onEvent !== null) {
      this.onEvent(kind, msg);
    }
  }

  /* ---------- 连接实现 ---------- */

  private async doConnect(): Promise<void> {
    this.notify('connecting', '');
    const cfg = this.cfg;
    if (cfg === null) {
      this.notify('error', t('gw.cfgMissingSave'));
      return;
    }
    if (cfg.resourceId.length === 0) {
      this.notify('error', t('gw.resourceMissing'));
      return;
    }
    // 1) 登录换短期 JWT（token 直登 / userpass dev 路径）
    const lo = await GatewayApi.login(cfg.base, cfg.authType, cfg.token,
      cfg.username, cfg.password, cfg.resourceId, cfg.otp);
    if (this.wantClose) {
      return;
    }
    if (!lo.ok) {
      this.handleLoginFailure(lo.errKind, `${lo.errKind}: ${lo.message}`);
      return;
    }
    // 2) WSS 升级（Bearer 头经 WebSocketRequestOptions 携带）
    const gb = cfg.gb;
    const url = GatewayApi.tunnelUrl(gb, cfg.resourceId);
    this.closeQuiet();
    const ws = webSocket.createWebSocket();
    this.ws = ws;
    ws.on('open', (err: BusinessError, value: Object) => {
      this.attempts = 0;
      this.stopReconTimer();
      this.notify('open', '');
    });
    ws.on('message', (err: BusinessError, value: string | ArrayBuffer) => {
      this.onMessage(value);
    });
    ws.on('close', (err: BusinessError, value: webSocket.CloseResult) => {
      const why = value === undefined ? '' : `${value.code} ${value.reason}`;
      this.onRemoteClosed(why);
    });
    ws.on('error', (err: BusinessError) => {
      this.onRemoteClosed(err.message);
    });
    const headerObj: Record<string, string> = {};
    headerObj['Authorization'] = `Bearer ${lo.jwt}`;
    headerObj['User-Agent'] = 'EasySSH-Harmony/5.21.0';
    const opt: webSocket.WebSocketRequestOptions = { header: headerObj };
    try {
      ws.connect(url, opt, (err: BusinessError) => {
        if (err) {
          this.onRemoteClosed(tf('gw.connectFail', [err.message]));
        }
        // 成功路径由 'open' 事件通知
      });
    } catch (e) {
      this.onRemoteClosed(tf('gw.connectException', [(e as BusinessError).message]));
    }
  }

  private onRemoteClosed(why: string): void {
    if (this.wantClose) {
      return; // 手动断开：迟到事件忽略（closed-manual 已通知）
    }
    const had = this.ws !== null;
    this.closeQuiet();
    if (!had) {
      return; // 重复触发的迟到事件
    }
    this.scheduleRetry(why);
  }

  /* ---------- 下行泵（网关 → xterm） ---------- */

  private onMessage(value: string | ArrayBuffer): void {
    if (typeof value === 'string') {
      // Text 帧：网关泵忽略 Text（tunnel.rs），到达即视为服务端提示文本，直接展示
      this.runJs(`window.__gwText(${JSON.stringify(value)})`);
      return;
    }
    const u8 = new Uint8Array(value);
    if (u8.length === 0) {
      return;
    }
    let b64 = '';
    try {
      b64 = this.b64.encodeToStringSync(u8);
    } catch (e) {
      return;
    }
    this.queuePush(b64);
  }

  private queuePush(b64: string): void {
    this.pending.push(b64);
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
    this.runJs(`window.__gwPush(${JSON.stringify(merged)})`);
  }

  /* ---------- 基础工具 ---------- */

  private runJs(code: string): void {
    try {
      this.controller.runJavaScript(code);
    } catch (e) {
      // 页面尚未就绪时静默丢弃
    }
  }

  private notify(state: string, msg: string): void {
    this.runJs(`window.__gwState(${JSON.stringify(state)}, ${JSON.stringify(msg)})`);
  }

  /** 2.2：断开路径完整处理——停止合帧泵（清队列+定时器）、摘除事件、关闭 WS */
  private closeQuiet(): void {
    const ws = this.ws;
    this.ws = null;
    // 泵停止：丢弃未推送的下行数据，避免断开后 xterm 收到迟到帧
    this.pending = [];
    if (this.flushTimer >= 0) {
      clearTimeout(this.flushTimer);
      this.flushTimer = -1;
    }
    if (ws === null) {
      return;
    }
    try {
      ws.off('open');
      ws.off('message');
      ws.off('close');
      ws.off('error');
    } catch (e) {
    }
    try {
      ws.close((err: BusinessError) => {
      });
    } catch (e) {
    }
  }
}
