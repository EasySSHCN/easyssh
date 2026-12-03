/* EasySSH 鸿蒙 · 网关 API 封装（对齐 easyssh-gateway/src/auth.rs + src-tauri/src/gateway.rs 实读协议）。
 * - POST {base}/api/auth/login：token 直登 {token, resourceId[, otp]} /
 *   userpass {username, password, resourceId[, otp]}（生产网关仅 token 路径开放）
 * - 成功响应：{token, expires_in, token_type:"Bearer"}（短期 JWT，默认 600s）
 * - 失败：{code:"otp_required"|"auth_placeholder_denied"|"resource_not_found"|...}
 *   或按 HTTP 状态分类（401/403=AUTH_FAILED，404=RESOURCE_NOT_FOUND，其他=UNKNOWN，无响应=UNREACHABLE）
 * - GET {base}/api/resources（Bearer JWT）→ {resources:[{id,name}]}（不含 host/port） */

import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { t, tf } from '../common/i18n';

export interface GatewayBase {
  scheme: string;
  host: string;
  port: number;
}

export interface LoginOutcome {
  ok: boolean;
  jwt: string;
  errKind: string;
  message: string;
}

export interface ResourceItem {
  id: string;
  name: string;
}

interface LoginRespBody {
  token?: string;
  expires_in?: number;
  code?: string;
  message?: string;
}

interface ResourceListBody {
  resources?: ResourceItem[];
}

const UA: string = 'EasySSH-Harmony/5.21.0';

export class GatewayApi {
  /** 解析网关基地址（https://easyssh.cn / https://gw.host:7443 / http://127.0.0.1:18443） */
  static parseBase(base: string): GatewayBase | null {
    const s = base.trim();
    if (s.length === 0) {
      return null;
    }
    let scheme = 'https';
    let rest = s;
    const lower = s.toLowerCase();
    if (lower.startsWith('https://')) {
      scheme = 'https';
      rest = s.substring(8);
    } else if (lower.startsWith('http://')) {
      scheme = 'http';
      rest = s.substring(7);
    }
    const slash = rest.indexOf('/');
    let hostport = slash >= 0 ? rest.substring(0, slash) : rest;
    hostport = hostport.trim();
    if (hostport.length === 0) {
      return null;
    }
    let host = hostport;
    let port = scheme === 'https' ? 443 : 80;
    const colon = hostport.lastIndexOf(':');
    if (colon > 0) {
      const p = Number.parseInt(hostport.substring(colon + 1));
      if (!Number.isNaN(p) && p > 0 && p <= 65535) {
        host = hostport.substring(0, colon);
        port = p;
      }
    }
    if (host.length === 0) {
      return null;
    }
    const gb: GatewayBase = { scheme: scheme, host: host, port: port };
    return gb;
  }

  static baseUrl(gb: GatewayBase): string {
    return `${gb.scheme}://${gb.host}:${gb.port}`;
  }

  static loginUrl(gb: GatewayBase): string {
    return `${GatewayApi.baseUrl(gb)}/api/auth/login`;
  }

  /** 隧道 WS/WSS 地址（网关侧按 resource_id 解析后端；query host/port 为客户端兼容附带，服务端不消费） */
  static tunnelUrl(gb: GatewayBase, resourceId: string): string {
    const scheme = gb.scheme === 'https' ? 'wss' : 'ws';
    return `${scheme}://${gb.host}:${gb.port}/tunnel/${encodeURIComponent(resourceId)}`;
  }

  static hintFor(kind: string): string {
    if (kind === 'GATEWAY_OTP_REQUIRED') {
      return t('gw.otpRequiredFull');
    }
    if (kind === 'GATEWAY_AUTH_PLACEHOLDER_DENIED') {
      return t('gw.hintAuthPlaceholderDenied');
    }
    if (kind === 'GATEWAY_AUTH_FAILED') {
      return t('gw.hintAuthFailed');
    }
    if (kind === 'GATEWAY_RESOURCE_NOT_FOUND') {
      return t('gw.hintResourceNotFound');
    }
    if (kind === 'GATEWAY_UNREACHABLE') {
      return t('gw.hintUnreachable');
    }
    return t('gw.hintUnknown');
  }

  /** POST /api/auth/login（对齐 gateway.rs login_body 与 classify_login_failure） */
  static async login(base: string, authType: string, longToken: string,
    username: string, password: string, resourceId: string, otp: string): Promise<LoginOutcome> {
    const gb = GatewayApi.parseBase(base);
    if (gb === null) {
      const bad: LoginOutcome = { ok: false, jwt: '', errKind: 'GATEWAY_UNREACHABLE', message: GatewayApi.hintFor('GATEWAY_UNREACHABLE') + t('gw.invalidAddrSuffix') };
      return bad;
    }
    const bodyObj: Record<string, string> = {};
    // 对齐网关 LoginBody serde 字段名（resource_id；review R-20261202 小瑕疵修正）
    bodyObj['resource_id'] = resourceId.trim();
    if (authType === 'token') {
      bodyObj['token'] = longToken.trim();
    } else {
      bodyObj['username'] = username.trim();
      if (password.length > 0) {
        bodyObj['password'] = password;
      }
    }
    const otpTrim = otp.trim();
    if (otpTrim.length > 0) {
      bodyObj['otp'] = otpTrim;
    }
    const body = JSON.stringify(bodyObj);
    const url = GatewayApi.loginUrl(gb);
    let hreq: http.HttpRequest | null = null;
    try {
      hreq = http.createHttp();
      const header: Record<string, string> = {};
      header['Content-Type'] = 'application/json';
      header['User-Agent'] = UA;
      const opt: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: header,
        extraData: body,
        connectTimeout: 10000,
        readTimeout: 10000
      };
      const resp = await hreq.request(url, opt);
      let txt = '';
      try {
        txt = resp.result as string;
      } catch (e) {
        txt = '';
      }
      const code = resp.responseCode;
      if (code === 200) {
        const v = JSON.parse(txt) as LoginRespBody;
        const tok = v.token === undefined ? '' : v.token;
        if (tok.length > 0) {
          const ein = v.expires_in === undefined ? 0 : v.expires_in;
          const okMsg = ein > 0 ? tf('gw.loginOkTtl', [String(ein)]) : t('gw.loginOk');
          const good: LoginOutcome = { ok: true, jwt: tok, errKind: '', message: okMsg };
          return good;
        }
        const miss: LoginOutcome = { ok: false, jwt: '', errKind: 'GATEWAY_UNKNOWN', message: t('gw.loginNoTokenField') };
        return miss;
      }
      let vcode = '';
      try {
        const v = JSON.parse(txt) as LoginRespBody;
        vcode = v.code === undefined ? '' : v.code;
      } catch (e) {
        vcode = '';
      }
      let kind = 'GATEWAY_UNKNOWN';
      if (vcode === 'otp_required') {
        kind = 'GATEWAY_OTP_REQUIRED';
      } else if (vcode === 'auth_placeholder_denied') {
        kind = 'GATEWAY_AUTH_PLACEHOLDER_DENIED';
      } else if (vcode === 'resource_not_found') {
        kind = 'GATEWAY_RESOURCE_NOT_FOUND';
      } else if (code === 401 || code === 403) {
        kind = 'GATEWAY_AUTH_FAILED';
      } else if (code === 404) {
        kind = 'GATEWAY_RESOURCE_NOT_FOUND';
      }
      const fail: LoginOutcome = { ok: false, jwt: '', errKind: kind, message: `${kind}: ${GatewayApi.hintFor(kind)}` };
      return fail;
    } catch (e) {
      const msg = (e as BusinessError).message;
      const unreachable: LoginOutcome = { ok: false, jwt: '', errKind: 'GATEWAY_UNREACHABLE', message: `GATEWAY_UNREACHABLE: ${GatewayApi.hintFor('GATEWAY_UNREACHABLE')}（${msg}）` };
      return unreachable;
    } finally {
      if (hreq !== null) {
        hreq.destroy();
      }
    }
  }

  /** GET /api/resources（Bearer 短期 JWT）。失败抛 Error（UI 层提示）。 */
  static async listResources(base: string, jwt: string): Promise<ResourceItem[]> {
    const gb = GatewayApi.parseBase(base);
    if (gb === null) {
      throw new Error(t('gw.invalidAddr'));
    }
    const url = `${GatewayApi.baseUrl(gb)}/api/resources`;
    let hreq: http.HttpRequest | null = null;
    try {
      hreq = http.createHttp();
      const header: Record<string, string> = {};
      header['Authorization'] = `Bearer ${jwt}`;
      header['User-Agent'] = UA;
      const opt: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: header,
        connectTimeout: 10000,
        readTimeout: 10000
      };
      const resp = await hreq.request(url, opt);
      let txt = '';
      try {
        txt = resp.result as string;
      } catch (e) {
        txt = '';
      }
      if (resp.responseCode !== 200) {
        throw new Error(tf('gw.resListHttp', [String(resp.responseCode)]));
      }
      const v = JSON.parse(txt) as ResourceListBody;
      const out: ResourceItem[] = [];
      const arr = v.resources === undefined ? [] : v.resources;
      for (let i = 0; i < arr.length; i++) {
        const r = arr[i];
        const item: ResourceItem = { id: r.id === undefined ? '' : r.id, name: r.name === undefined ? '' : r.name };
        if (item.id.length > 0) {
          out.push(item);
        }
      }
      return out;
    } catch (e) {
      const msg = (e as BusinessError).message;
      throw new Error(tf('gw.resListFail', [msg]));
    } finally {
      if (hreq !== null) {
        hreq.destroy();
      }
    }
  }
}
