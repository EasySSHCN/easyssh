/* ============================================================
 * agent-chip.selftest.mjs — §1.2③ 认证 chip「Agent」三态 自测
 *
 * 运行：node ui/js/agent-chip.selftest.mjs
 * 期望：SELFTEST=PASS n=<断言条数>   且 exit=0
 *
 * 说明：ui/package.json 声明 "type":"module"，故可直接 import 同目录 agent-chip.js。
 * 本文件自带**最小 DOM stub**（document.getElementById / querySelector / 元素 style），
 * 不依赖 jsdom、不启动被测 exe、不改 Rust。
 *
 * 覆盖 4 条任务要求的判据：
 *   ① 选 Agent 未确认 ⇒ 回滚为原值
 *   ② 确认 ⇒ use_agent=true 且不再弹（确认函数调用次数不再增长）
 *   ③ 切回密钥 ⇒ use_agent=false 且原密钥字段值保留
 *   ④ 认证列文案 = Agent（且绝不等于「密钥」）
 * ============================================================ */
import {
  AUTH_PASSWORD, AUTH_KEY, AUTH_AGENT, AGENT_ACK_KEY,
  createAgentGuard, createAuthSwitch, authRecordFields, connectAuthFields,
  sessionAuthMode, isAgentSession, authLabel, readAck, writeAck, clearAck,
  applyAuthVisibility, t, initAgentChip, askAgentRisk,
} from './agent-chip.js';

let n = 0;
const fails = [];

/** 断言相等 */
function eq(name, actual, expected) {
  n += 1;
  if (actual !== expected) {
    fails.push(`${name}: 期望 ${JSON.stringify(expected)} 实得 ${JSON.stringify(actual)}`);
  }
}

/** 断言为真 */
function ok(name, cond, detail) {
  n += 1;
  if (!cond) fails.push(`${name}: ${detail || '断言为假'}`);
}

/* ---------- 最小 DOM stub ---------- */
function makeEl(id) {
  return {
    id,
    value: '',
    textContent: '',
    checked: false,
    disabled: false,
    options: [],
    style: { display: '' },
    classList: { _s: new Set(['hidden']), add(c) { this._s.add(c); }, remove(c) { this._s.delete(c); }, contains(c) { return this._s.has(c); } },
    _listeners: {},
    addEventListener(t, fn) { (this._listeners[t] = this._listeners[t] || []).push(fn); },
    removeEventListener(t, fn) { this._listeners[t] = (this._listeners[t] || []).filter((f) => f !== fn); },
    appendChild(child) { this.options.push(child); return child; },
    querySelector() { return null; },
  };
}

/** 装上 document stub（只提供 getElementById / querySelector / createElement / addEventListener） */
function installDom() {
  const els = new Map();
  const doc = {
    getElementById(id) { return els.get(id) || null; },
    querySelector(sel) { return sel && sel.startsWith('#') ? (els.get(sel.slice(1)) || null) : null; },
    createElement() { return makeEl(''); },
    addEventListener() {},
    removeEventListener() {},
    body: makeEl('body'),
  };
  for (const id of ['authtype', 'pwLabel', 'keyLabel', 'ppLabel', 'keyTools', 'agentHint', 'statusBar']) {
    els.set(id, makeEl(id));
  }
  globalThis.document = doc;
  return { doc, els };
}

/** 最小 storage stub（localStorage 等价物） */
function makeStorage() {
  const m = new Map();
  return {
    getItem: (k) => (m.has(k) ? m.get(k) : null),
    setItem: (k, v) => { m.set(k, String(v)); },
    removeItem: (k) => { m.delete(k); },
    _map: m,
  };
}

/* ============================================================
 * ① 选 Agent 但未确认（用户取消）⇒ 回滚为原值
 * ============================================================ */
{
  installDom();
  const storage = makeStorage();
  const ctrl = { value: AUTH_KEY }; // 用户原本是「密钥」
  let confirmCalls = 0;
  const guard = createAgentGuard({ storage, confirm: async () => { confirmCalls += 1; return false; } });
  const sw = createAuthSwitch({
    guard,
    getValue: () => ctrl.value,
    setValue: (v) => { ctrl.value = v; },
    apply: () => {},
  });

  const r = await sw.request(AUTH_AGENT);
  eq('①a 返回 ok=false', r.ok, false);
  eq('①b 标记 rollback', r.rollback, true);
  eq('①c 控件值回滚为 key', ctrl.value, AUTH_KEY);
  eq('①d 切换器内部状态回滚为 key', sw.value, AUTH_KEY);
  eq('①e 确认函数被调用 1 次', confirmCalls, 1);
  eq('①f 未写入 localStorage 标记', storage.getItem(AGENT_ACK_KEY), null);
  eq('①g 守卫仍是未确认态', guard.isAcked(), false);
  ok('①h localStorage 中不存在 agentAck=1', readAck(storage) === false, 'readAck 为真');
}

/* ============================================================
 * ② 确认 ⇒ use_agent = true；且之后不再弹（确认函数次数不增长）
 * ============================================================ */
{
  installDom();
  const storage = makeStorage();
  const ctrl = { value: AUTH_PASSWORD };
  let confirmCalls = 0;
  const guard = createAgentGuard({ storage, confirm: async () => { confirmCalls += 1; return true; } });
  const sw = createAuthSwitch({
    guard,
    getValue: () => ctrl.value,
    setValue: (v) => { ctrl.value = v; },
    apply: () => {},
  });

  const r1 = await sw.request(AUTH_AGENT);
  eq('②a 首次确认后 ok=true', r1.ok, true);
  eq('②b 首次确认 prompted=true', r1.prompted, true);
  eq('②c 首次确认 useAgent=true', r1.useAgent, true);
  eq('②d 控件值为 agent', ctrl.value, AUTH_AGENT);
  eq('②e 确认函数调用 1 次', confirmCalls, 1);
  eq('②f localStorage 标记已写入 1', storage.getItem(AGENT_ACK_KEY), '1');

  // 会话保存字段：use_agent 必须为 true
  const recFields = authRecordFields(sw.value, { password: 'pw-should-be-blanked', privateKey: 'C:/k/id_rsa', passphrase: 'pp' });
  eq('②g 会话记录 authtype=agent', recFields.authtype, AUTH_AGENT);
  eq('②h 会话记录 use_agent=true', recFields.use_agent, true);
  eq('②i 会话记录 password 置空', recFields.password, '');
  eq('②j 会话记录 privateKey 置空但保留键', recFields.privateKey, '');
  ok('②k 会话记录仍含 privateKey 键（未 delete）', Object.prototype.hasOwnProperty.call(recFields, 'privateKey'), '键被删除');
  ok('②l 会话记录仍含 passphrase 键（未 delete）', Object.prototype.hasOwnProperty.call(recFields, 'passphrase'), '键被删除');

  // 连接参数：Rust 侧字段名必须是 useAgent
  const cf = connectAuthFields(sw.value, { privateKey: '', password: 'pw-123' });
  eq('②m ssh_connect 传 useAgent=true', cf.useAgent, true);
  eq('②n 无私钥时降级凭据走 password', cf.password, 'pw-123');
  eq('②o 无私钥时不传 privateKey', cf.privateKey, undefined);

  // 再选一次（切走再切回）：确认函数调用次数不得增加
  await sw.request(AUTH_KEY);
  const r2 = await sw.request(AUTH_AGENT);
  eq('②p 再选 Agent 仍 ok', r2.ok, true);
  eq('②q 再选 Agent prompted=false', r2.prompted, false);
  eq('②r 确认函数总调用次数仍为 1（不再弹）', confirmCalls, 1);
  eq('②s guard.promptCount()=1', guard.promptCount(), 1);

  // 新建守卫（模拟重启渲染进程，同一 storage）也不应再弹
  let confirmCalls2 = 0;
  const guard2 = createAgentGuard({ storage, confirm: async () => { confirmCalls2 += 1; return true; } });
  const rr = await guard2.requestAgent();
  eq('②t 重启后读取到已确认标记', rr.ok, true);
  eq('②u 重启后不再弹窗', confirmCalls2, 0);
}

/* ============================================================
 * ③ 切回密钥 ⇒ use_agent = false 且原密钥字段值保留
 * ============================================================ */
{
  installDom();
  const storage = makeStorage();
  writeAck(storage); // 已确认，切 Agent 不弹
  const KEY_PATH = 'C:/Users/ZhenAn/.ssh/id_ed25519';
  const PASS = 'pp-keep-me';
  // 表单原值（切到 Agent 时不清空，这正是"切回可恢复"的前提）
  const vals = { password: '', privateKey: KEY_PATH, passphrase: PASS };
  const ctrl = { value: AUTH_KEY };
  const guard = createAgentGuard({ storage, confirm: async () => true });
  const sw = createAuthSwitch({ guard, getValue: () => ctrl.value, setValue: (v) => { ctrl.value = v; }, apply: () => {} });

  await sw.request(AUTH_AGENT);
  eq('③a 切到 Agent 成功', ctrl.value, AUTH_AGENT);
  eq('③b 切到 Agent 不再弹（已 ack）', guard.promptCount(), 0);
  // 表单值不得被清空（模拟 UI：切换只是显隐，不清 input.value）
  eq('③c 切到 Agent 后表单私钥路径未丢', vals.privateKey, KEY_PATH);

  const agentRec = authRecordFields(sw.value, vals);
  eq('③d Agent 记录 use_agent=true', agentRec.use_agent, true);

  const back = await sw.request(AUTH_KEY);
  eq('③e 切回密钥 ok', back.ok, true);
  eq('③f 切回密钥 useAgent=false', back.useAgent, false);
  eq('③g 控件值为 key', ctrl.value, AUTH_KEY);

  const keyRec = authRecordFields(sw.value, vals);
  eq('③h 切回后 authtype=key', keyRec.authtype, AUTH_KEY);
  eq('③i 切回后 use_agent=false', keyRec.use_agent, false);
  eq('③j 原私钥路径写回记录', keyRec.privateKey, KEY_PATH);
  eq('③k 原口令写回记录', keyRec.passphrase, PASS);
  ok('③l 切回后记录不含 use_agent=true', keyRec.use_agent !== true, 'use_agent 仍为 true');

  const kc = connectAuthFields(sw.value, vals);
  eq('③m 密钥连接 useAgent=false', kc.useAgent, false);
  eq('③n 密钥连接传原私钥路径', kc.privateKey, KEY_PATH);
  eq('③o 密钥连接传原口令', kc.passphrase, PASS);
  eq('③p 密钥连接不传 password', kc.password, undefined);

  // 密码方式同理
  const pwRec = authRecordFields(AUTH_PASSWORD, { password: 'secret' });
  eq('③q 密码方式 use_agent=false', pwRec.use_agent, false);
  eq('③r 密码方式 password 写回', pwRec.password, 'secret');
}

/* ============================================================
 * ④ 认证列文案：Agent 会话显示 Agent，绝不显示「密钥」
 * ============================================================ */
{
  installDom();
  // 最典型的坑：use_agent=true 但 authtype 仍残留 'key' / privateKey 也还在
  const agentRec = { host: 'h', port: 22, username: 'u', authtype: 'key', privateKey: 'C:/k/id_rsa', use_agent: true };
  eq('④a authtype=key+use_agent ⇒ 判为 agent', sessionAuthMode(agentRec), AUTH_AGENT);
  eq('④b 认证列文案 = Agent', authLabel(agentRec), 'Agent');
  ok('④c 认证列不等于密钥', authLabel(agentRec) !== '密钥', '仍显示为密钥');
  eq('④d isAgentSession 判真', isAgentSession(agentRec), true);

  eq('④e 纯 agent 记录文案', authLabel({ authtype: 'agent' }), 'Agent');
  eq('④f use_agent=true 记录文案', authLabel({ use_agent: true }), 'Agent');
  eq('④g useAgent=true 记录文案', authLabel({ useAgent: true }), 'Agent');

  eq('④h 密钥会话仍显示密钥', authLabel({ authtype: 'key', privateKey: 'C:/k/id_rsa' }), '密钥');
  eq('④i 密码会话显示密码', authLabel({ authtype: 'password' }), '密码');
  eq('④j 空记录回落密码', authLabel(null), '密码');
  eq('④k 认证列文案不受 use_agent=false 影响', authLabel({ authtype: 'key', privateKey: 'k', use_agent: false }), '密钥');

  // 保存 → 重新载入（模拟 config.json 往返）后仍是 Agent
  const saved = { host: 'h', port: 22, username: 'u', ...authRecordFields(AUTH_AGENT, {}) };
  eq('④l 保存后重新载入判为 agent', sessionAuthMode(JSON.parse(JSON.stringify(saved))), AUTH_AGENT);
  eq('④m 保存后重新载入文案 = Agent', authLabel(JSON.parse(JSON.stringify(saved))), 'Agent');
}

/* ============================================================
 * ⑤ 显隐与存储边界（补充判据）
 * ============================================================ */
{
  const { els } = installDom();
  applyAuthVisibility(globalThis.document, AUTH_AGENT);
  eq('⑤a Agent：密码框隐藏', els.get('pwLabel').style.display, 'none');
  eq('⑤b Agent：私钥框隐藏', els.get('keyLabel').style.display, 'none');
  eq('⑤c Agent：口令框隐藏', els.get('ppLabel').style.display, 'none');
  eq('⑤d Agent：密钥工具区隐藏', els.get('keyTools').style.display, 'none');
  eq('⑤e Agent：Agent 提示行显示', els.get('agentHint').style.display, 'block');

  applyAuthVisibility(globalThis.document, AUTH_KEY);
  eq('⑤f 密钥：密码框隐藏', els.get('pwLabel').style.display, 'none');
  eq('⑤g 密钥：私钥框显示', els.get('keyLabel').style.display, 'flex');
  eq('⑤h 密钥：Agent 提示行隐藏', els.get('agentHint').style.display, 'none');

  applyAuthVisibility(globalThis.document, AUTH_PASSWORD);
  eq('⑤i 密码：密码框显示', els.get('pwLabel').style.display, 'flex');
  eq('⑤j 密码：私钥框隐藏', els.get('keyLabel').style.display, 'none');

  const st = makeStorage();
  eq('⑤k 未确认读标记 false', readAck(st), false);
  writeAck(st);
  eq('⑤l 写标记后 true', readAck(st), true);
  clearAck(st);
  eq('⑤m 清除后 false', readAck(st), false);
  // 无 storage 时不得抛错
  ok('⑤n storage 为 null 不抛错', (() => { try { readAck(null); writeAck(null); return true; } catch { return false; } })(), '抛错');
  // 守卫在 confirm 抛错时按"取消"处理（回滚优先，防止误放行）
  installDom();
  const guardThrow = createAgentGuard({ storage: makeStorage(), confirm: async () => { throw new Error('boom'); } });
  const rThrow = await guardThrow.requestAgent();
  eq('⑤o 确认函数抛错 ⇒ 视为取消', rThrow.ok, false);
  eq('⑤p 抛错后仍未确认', guardThrow.isAcked(), false);
}

/* ============================================================
 * ⑥ 四语文案键：auth.agent / auth.agentRiskTitle / auth.agentRiskBody / auth.agentRiskAck
 *    直接加载真实字典 ui/assets/i18n-dict.js（经典脚本，ESM 下求值即挂 globalThis），
 *    断言四个键在 zh-CN / en 均有译文，且 zh-TW / ko 也已补齐；并且 agent-chip.t() 真的走通。
 * ============================================================ */
{
  await import('../assets/i18n-dict.js');
  const I = globalThis.EasySSH_I18N;
  ok('⑥a i18n 字典已加载', !!I && !!I.keyed, '未取到 window.EasySSH_I18N.keyed');
  const KEYS = ['auth.agent', 'auth.agentRiskTitle', 'auth.agentRiskBody', 'auth.agentRiskAck'];
  for (const k of KEYS) {
    const row = I && I.keyed && I.keyed[k];
    ok(`⑥b ${k} 存在`, !!row, '缺键');
    ok(`⑥c ${k} 有中文`, !!(row && row['zh-CN']), '缺 zh-CN');
    ok(`⑥d ${k} 有英文`, !!(row && row.en), '缺 en');
    ok(`⑥e ${k} 四语齐全`, !!(row && row['zh-TW'] && row.ko), '缺 zh-TW 或 ko');
  }
  // 命名键取值链路：agent-chip.t() → window.EasySSH_I18N.tk()
  const enTitle = t('auth.agentRiskTitle', 'en');
  eq('⑥f t(en) 取到英文标题', enTitle, 'Enable SSH Agent authentication?');
  ok('⑥g t(en) 不含中文', !/[\u4e00-\u9fff]/.test(enTitle), '仍是中文');
  eq('⑥h t(zh-CN) 取到中文标题', t('auth.agentRiskTitle', 'zh-CN'), '启用 SSH Agent 认证？');
  eq('⑥i auth.agent 恒为 Agent', t('auth.agent', 'en'), 'Agent');
  eq('⑥j tk 未知键回落 fallback', I.tk('en', 'auth.noSuchKey', 'FB'), 'FB');
  // 静态中文原文键（index.html/提示行走零侵入替换）：英文必须存在
  const plain = I.dict.en;
  ok('⑥k 英文表含风险正文', !!plain['使用 Windows OpenSSH Agent 中的密钥认证；若 agent 未启动会降级到原有认证方式；远端无法借此签名，除非启用转发（本版未实现）。'], '缺英文正文');
  ok('⑥l 英文表含确认项', !!plain['我已了解上述风险'], '缺英文确认项');
  ok('⑥m 英文表含 Agent 提示行', !!plain['使用 Windows OpenSSH Agent（本机 ssh-agent 服务）中的密钥，私钥不出 agent；agent 未启动时自动降级到原认证方式。'], '缺英文提示行');
  ok('⑥n zh-TW 表含风险正文', !!(I.dict['zh-TW'] && I.dict['zh-TW']['启用 SSH Agent 认证？']), '缺 zh-TW 标题');
  ok('⑥o ko 表含风险正文', !!(I.dict.ko && I.dict.ko['启用 SSH Agent 认证？']), '缺 ko 标题');
}

/* ============================================================
 * ⑦ 真实接线：initAgentChip 注入选项 + 风险弹窗"必须勾选才放行"
 *    这一块直接跑 agent-chip.js 的生产路径（initAgentChip / askAgentRisk），
 *    不是只测纯函数——对应 AGENTS「入口点击后要有可观测状态变化」的自查要求。
 * ============================================================ */
{
  // 带事件派发能力的 DOM stub
  const els = new Map();
  const mk = (id) => {
    const el = makeEl(id);
    el.emit = (t) => { for (const fn of (el._listeners[t] || []).slice()) fn({ target: el, key: undefined, preventDefault() {} }); };
    return el;
  };
  for (const id of ['authtype', 'pwLabel', 'keyLabel', 'ppLabel', 'keyTools', 'agentHint', 'statusBar',
    'agentRiskModal', 'agentRiskTitle', 'agentRiskBody', 'agentRiskAck', 'agentRiskChk', 'agentRiskOk', 'agentRiskCancel']) {
    els.set(id, mk(id));
  }
  const docListeners = {};
  globalThis.document = {
    getElementById: (id) => els.get(id) || null,
    querySelector: (s) => (s && s.startsWith('#') ? (els.get(s.slice(1)) || null) : null),
    createElement: () => mk(''),
    addEventListener: (t, fn) => { (docListeners[t] = docListeners[t] || []).push(fn); },
    removeEventListener: (t, fn) => { docListeners[t] = (docListeners[t] || []).filter((f) => f !== fn); },
    body: mk('body'),
  };

  // ⑦A 注入 Agent 选项（幂等）
  initAgentChip();
  const opts1 = els.get('authtype').options;
  eq('⑦a 注入 1 个 Agent 选项', opts1.length, 1);
  eq('⑦b 选项 value=agent', opts1[0].value, AUTH_AGENT);
  eq('⑦c 选项文案 = Agent', opts1[0].textContent, 'Agent');
  initAgentChip();
  eq('⑦d 重复初始化不重复注入', els.get('authtype').options.length, 1);

  // ⑦E 弹窗文案按语言填充（zh-CN 默认）
  eq('⑦e 弹窗标题已填充', els.get('agentRiskTitle').textContent, '启用 SSH Agent 认证？');
  ok('⑦f 弹窗正文含"未实现"限定', /本版未实现/.test(els.get('agentRiskBody').textContent), '正文缺"本版未实现"');
  eq('⑦g 确认项已填充', els.get('agentRiskAck').textContent, '我已了解上述风险');

  // ⑦H 未勾选时点「启用 Agent」不放行
  const p1 = askAgentRisk();
  let settled1 = null;
  p1.then((v) => { settled1 = v; });
  await Promise.resolve();
  eq('⑦h 打开时 OK 按钮禁用', els.get('agentRiskOk').disabled, true);
  els.get('agentRiskOk').emit('click');
  await Promise.resolve();
  eq('⑦i 未勾选点 OK 不 resolve', settled1, null);
  els.get('agentRiskCancel').emit('click');
  eq('⑦j 点取消 ⇒ resolve(false)', await p1, false);
  eq('⑦k 取消后弹窗关闭', els.get('agentRiskModal').classList.contains('hidden'), true);

  // ⑦L 勾选后点 OK ⇒ resolve(true)
  const p2 = askAgentRisk();
  els.get('agentRiskChk').checked = true;
  els.get('agentRiskChk').emit('change');
  eq('⑦m 勾选后 OK 按钮可用', els.get('agentRiskOk').disabled, false);
  els.get('agentRiskOk').emit('click');
  eq('⑦n 勾选并确认 ⇒ resolve(true)', await p2, true);
  eq('⑦o 确认后弹窗关闭', els.get('agentRiskModal').classList.contains('hidden'), true);

  // ⑦P Esc 关闭视为取消（不产生授权）
  const p3 = askAgentRisk();
  for (const fn of (docListeners.keydown || []).slice()) {
    fn({ key: 'Escape', preventDefault() {} });
  }
  eq('⑦q Esc ⇒ resolve(false)', await p3, false);
}

/* ---------- 汇总 ---------- */
if (fails.length === 0) {
  process.stdout.write(`SELFTEST=PASS n=${n}\n`);
  process.exit(0);
}
process.stdout.write(`SELFTEST=FAIL n=${n} fail=${fails.length}\n`);
for (const f of fails) process.stdout.write('  - ' + f + '\n');
process.exit(1);
