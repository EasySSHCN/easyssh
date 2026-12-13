/**
 * E6 扫码接力 · handoff URI 解析/构建（双端共用语义，鸿蒙实现）
 *
 * 设计依据：docs/mobile-ui-design.md §6.1.1 / §2.2.3「扫码接力」P0
 * 约定 URI（桌面端出码、手机端扫码导入）：
 *
 *   easyssh://handoff?name=lab&host=127.0.0.1&port=2222&user=test
 *                    &fp=SHA256:xxxx            (可选，known_hosts 指纹)
 *                    &auth=password|key|agent   (可选)
 *                    &token=xxxx                (可选，一次性凭据，不落盘)
 *                    &v=1                       (协议版本)
 *
 * 安全口径：
 * - **不接受密码**（设计文档 §2.2.3：凭据不经二维码传递），只传主机/端口/用户名/指纹；
 * - token 若存在只用于「一次性换取」，本解析器只把它作为普通字段返回，落盘由调用方决定是否丢弃；
 * - 指纹存在时，连接阶段与 known_hosts 比对，不符仍按 MITM 告警。
 */

export interface HandoffDraft {
  name: string;
  host: string;
  port: number;
  user: string;
  fingerprint: string;
  auth: string;
  hasToken: boolean;
  version: number;
}

const SCHEME = 'easyssh://';
const ACTION = 'handoff';

/** 解析 handoff URI；失败返回**内部错误码**（empty/scheme/action/host/encoding），
 *  由 handoffErrorKey() 映射成四语文案再展示——错误码本身不得直出给用户（P1-8） */
export function parseHandoff(uri: string): HandoffDraft | string {
  const raw = (uri ?? '').trim();
  if (raw.length === 0) {
    return 'empty';
  }
  if (!raw.toLowerCase().startsWith(SCHEME)) {
    return 'scheme'; // 不是 easyssh:// 开头
  }
  const rest = raw.substring(SCHEME.length);
  const qIdx = rest.indexOf('?');
  const action = (qIdx >= 0 ? rest.substring(0, qIdx) : rest).replace(/\/+$/, '');
  if (action.toLowerCase() !== ACTION) {
    return 'action'; // 不是 handoff 动作
  }
  const query = qIdx >= 0 ? rest.substring(qIdx + 1) : '';

  const map: Record<string, string> = {};
  const pairs: string[] = query.split('&');
  for (let i = 0; i < pairs.length; i++) {
    const p = pairs[i];
    if (p.length === 0) {
      continue;
    }
    const eq = p.indexOf('=');
    const k = (eq >= 0 ? p.substring(0, eq) : p).toLowerCase();
    const v = eq >= 0 ? p.substring(eq + 1) : '';
    // P1-8：decodeURIComponent 对 "%ZZ" 这类非法百分号转义会抛 URIError，
    // 未捕获时整个解析崩到 UI（安卓 Handoff.kt 用 runCatching 兜住，两端必须同口径）。
    try {
      map[k] = decodeURIComponent(v);
    } catch (e) {
      return 'encoding';
    }
  }

  const host = map['host'] ?? '';
  if (host.length === 0) {
    return 'host'; // 缺 host
  }
  const portNum = Number(map['port'] ?? '22');
  const port = Number.isFinite(portNum) && portNum > 0 && portNum < 65536 ? Math.floor(portNum) : 22;
  const user = map['user'] ?? 'root';
  const name = (map['name'] ?? '').length > 0 ? (map['name'] as string) : `${user}@${host}`;

  return {
    name: name,
    host: host,
    port: port,
    user: user,
    fingerprint: map['fp'] ?? '',
    auth: map['auth'] ?? 'password',
    hasToken: (map['token'] ?? '').length > 0,
    version: Number(map['v'] ?? '1') || 1,
  };
}

/** 构建 handoff URI（桌面端出码复用同一规则；手机端用于自测/回显） */
export function buildHandoff(d: HandoffDraft): string {
  const enc = encodeURIComponent;
  let uri = `${SCHEME}${ACTION}?v=${d.version}&name=${enc(d.name)}&host=${enc(d.host)}` +
    `&port=${d.port}&user=${enc(d.user)}&auth=${enc(d.auth)}`;
  if (d.fingerprint.length > 0) {
    uri += `&fp=${enc(d.fingerprint)}`;
  }
  return uri;
}

/** 错误码 → 四语词条 key（调用方用 t(handoffErrorKey(code)) 取文案，不许直出错误码） */
export function handoffErrorKey(code: string): string {
  if (code === 'empty') {
    return 'mobile.handoff.errEmpty';
  }
  if (code === 'scheme') {
    return 'mobile.handoff.errScheme';
  }
  if (code === 'action') {
    return 'mobile.handoff.errAction';
  }
  if (code === 'encoding') {
    return 'mobile.handoff.errEncoding';
  }
  return 'mobile.handoff.errHost';
}
