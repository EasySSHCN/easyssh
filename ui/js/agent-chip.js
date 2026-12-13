/* ============================================================
 * agent-chip.js — §1.2③ 认证方式「Agent」第三态 + 首次风险确认
 *
 * 职责：
 *   1) 认证方式三态：密码 / 密钥 / Agent（Agent 为本模块新增的第三态）；
 *   2) 首次选择 Agent 弹一次风险确认，取消则回滚到原选择；
 *   3) 确认后写 localStorage `easyssh.agentAck=1`，之后不再重复弹；
 *   4) 会话记录映射：Agent ⇒ `use_agent: true`（其余凭据字段置空但保留键），
 *      切回密钥/密码 ⇒ `use_agent: false` 且原字段值保留；
 *   5) 连接参数字段映射：Agent 时向 Rust 侧传 `useAgent: true`（serde camelCase），
 *      并把"降级用的"密钥/口令一并带上（见 connectAuthFields 注释）；
 *   6) 会话列表认证列文案（agent 会话必须显示 Agent，绝不显示成「密钥」）。
 *
 * 为什么不直接改 `<select>` 的取值就完事：
 *   `#authtype` 的 change 事件由 terminal.js 统一处理——一旦用户在弹窗里点取消，
 *   下拉框已经显示 "agent" 了，必须由本模块把 UI 与内部状态一起回滚（见 createAuthSwitch）。
 *
 * 依赖：./state.js（只读 appSettings.lang，求值期不触碰 DOM）
 * 自测：node ui/js/agent-chip.selftest.mjs
 * ============================================================ */

import { appSettings } from './state.js';

/* ---------- 常量 ---------- */
export const AUTH_PASSWORD = 'password';
export const AUTH_KEY = 'key';
export const AUTH_AGENT = 'agent';
/** 首次风险确认的记住标记（localStorage） */
export const AGENT_ACK_KEY = 'easyssh.agentAck';

/* ---------- i18n ----------
 * 双语/四语字典沿用 ui/assets/i18n-dict.js；那里以「简体中文原文」为键做零侵入替换，
 * 但本模块的确认弹窗由 JS 生成、需要在任意语言下取到成段文案，所以额外提供
 * 命名键表（auth.agent / auth.agentRiskTitle / auth.agentRiskBody / auth.agentRiskAck），
 * 通过 window.EasySSH_I18N.tk(loc, key, fallback) 取值；缺表时回落本文件的 ZH 常量。 */
const ZH = {
  'auth.agent': 'Agent',
  'auth.agentRiskTitle': '启用 SSH Agent 认证？',
  'auth.agentRiskBody': '使用 Windows OpenSSH Agent 中的密钥认证；若 agent 未启动会降级到原有认证方式；远端无法借此签名，除非启用转发（本版未实现）。',
  'auth.agentRiskAck': '我已了解上述风险',
  'auth.agentHint': '使用 Windows OpenSSH Agent（本机 ssh-agent 服务）中的密钥，私钥不出 agent；agent 未启动时自动降级到原认证方式。',
  'auth.agentCancelled': '已取消，保持原认证方式',
};

function currentLocale() {
  try { return (appSettings && appSettings.lang) || 'zh-CN'; } catch { return 'zh-CN'; }
}

/** 取命名键文案：命名键表 → 英文 → 内置中文 → key 本身 */
export function t(key, loc) {
  const locale = loc || currentLocale();
  const api = typeof globalThis !== 'undefined' ? globalThis.EasySSH_I18N : null;
  if (api && typeof api.tk === 'function') {
    const v = api.tk(locale, key, ZH[key]);
    if (v) return v;
  }
  const keyed = api && api.keyed || null;
  if (keyed && keyed[key]) {
    const row = keyed[key];
    if (row[locale]) return row[locale];
    if (row.en) return row.en;
  }
  return ZH[key] || key;
}

/** 纯中文文案的翻译（会话列表认证列用；#sessionList 被 i18n.js 跳过，故此处显式翻译） */
function trZh(zh, loc) {
  const locale = loc || currentLocale();
  if (!locale || locale === 'zh-CN') return zh;
  const api = typeof globalThis !== 'undefined' ? globalThis.EasySSH_I18N : null;
  if (api && typeof api.t === 'function') {
    const v = api.t(locale, zh);
    if (v) return v;
  }
  return zh;
}

/* ---------- 确认标记存储 ----------
 * 生产用 localStorage；Node 自测/隐私模式（localStorage 抛错）时退化为进程内 Map，
 * 保证"本次会话内不再重复弹"，而不是每次选择都弹。 */
const memStore = new Map();
function memStorage() {
  return {
    getItem: (k) => (memStore.has(k) ? memStore.get(k) : null),
    setItem: (k, v) => { memStore.set(k, String(v)); },
    removeItem: (k) => { memStore.delete(k); },
  };
}

/** 取可用的 storage（永不抛错） */
export function safeStorage() {
  try {
    const s = typeof globalThis !== 'undefined' ? globalThis.localStorage : null;
    if (s && typeof s.getItem === 'function' && typeof s.setItem === 'function') {
      // 探针：隐私模式下 setItem 可能抛错
      s.getItem(AGENT_ACK_KEY);
      return s;
    }
  } catch { /* 落到内存实现 */ }
  return memStorage();
}

/** 是否已确认过 Agent 风险 */
export function readAck(storage) {
  const s = storage || memStorage();
  try { return s.getItem(AGENT_ACK_KEY) === '1'; } catch { return false; }
}

/** 记住已确认（值固定为 '1'，便于人工核对） */
export function writeAck(storage) {
  const s = storage || memStorage();
  try { s.setItem(AGENT_ACK_KEY, '1'); return true; } catch { return false; }
}

/** 清除确认标记（设置页/排查用，重新触发一次风险确认） */
export function clearAck(storage) {
  const s = storage || memStorage();
  try { s.removeItem(AGENT_ACK_KEY); return true; } catch { return false; }
}

/* ---------- 会话记录 ↔ 认证方式 ---------- */

/** 是否为 Agent 会话（兼容三种历史写法：authtype='agent' / use_agent / useAgent） */
export function isAgentSession(rec) {
  if (!rec || typeof rec !== 'object') return false;
  return rec.authtype === AUTH_AGENT || rec.use_agent === true || rec.useAgent === true;
}

/**
 * 会话记录 → 表单认证态。
 * 注意顺序：**先判 Agent**——否则一条 use_agent=true 且残留 privateKey 的旧记录
 * 会被下面 `authtype==='key'` 的分支误判成「密钥」（这正是"Agent 显示成密钥"的坑）。
 */
export function sessionAuthMode(rec) {
  if (!rec || typeof rec !== 'object') return AUTH_PASSWORD;
  if (isAgentSession(rec)) return AUTH_AGENT;
  // 非 Agent 分支保持既有语义（与 v5.3 的 `authtype==='key' && privateKey` 判定一致），
  // 避免影响本任务范围之外的会话行为。
  if (rec.authtype === AUTH_KEY && rec.privateKey) return AUTH_KEY;
  return AUTH_PASSWORD;
}

/** 会话列表「认证」列文案：agent → Agent；key → 密钥；其余 → 密码 */
export function authLabel(rec, loc) {
  const mode = sessionAuthMode(rec);
  if (mode === AUTH_AGENT) return t('auth.agent', loc);
  if (mode === AUTH_KEY) return trZh('密钥', loc);
  return trZh('密码', loc);
}

/**
 * 认证态 → 会话记录字段补丁。
 * Agent：use_agent=true，三个凭据字段**置空但保留键**（不 delete），
 *        这样记录形状稳定、切回原方式时由表单里的原值重新写回。
 */
export function authRecordFields(mode, vals) {
  const v = vals || {};
  if (mode === AUTH_AGENT) {
    return { authtype: AUTH_AGENT, use_agent: true, password: '', privateKey: '', passphrase: '' };
  }
  if (mode === AUTH_KEY) {
    return { authtype: AUTH_KEY, use_agent: false, privateKey: v.privateKey || '', passphrase: v.passphrase || '', password: '' };
  }
  return { authtype: AUTH_PASSWORD, use_agent: false, password: v.password || '' };
}

/**
 * 认证态 → ssh_connect 参数（Rust `ConnectOpts` 为 serde camelCase ⇒ 必须是 useAgent）。
 *
 * Agent 模式的降级凭据选择：Rust `authenticate()` 的顺序是 agent → 私钥 → 密码，
 * 且 `ssh.rs:346` 只在 **没有私钥** 时才走密码分支。因此：
 *   - 表单里还有私钥路径 ⇒ 降级走私钥（带 passphrase），password 不传；
 *   - 表单里没有私钥路径 ⇒ 降级走密码（可落到 keyboard-interactive 回填）。
 * 表单字段在切到 Agent 时**不清空**，所以这条降级路径总能拿到用户原本的凭据。
 */
export function connectAuthFields(mode, vals) {
  const v = vals || {};
  const keyPath = String(v.privateKey || '').trim();
  if (mode === AUTH_AGENT) {
    const hasKey = !!keyPath;
    return {
      useAgent: true,
      privateKey: hasKey ? keyPath : undefined,
      passphrase: hasKey ? (v.passphrase || '') : undefined,
      password: hasKey ? undefined : (v.password || ''),
    };
  }
  if (mode === AUTH_KEY) {
    return { useAgent: false, privateKey: keyPath, passphrase: v.passphrase || '', password: undefined };
  }
  return { useAgent: false, password: v.password || '', privateKey: undefined, passphrase: undefined };
}

/* ---------- 表单显隐 ---------- */

function elById(root, id) {
  if (!root) return null;
  if (typeof root.getElementById === 'function') return root.getElementById(id);
  if (typeof root.querySelector === 'function') return root.querySelector('#' + id);
  return null;
}

function showEl(el, on, display) {
  if (!el || !el.style) return;
  el.style.display = on ? (display || 'flex') : 'none';
}

/**
 * 按认证态切换连接表单的字段区（密码框 / 私钥框 / 口令框 / 密钥工具区 / Agent 提示行）。
 * root 可为 document 或 #connectForm（两者都支持）；元素缺失时静默跳过（Node 自测友好）。
 */
export function applyAuthVisibility(root, mode) {
  const isKey = mode === AUTH_KEY;
  const isAgent = mode === AUTH_AGENT;
  showEl(elById(root, 'pwLabel'), !isKey && !isAgent);
  showEl(elById(root, 'keyLabel'), isKey);
  showEl(elById(root, 'ppLabel'), isKey);
  showEl(elById(root, 'keyTools'), isKey);
  showEl(elById(root, 'agentHint'), isAgent, 'block');
}

/* ---------- 风险确认守卫 ---------- */

/**
 * 创建守卫：未确认时调用 confirmFn()（弹窗），确认后写标记。
 * 返回值 { isAcked(), promptCount(), requestAgent() }。
 * 自测里注入 confirm 桩即可断言"被调用次数"。
 */
export function createAgentGuard(opts) {
  const o = opts || {};
  const storage = o.storage || safeStorage();
  const confirmFn = o.confirm || askAgentRisk;
  let acked = readAck(storage);
  let prompts = 0;
  return {
    isAcked: () => acked,
    promptCount: () => prompts,
    async requestAgent() {
      if (acked) return { ok: true, prompted: false };
      prompts += 1;
      let yes = false;
      try { yes = (await confirmFn()) === true; } catch { yes = false; }
      if (yes) {
        acked = true;
        writeAck(storage);
        return { ok: true, prompted: true };
      }
      return { ok: false, prompted: true, reason: 'declined' };
    },
  };
}

/**
 * 认证方式切换器：把"选中 → 确认 → 回滚"的状态机集中在一处。
 * getValue/setValue 面向一个带 .value 的控件（生产是 <select>，自测是普通对象）。
 * 只通过 set() 做程序化切换（回填/复位），保证 last 与控件值始终一致。
 */
export function createAuthSwitch(opts) {
  const o = opts || {};
  const getValue = o.getValue || (() => AUTH_PASSWORD);
  const setValue = o.setValue || (() => {});
  const apply = o.apply || (() => {});
  const guard = o.guard || createAgentGuard();
  const onDenied = o.onDenied;
  let last = getValue() || AUTH_PASSWORD;

  const put = (v) => { last = v; setValue(v); apply(v); };

  return {
    get value() { return last; },
    /** 程序化设置（回填会话 / 复位表单）：不弹确认 */
    set(v) { put(v); return v; },
    /**
     * 用户主动切换（change 事件）。返回：
     *   { ok, value, useAgent, prompted, rollback? }
     * ok=false 且 rollback=true ⇒ 用户在风险确认里点了取消，控件与状态都已回滚。
     */
    async request(next) {
      if (next !== AUTH_AGENT) {
        put(next);
        return { ok: true, value: next, useAgent: false, prompted: false };
      }
      const before = last;
      const r = await guard.requestAgent();
      if (!r.ok) {
        put(before);
        if (onDenied) { try { onDenied(before); } catch { /* 提示失败不影响回滚 */ } }
        return { ok: false, rollback: true, value: before, useAgent: false, prompted: r.prompted };
      }
      put(AUTH_AGENT);
      return { ok: true, value: AUTH_AGENT, useAgent: true, prompted: r.prompted };
    },
  };
}

/* ---------- 风险确认弹窗 ---------- */

/**
 * 首次选择 Agent 的风险确认。
 * 有 #agentRiskModal 时用应用内弹窗（需勾选确认框才能点「启用 Agent」）；
 * 无 DOM（Node 自测 / 极端环境）时回落到原生 confirm；两者都不可用 ⇒ 视为取消。
 */
export function askAgentRisk() {
  const doc = typeof document !== 'undefined' ? document : null;
  const m = doc ? doc.getElementById('agentRiskModal') : null;
  if (!m) {
    const c = typeof globalThis !== 'undefined' ? globalThis.confirm : null;
    if (typeof c === 'function') {
      const ok = c(t('auth.agentRiskTitle') + '\n\n' + t('auth.agentRiskBody'));
      return Promise.resolve(ok === true);
    }
    return Promise.resolve(false);
  }
  return new Promise((resolve) => {
    const chk = doc.getElementById('agentRiskChk');
    const okBtn = doc.getElementById('agentRiskOk');
    const cancelBtn = doc.getElementById('agentRiskCancel');
    if (chk) chk.checked = false;
    if (okBtn) okBtn.disabled = true; // 必须显式勾选，不做"默认同意"

    const cleanup = () => {
      m.classList.add('hidden');
      if (chk) chk.removeEventListener('change', onChk);
      if (okBtn) okBtn.removeEventListener('click', onOk);
      if (cancelBtn) cancelBtn.removeEventListener('click', onCancel);
      // Esc 关闭 = 取消
      doc.removeEventListener('keydown', onKey, true);
    };
    const fin = (v) => { cleanup(); resolve(v); };
    const onChk = () => { if (okBtn) okBtn.disabled = !(chk && chk.checked); };
    const onOk = () => { if (chk && chk.checked) fin(true); };
    const onCancel = () => fin(false);
    const onKey = (e) => { if (e.key === 'Escape') { e.preventDefault(); fin(false); } };

    if (chk) chk.addEventListener('change', onChk);
    if (okBtn) okBtn.addEventListener('click', onOk);
    if (cancelBtn) cancelBtn.addEventListener('click', onCancel);
    doc.addEventListener('keydown', onKey, true);
    m.classList.remove('hidden');
  });
}

/* ---------- 单例接线（生产路径） ---------- */

let _guard = null;
let _switch = null;

/** 全局守卫单例（storage/localStorage + 应用内弹窗） */
export function agentGuard() {
  if (!_guard) _guard = createAgentGuard({ storage: safeStorage(), confirm: askAgentRisk });
  return _guard;
}

/** 绑定到 #authtype 的切换器单例（last 初值取控件当前值） */
export function authSwitch() {
  if (!_switch) {
    _switch = createAuthSwitch({
      guard: agentGuard(),
      getValue: () => {
        const doc = typeof document !== 'undefined' ? document : null;
        const el = doc ? doc.getElementById('authtype') : null;
        return (el && el.value) || AUTH_PASSWORD;
      },
      setValue: (v) => {
        const doc = typeof document !== 'undefined' ? document : null;
        const el = doc ? doc.getElementById('authtype') : null;
        if (el) el.value = v;
      },
      apply: (v) => {
        const doc = typeof document !== 'undefined' ? document : null;
        if (doc) applyAuthVisibility(doc, v);
      },
      onDenied: () => {
        const doc = typeof document !== 'undefined' ? document : null;
        const bar = doc ? doc.getElementById('statusBar') : null;
        if (bar) bar.textContent = t('auth.agentCancelled');
      },
    });
  }
  return _switch;
}

/** 程序化设置认证态（回填会话/复位表单，不触发风险确认） */
export function setAuthMode(mode) { return authSwitch().set(mode); }

/**
 * 初始化：注入 Agent 选项 + 填充弹窗文案。
 * 幂等（重复调用不会重复插入 option）。
 */
export function initAgentChip() {
  const doc = typeof document !== 'undefined' ? document : null;
  if (!doc) return false;
  const sel = doc.getElementById('authtype');
  if (sel && typeof sel.querySelector === 'function') {
    let opt = null;
    // HTMLOptionsCollection 在部分 WebView 里不可 for..of 迭代 → 统一走 Array.from
    for (const o of Array.from(sel.options || [])) if (o.value === AUTH_AGENT) opt = o;
    if (!opt) {
      opt = doc.createElement('option');
      opt.value = AUTH_AGENT;
      opt.textContent = t('auth.agent');
      sel.appendChild(opt);
    }
  }
  const setText = (id, key) => {
    const el = doc.getElementById(id);
    if (el) el.textContent = t(key);
  };
  setText('agentRiskTitle', 'auth.agentRiskTitle');
  setText('agentRiskBody', 'auth.agentRiskBody');
  setText('agentRiskAck', 'auth.agentRiskAck');
  setText('agentHint', 'auth.agentHint');
  return true;
}
