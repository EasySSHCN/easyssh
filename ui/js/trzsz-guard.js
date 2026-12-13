/* ============================================================
 * trzsz-guard.js — 方案 §1.1③ Phase 2：trzsz 检测的【用户确认闸门】
 *
 * 数据来源（后端唯一分流点，见 src-tauri/src/ssh.rs `emit_stream_events`）：
 *   Rust 识别层 `easyssh_core::trzsz::TrzszDetector` 把 PTY 输出分成两路——
 *   `Terminal` → `ssh-data`（xterm 照常显示）；`Trzsz` → 【不下发终端字节】，
 *   改发 `trzsz:detected` = { sessionId, kind, handshake, frame:{len, head} }。
 *   本模块只负责第二路：**弹窗问用户**。
 *
 * 【安全铁律｜对齐 Tabby CVE-2026-45036（GHSA-qr3x-j8g9-xhf6）】
 * 绝不能自动 confirm、绝不能"有帧就开始"。Tabby <1.0.233 在 ZMODEM 中间件里
 * 检测到 ZRQINIT 就**自动确认并回写协议字节到 PTY**，导致攻击者只需让用户
 * `cat` 一个含 Zmodem 头的文件即可注入 PTY 输入。所以这里：
 *   1) 一律先弹窗，**默认不放行**；没有"默认按钮/回车即同意/超时自动同意"；
 *   2) 用户点「允许」之前**不产生任何 PTY 写入**，也不启动任何传输状态机；
 *   3) 本阶段（Phase 2）**根本没有传输实现**——允许后只记日志 + 状态栏
 *      「已授权（Phase 3 未实现实际传输）」，**不假装传输成功**。
 *   4) 弹窗 DOM 缺失时（老 index.html / 单元测试环境）按**保守拒绝**处理：
 *      "弹不出来"绝不等价于"用户同意"。
 *
 * 去重：同一个 `sessionId + frame.len + frame.head` 只弹一次——一帧被拒后
 * 不会因重放/重复下发而反复骚扰用户；已被丢弃的帧也不会被"再问一次"变相放行。
 *
 * 为什么用事件而不是轮询：ssh.rs 的 flush 闭包本来就持有 `AppHandle`，
 * `app.emit` 与 `ssh-data` 同一条通道，零新增命令、零轮询延迟、也不会因为
 * 前端排队而丢掉帧（轮询方案需要在会话状态里累积队列 + 新增 `trzsz_take_pending`
 * 命令，属"为了不用事件而改造架构"，收益为负）。
 * ============================================================ */

/* 文案键（i18n 机制说明）：ui/assets/i18n-dict.js 以【简体中文原文】为键，
 * 下面每条注释里的 `trzsz.xxx` 是方案要求的语义键名，实际字典条目按机制
 * 用中文原文作键（四语：zh-CN 原文 / zh-TW / en / ko）。
 * 动态文本由 assets/i18n.js 的 MutationObserver 自动翻译，故本模块只写原文。 */
export const I18N_KEYS = Object.freeze({
  'trzsz.confirmTitle': '检测到 trzsz 文件传输请求，是否允许？',
  'trzsz.confirmAllow': '允许',
  'trzsz.confirmDeny': '拒绝',
  'trzsz.denied': '已拒绝 trzsz 传输',
  'trzsz.allowedPending': '已授权（Phase 3 未实现实际传输）',
  'trzsz.sessionLabel': '来源会话：',
  'trzsz.kindLabel': '帧类型：',
  'trzsz.note': '允许后本阶段仅记录授权，不开始实际传输（Phase 3 未实现）。',
});

const stats = { detected: 0, shown: 0, duplicates: 0, allowed: 0, denied: 0 };
const decisions = [];
const seen = new Set();
const queue = [];
let current = null;
let started = false;
const deps = { bus: null, sessionLabel: null, onDecision: null };

function byId(id) {
  if (typeof document === 'undefined' || !document || typeof document.getElementById !== 'function') return null;
  return document.getElementById(id);
}

function setStatus(text) {
  const el = byId('statusBar');
  if (el) el.textContent = text;
}

function labelOf(sessionId) {
  try {
    if (typeof deps.sessionLabel === 'function') {
      const s = deps.sessionLabel(sessionId);
      if (s) return String(s);
    }
  } catch (e) {
    console.error('[trzsz] sessionLabel 解析失败', e);
  }
  return '#' + sessionId;
}

function frameKey(p) {
  const f = (p && p.frame) || {};
  return String(p && p.sessionId) + '|' + String(f.len) + '|' + String(f.head);
}

/* 缺 DOM 时的同步拒绝：保守失败，绝不放行 */
function denyWithoutDialog(entry, reason) {
  stats.denied++;
  setStatus(I18N_KEYS['trzsz.denied']);
  decisions.push({ allowed: false, sessionId: entry.payload.sessionId, key: entry.key, reason });
  console.warn('[trzsz] 无确认弹窗 DOM，按保守策略拒绝该帧：' + entry.key);
  try {
    if (typeof deps.onDecision === 'function') deps.onDecision(false, entry.payload);
  } catch (e) {
    console.error('[trzsz] onDecision 回调异常', e);
  }
  entry.resolve('deny');
}

/* 渲染弹窗并挂按钮。注意：此处【不】设任何默认值、不设键盘默认项、不设超时。 */
function showDialog(entry) {
  const ov = byId('trzszGuard');
  const allowBtn = byId('trzszGuardAllow');
  const denyBtn = byId('trzszGuardDeny');
  if (!ov || !allowBtn || !denyBtn) {
    denyWithoutDialog(entry, 'no-dom');
    return false;
  }
  const title = byId('trzszGuardTitle');
  const sessLabel = byId('trzszGuardSessLabel');
  const sess = byId('trzszGuardSess');
  const kindLabel = byId('trzszGuardKindLabel');
  const kind = byId('trzszGuardKind');
  const note = byId('trzszGuardNote');
  const f = entry.payload.frame || {};
  if (title) title.textContent = I18N_KEYS['trzsz.confirmTitle'];
  if (sessLabel) sessLabel.textContent = I18N_KEYS['trzsz.sessionLabel'];
  if (sess) sess.textContent = labelOf(entry.payload.sessionId);
  if (kindLabel) kindLabel.textContent = I18N_KEYS['trzsz.kindLabel'];
  if (kind) kind.textContent = String(entry.payload.kind || 'unknown') + ' · ' + String(f.len || 0) + ' B';
  if (note) note.textContent = I18N_KEYS['trzsz.note'];
  allowBtn.textContent = I18N_KEYS['trzsz.confirmAllow'];
  denyBtn.textContent = I18N_KEYS['trzsz.confirmDeny'];
  current = entry;
  stats.shown++;
  ov.hidden = false;
  allowBtn.onclick = () => finish(true);
  denyBtn.onclick = () => finish(false);
  return true;
}

function pump() {
  for (;;) {
    if (current || queue.length === 0) return;
    const entry = queue.shift();
    if (showDialog(entry)) return; // 弹窗已显示，等用户点击
    // showDialog 返回 false 说明缺 DOM 已按拒绝处理，继续看下一帧
  }
}

/* 唯一出口：只有用户点击才会走到这里 */
function finish(allowed) {
  const entry = current;
  if (!entry) return; // 连点/重入保护
  current = null;
  const ov = byId('trzszGuard');
  const allowBtn = byId('trzszGuardAllow');
  const denyBtn = byId('trzszGuardDeny');
  if (allowBtn) allowBtn.onclick = null;
  if (denyBtn) denyBtn.onclick = null;
  if (ov) ov.hidden = true;

  if (allowed) {
    stats.allowed++;
    // 本阶段【不】回写 PTY、不启动状态机——Phase 3 才实现实际传输
    setStatus(I18N_KEYS['trzsz.allowedPending']);
    console.info('[trzsz] 用户允许（Phase 3 未实现实际传输，仅记录授权）', {
      sessionId: entry.payload.sessionId,
      kind: entry.payload.kind,
      frame: entry.payload.frame,
      key: entry.key,
    });
  } else {
    stats.denied++;
    // 丢弃该帧：字节在 Rust 侧就没有下发到终端，前端也不再持有/重放
    setStatus(I18N_KEYS['trzsz.denied']);
    console.info('[trzsz] 用户拒绝，该帧已丢弃', { sessionId: entry.payload.sessionId, key: entry.key });
  }
  decisions.push({ allowed, sessionId: entry.payload.sessionId, key: entry.key });
  try {
    if (typeof deps.onDecision === 'function') deps.onDecision(allowed, entry.payload);
  } catch (e) {
    console.error('[trzsz] onDecision 回调异常', e);
  }
  entry.resolve(allowed ? 'allow' : 'deny');
  pump();
}

/**
 * 收到一条 `trzsz:detected` 负载 → 弹确认框。
 * @returns {Promise<'allow'|'deny'|'duplicate'>} 只有用户点击后才 resolve，绝不自动 resolve。
 */
export function handleDetected(payload) {
  const p = payload || {};
  stats.detected++;
  const key = frameKey(p);
  if (seen.has(key)) {
    stats.duplicates++;
    console.info('[trzsz] 重复帧已忽略（去重，不再弹窗）', key);
    return Promise.resolve('duplicate');
  }
  seen.add(key);
  return new Promise((resolve) => {
    queue.push({ payload: p, key, resolve });
    pump();
  });
}

/**
 * 接线：订阅后端事件。
 * @param {{bus?:object, sessionLabel?:function, onDecision?:function}} [opts]
 *   bus 默认取 `window.easyssh`；`onDecision(allowed, payload)` 便于上层审计/测试。
 * @returns {boolean} 是否成功订阅（缺 bus 时 false，且不会注册任何自动放行逻辑）
 */
export function initTrzszGuard(opts) {
  const o = opts || {};
  if (typeof o.sessionLabel === 'function') deps.sessionLabel = o.sessionLabel;
  if (typeof o.onDecision === 'function') deps.onDecision = o.onDecision;
  if (started) return true;
  const bus = o.bus || (typeof window !== 'undefined' ? window.easyssh : null);
  if (!bus || typeof bus.onTrzsz !== 'function') {
    console.warn('[trzsz] 事件总线不可用，确认闸门未订阅（不会自动放行任何帧）');
    return false;
  }
  started = true;
  deps.bus = bus;
  // 监听器只把负载交给 handleDetected（返回值可被测试观测，不参与授权判断）
  bus.onTrzsz((p) => handleDetected(p));
  return true;
}

/** 只读快照（自测与排障用；不含任何"放行"能力） */
export function __state() {
  return {
    ...stats,
    pending: queue.length,
    open: !!current,
    decisions: decisions.slice(),
  };
}
