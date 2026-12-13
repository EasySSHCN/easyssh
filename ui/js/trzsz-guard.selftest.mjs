/* ============================================================
 * trzsz-guard.selftest.mjs — 纯 Node 直跑（不启动 exe / 不启动 tauri dev）
 *
 * 目的：验证 §1.1③ Phase 2 前端确认闸门的**四条硬判据**（+1 条保守失败兜底）：
 *   ① 检测到帧 ⇒ 弹窗被创建，且**未自动放行**（onDecision 未被调用、Promise 未 resolve）
 *   ② 点「拒绝」⇒ 回调 false，状态栏含「已拒绝」，弹窗关闭
 *   ③ 点「允许」⇒ 回调 true，状态栏含「Phase 3 未实现」，且**不产生任何 PTY 写入**
 *   ④ 同一帧不重复弹（去重：第二次返回 'duplicate'、不再弹窗）
 *   ⑤ 弹窗 DOM 缺失 ⇒ **保守拒绝**（"弹不出来"绝不等价于"用户同意"）
 *
 * mock DOM 只有最小面：`document.getElementById` 返回带 `textContent` / `hidden` /
 * `onclick` 的对象——闸门逻辑只依赖这三个属性，不依赖 CSS/布局/事件冒泡。
 *
 * 输出：SELFTEST=PASS n=<用例数> asserts=<断言数>；失败则 SELFTEST=FAIL 并退出码 1。
 * 运行：node ui/js/trzsz-guard.selftest.mjs
 * ============================================================ */
import assert from 'node:assert/strict';

/* ---------- 最小 mock DOM ---------- */
const GUARD_IDS = [
  'trzszGuard', 'trzszGuardTitle', 'trzszGuardSessLabel', 'trzszGuardSess',
  'trzszGuardKindLabel', 'trzszGuardKind', 'trzszGuardNote',
  'trzszGuardAllow', 'trzszGuardDeny', 'statusBar',
];
const els = new Map();
for (const id of GUARD_IDS) els.set(id, { id, textContent: '', hidden: false, onclick: null });
// 弹窗初始是隐藏的（与 index.html 的 hidden 属性一致）
els.get('trzszGuard').hidden = true;

let domAvailable = true;
globalThis.document = {
  getElementById(id) {
    if (!domAvailable && id !== 'statusBar') return null;
    return els.get(id) || null;
  },
};
globalThis.window = globalThis.window || {};

const guard = await import(new URL('./trzsz-guard.js', import.meta.url).href);

/* ---------- 断言计数 ---------- */
let asserts = 0;
function ok(expr, msg) {
  asserts++;
  assert.ok(expr, msg);
}
const tick = () => new Promise((r) => setTimeout(r, 10));

const BUS = { cb: null, onTrzsz(cb) { this.cb = cb; } };
const decisions = [];
let ptyWrites = 0;
/** 任何"自动放行"都会通过这里体现：闸门被允许后只允许记日志，不得写 PTY */
const fakeBus = {
  onTrzsz(cb) { BUS.cb = cb; },
  write() { ptyWrites++; },
  writeBinary() { ptyWrites++; },
};

guard.initTrzszGuard({
  bus: fakeBus,
  sessionLabel: (id) => (id === 7 ? '测试主机' : '#' + id),
  onDecision: (allowed, payload) => decisions.push({ allowed, sessionId: payload.sessionId }),
});

const frame1 = { sessionId: 7, kind: 'handshake-receive', handshake: true, frame: { len: 28, head: '::TRZSZ:TRANSFER:R:1.0.0:0' } };
const frame2 = { sessionId: 7, kind: 'handshake-send', handshake: true, frame: { len: 28, head: '::TRZSZ:TRANSFER:S:2.2.4:0' } };
const frame3 = { sessionId: 99, kind: 'data', handshake: false, frame: { len: 20, head: '::TRZSZ:TRANSFER:S:#NUM:1' } };

/* ============ 用例 ① 检测到帧 ⇒ 弹窗创建且未自动放行 ============ */
{
  const p1 = BUS.cb(frame1); // 走真实事件总线（等价后端 app.emit('trzsz:detected')）
  let settled = 'PENDING';
  if (p1 && typeof p1.then === 'function') p1.then((v) => { settled = v; });
  ok(els.get('trzszGuard').hidden === false, '① 弹窗必须被显示（hidden=false）');
  ok(els.get('trzszGuardTitle').textContent === '检测到 trzsz 文件传输请求，是否允许？', '① 标题文案必须是确认问句');
  ok(els.get('trzszGuardSess').textContent === '测试主机', '① 必须显示来源会话');
  ok(/handshake-receive/.test(els.get('trzszGuardKind').textContent), '① 必须显示帧类型');
  ok(els.get('trzszGuardAllow').textContent === '允许' && els.get('trzszGuardDeny').textContent === '拒绝', '① 两个按钮文案齐备');
  ok(els.get('trzszGuardAllow').onclick !== null && els.get('trzszGuardDeny').onclick !== null, '① 两个按钮已绑定点击');
  ok(decisions.length === 0, '① 未点击前不得回调任何决定（禁止自动放行）');
  ok(ptyWrites === 0, '① 未点击前不得产生任何 PTY 写入');
  const st = guard.__state();
  ok(st.detected === 1 && st.shown === 1 && st.open === true, '① 状态：检测 1 / 弹窗 1 / 待决 1');
  await tick();
  ok(settled === 'PENDING', '① 未点击时不得自行 resolve（无超时/无默认同意）');
  globalThis.__p1 = p1; // 交给用例 ② 复核拒绝结果
}

/* ============ 用例 ② 点「拒绝」⇒ false + 状态栏含「已拒绝」 ============ */
{
  els.get('trzszGuardDeny').onclick();
  const v = await globalThis.__p1;
  ok(v === 'deny', "② 拒绝必须 resolve 'deny'");
  ok(decisions.length === 1 && decisions[0].allowed === false, '② 拒绝必须回调 false');
  ok(els.get('statusBar').textContent.includes('已拒绝'), '② 状态栏必须含「已拒绝」');
  ok(els.get('trzszGuard').hidden === true, '② 拒绝后弹窗必须关闭');
  ok(els.get('trzszGuardAllow').onclick === null, '② 拒绝后按钮必须解绑（防连点/防二次放行）');
  ok(ptyWrites === 0, '② 拒绝不得产生任何 PTY 写入');
  const st = guard.__state();
  ok(st.denied === 1 && st.open === false, '② 状态：拒绝 1 / 无待决');
}

/* ============ 用例 ③ 点「允许」⇒ true + 状态栏含「Phase 3 未实现」 ============ */
{
  const p2 = guard.handleDetected(frame2);
  ok(els.get('trzszGuard').hidden === false, '③ 新帧必须重新弹窗');
  ok(decisions.length === 1, '③ 弹出后仍未回调（等用户点）');
  els.get('trzszGuardAllow').onclick();
  const v = await p2;
  ok(v === 'allow', "③ 允许必须 resolve 'allow'");
  ok(decisions.length === 2 && decisions[1].allowed === true, '③ 允许必须回调 true');
  ok(els.get('statusBar').textContent.includes('Phase 3 未实现'), '③ 状态栏必须诚实标明「Phase 3 未实现」');
  ok(els.get('statusBar').textContent.includes('已授权'), '③ 状态栏必须含「已授权」');
  ok(ptyWrites === 0, '③ 允许也不得产生任何 PTY 写入（本阶段无传输实现，不假装成功）');
  const st = guard.__state();
  ok(st.allowed === 1 && st.open === false, '③ 状态：允许 1 / 无待决');
}

/* ============ 用例 ④ 同一帧不重复弹（去重） ============ */
{
  const before = guard.__state().shown;
  const r = await guard.handleDetected(frame2); // 与 ③ 完全同一帧
  ok(r === 'duplicate', "④ 重复帧必须返回 'duplicate'");
  ok(guard.__state().shown === before, '④ 重复帧不得再弹窗');
  ok(els.get('trzszGuard').hidden === true, '④ 重复帧不得把已关闭的弹窗重新打开');
  ok(decisions.length === 2, '④ 重复帧不得触发任何决定回调（拒绝过的帧不会被"再问一次"变相放行）');
  const st = guard.__state();
  ok(st.duplicates === 1, '④ 去重计数必须 +1');
}

/* ============ 用例 ⑤ 弹窗 DOM 缺失 ⇒ 保守拒绝 ============ */
{
  domAvailable = false;
  const r = await guard.handleDetected(frame3);
  domAvailable = true;
  ok(r === 'deny', "⑤ 缺 DOM 必须按拒绝处理（'deny'）");
  ok(decisions.length === 3 && decisions[2].allowed === false, '⑤ 缺 DOM 必须回调 false');
  ok(els.get('statusBar').textContent.includes('已拒绝'), '⑤ 状态栏必须含「已拒绝」');
  ok(guard.__state().denied === 2, '⑤ 拒绝计数必须 +1');
}

console.log('SELFTEST=PASS n=5 asserts=' + asserts);
console.log('DETAIL: detected=' + guard.__state().detected +
  ' shown=' + guard.__state().shown +
  ' duplicates=' + guard.__state().duplicates +
  ' allowed=' + guard.__state().allowed +
  ' denied=' + guard.__state().denied +
  ' ptyWrites=' + ptyWrites);
process.exit(0);
