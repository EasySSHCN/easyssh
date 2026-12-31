/* ============================================================
 * terminal.js — 终端与连接（从 renderer.js 提取）
 * 职责：xterm 终端创建/查找条/剪贴板、标签页、连接表单、
 *       connectSsh 统一连接流程（主密码校验 + 指纹确认）、
 *       断线重连/自动重连、密钥生成与安装、数据/断开事件。
 * ============================================================ */
/* global Terminal, FitAddon, SearchAddon */
import { $ } from './dom.js';
import { sanitizeTitle } from './title-sanitize.js'; // §3.3⑤ OSC 标题注入防护(纯函数,无 DOM 依赖)
import { DRAG_THRESHOLD_PX, isDragGesture, clampSidebarWidth, clampQuickbarHeight } from './layout-drag.js'; // R-20261230-002 分隔条拖拽(纯函数,无 DOM 依赖)
import { tabs, activeId, setActiveId, sessions, pendingSess, setPendingSess, ver, appSettings } from './state.js';
import { masterLocked, saveSessionsGuard } from './masterpw.js';
import { renderSessions } from './sessions.js';
import { collectGatewayForm, resetGatewayForm } from './gateway.js';
import { collectKnockForm, resetKnockForm, knockFailHint } from './knock.js'; // R-20261122-001 端口敲门
// v5.4/§1.2③ Phase 1：认证方式第三态 Agent（首选项风险确认 + 回滚 + 记录/连接字段映射）
import {
  AUTH_AGENT, AUTH_KEY, AUTH_PASSWORD,
  authSwitch, initAgentChip, setAuthMode,
  connectAuthFields, authRecordFields,
} from './agent-chip.js';
import './palette.js'; // v5(M4) F-M4-05 全局命令面板(副作用引入:注册 Ctrl+Shift+P 全局快捷键)

/* ---------- xterm ----------
 * v5(M4) F-M4-01 终端分屏:
 * - tab 结构扩展:tab.panes = [ { id, opts, term, fit, el, search, webgl, disconnected, ... } ],
 *   tab.activePane 指向活动窗格;tab.term/fit/el/search/webgl/disconnected 均为
 *   委派到活动窗格的 getter/setter(旧代码 tab.term.write 等零改动兼容)。
 * - tab.id 始终等于「活动窗格」的连接 id:SFTP/端口转发/快捷命令等外部模块
 *   都按 tabs.get(activeId).id 工作,活动窗格切换时同步换绑。
 * - 每个 pane 独立 xterm 实例 + 独立 SSH 会话;布局变化/窗口 resize 后逐窗格 fit()。
 */
function defineTabPaneAccessors(tab) {
  const cur = () => tab.panes[Math.min(tab.activePane, tab.panes.length - 1)] || tab.panes[0];
  for (const prop of ['term', 'fit', 'search', 'webgl']) {
    Object.defineProperty(tab, prop, { get() { const p = cur(); return p ? p[prop] : undefined; }, set(v) { const p = cur(); if (p) p[prop] = v; }, configurable: true });
  }
  Object.defineProperty(tab, 'disconnected', {
    get() { const p = cur(); return p ? p.disconnected : true; },
    set(v) { const p = cur(); if (p) p.disconnected = v; },
    configurable: true,
  });
  Object.defineProperty(tab, 'el', { get() { return tab._wrap; }, configurable: true });
}

function makeTerm(tab) {
  const wrap = document.createElement('div');
  wrap.className = 'split-wrap active';
  wrap.dataset.id = tab.id;
  wrap.dataset.layout = 'single';
  $('#terminalArea').insertBefore(wrap, $('#statusBar'));
  tab._wrap = wrap;
  tab.panes = [];
  tab.activePane = 0;
  tab.layout = 'single';
  applySplitTemplate(tab); // v5(beta) 任务二:single 也统一走 JS 模板(清除可能残留的分隔条)
  defineTabPaneAccessors(tab);
  addPaneShell(tab);
  return tab;
}

/* 创建一个窗格外壳(xterm 实例 + 关闭按钮),加入 tab.panes 并返回窗格对象 */
function addPaneShell(tab) {
  const host = document.createElement('div');
  host.className = 'term-host pane';
  host.innerHTML = '<button class="pane-close" title="关闭窗格" aria-label="关闭窗格"><svg class="icon" style="width:11px;height:11px"><use href="#i-x"/></svg></button>';
  tab._wrap.appendChild(host);
  const pane = { id: null, opts: null, name: tab.name, term: null, fit: null, search: null, webgl: null, el: host, disconnected: true, userClosed: false, _autoRetries: 0, _autoTimer: null, _cdTimer: null, _restoreBuf: '', _discAt: 0, mirror: null, _mirrors: null };
  makePaneTerm(tab, pane);
  tab.panes.push(pane);
  host.addEventListener('click', (e) => {
    if (e.target.closest('.pane-close')) { closePane(tab, pane); return; }
    setActivePane(tab, pane);
  });
  host.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    // v5(beta) 任务四:只读镜像窗格不接收粘贴(输入禁用)
    if (pane.mirror) { $('#statusBar').textContent = '只读镜像窗格不可输入'; return; }
    pasteToTerm(pane.term);
  });
  updatePaneChrome(tab);
  return pane;
}

/* 单个窗格的 xterm 初始化(原 makeTerm 主体,作用域从 tab 改为 pane) */
function makePaneTerm(tab, pane) {
  const term = new Terminal({
    fontSize: 14,
    fontFamily: 'Consolas, "Courier New", monospace',
    cursorBlink: true,
    theme: { background: '#1e1e2e', foreground: '#cdd6f4' },
    scrollback: Number(appSettings.scrollback) || 5000, // v2.11 回滚行数可配置(5000/10000/50000)
  });
  const fit = new FitAddon.FitAddon();
  term.loadAddon(fit);
  // v2.11 查找插件(与 addon-fit 同样以 UMD script 方式加载,全局 SearchAddon)
  if (window.SearchAddon) {
    const search = new SearchAddon.SearchAddon();
    term.loadAddon(search);
    pane.search = search;
    search.onDidChangeResults(({ resultIndex, resultCount }) => {
      if (tabs.get(activeId) === tab) {
        $('#findCount').textContent = resultCount > 0 ? (resultIndex + 1) + '/' + resultCount : (resultIndex === -1 && resultCount > 0 ? '' : '');
      }
    });
  }
  term.open(pane.el);

  // v5 M2 F-M2-04:WebGL 渲染器(GPU 加速,xterm open 后加载)
  // 失败路径:WebglAddon 全局缺失(vendor 未加载)/构造抛错(WebGL2 不可用,如远程桌面、老驱动)
  // /运行期 onContextLoss(GPU 上下文丢失)→ 统一回退 DOM 渲染器并 console.warn 记录。
  initWebglRenderer(pane, term);

  term.onData((d) => {
    // v5(beta) 任务四:镜像窗格不绑定回传(输入禁用 = 不向 SSH 连接写数据)
    if (pane.mirror) return;
    if (pane.disconnected) {
      if (/\r|\n/.test(d)) reconnectPane(tab, pane); // 断开后按回车自动重连
      return;
    }
    window.easyssh.write(pane.id, d);
    // v5.2.0 F-R10-13 批量命令广播:开启时把本次按键同步写入【跨所有标签】的其它
    // 已连接、非 mirror 窗格;断开窗格自动跳过,重连后下次输入自动重新纳入。
    if (broadcastOn) broadcastKey(pane, d);
  });
  term.onResize(({ cols, rows }) => {
    if (pane.id && !pane.disconnected) window.easyssh.resize(pane.id, cols, rows);
  });
  // §3.3⑤ OSC 标题注入防护:xterm 只在 OSC 0/OSC 2 时触发 onTitleChange(OSC 1 仅改图标名),
  // 这是远端标题进入前端的唯一入口 —— 必须经 applyRemoteTitle → sanitizeTitle 才能落到
  // 标签页/窗口标题/aria-label;任何新增标题展示点都要走同一出口,不得直接读 raw。
  term.onTitleChange((raw) => applyRemoteTitle(tab, pane, raw));

  pane.term = term;
  pane.fit = fit;
  term.focus();
  // v2.11 终端快捷键:Ctrl+F 查找 / Ctrl+Shift+C 复制选中 / Ctrl+Shift+V 粘贴
  // (Ctrl+C 不拦截,正常发送中断信号;Ctrl+F 打开查找条,Shift+回车查找上一个)
  term.attachCustomKeyEventHandler((e) => {
    if (e.type !== 'keydown') return true;
    if ((e.ctrlKey || e.metaKey) && !e.shiftKey && (e.key === 'f' || e.key === 'F')) {
      openFindBar();
      return false;
    }
    if ((e.ctrlKey || e.metaKey) && e.shiftKey) {
      const k = (e.key || '').toLowerCase();
      if (k === 'c') { copySelection(term); return false; }
      if (k === 'v') { pasteToTerm(term); return false; }
    }
    return true;
  });
  // v2.11 选中即复制(开关开启时,选中变化即写入剪贴板)
  term.onSelectionChange(() => {
    if (!appSettings.copyOnSelect) return;
    const sel = term.getSelection();
    if (sel) { try { navigator.clipboard.writeText(sel); } catch {} }
  });
  return pane;
}

/* ---------- v5(beta) 任务二:分隔条拖拽调比例 + localStorage 持久化 ----------
 * - split2v/split2h/grid 的 Grid 模板改由 JS 生成(fr 值可实时更新),single 保持纯 CSS;
 * - 分隔条 .split-sep 为独立 Grid 轨道(6px 热区),拖拽改 fr、双击恢复等分;
 * - 比例按布局类型存 localStorage('easyssh.split.ratio'),新会话/重启自动恢复;
 * - 拖拽期间 body.split-dragging 禁用文本选择;分隔条非窗格子元素,不触发活动窗格高亮。
 */
const SPLIT_SEP_PX = 6;           // 分隔条轨道宽/高(拖拽热区 ≥6px)
const SPLIT_RATIO_MIN = 0.15;     // 比例下限
const SPLIT_RATIO_MAX = 0.85;     // 比例上限
const SPLIT_LS_KEY = 'easyssh.split.ratio';
const SPLIT_RATIO_DEF = 0.5;      // 等分默认值

function clampSplitRatio(v) {
  const n = Number(v);
  if (!isFinite(n)) return SPLIT_RATIO_DEF;
  return Math.min(SPLIT_RATIO_MAX, Math.max(SPLIT_RATIO_MIN, n));
}
function loadSplitRatios() {
  try { return JSON.parse(localStorage.getItem(SPLIT_LS_KEY) || '{}') || {}; } catch { return {}; }
}
/* layout→val: split2v/split2h 存数字(首个 fr 比例);grid 存 { c, r }(列/行比例) */
function saveSplitRatio(layout, val) {
  try {
    const all = loadSplitRatios();
    all[layout] = val;
    localStorage.setItem(SPLIT_LS_KEY, JSON.stringify(all));
  } catch { /* localStorage 不可用时静默(仅失去持久化) */ }
}

/* 按布局 + 持久化比例生成分屏 Grid 模板(inline style 覆盖 style.css 基准 1fr 1fr) */
function applySplitTemplate(tab) {
  if (!tab || !tab._wrap) return;
  const wrap = tab._wrap;
  // 每次重建:清掉旧分隔条与窗格占位,避免跨布局残留
  wrap.querySelectorAll('.split-sep').forEach((s) => s.remove());
  for (const p of tab.panes) p.el.style.gridArea = '';
  const layout = tab.layout;
  if (layout === 'single') {
    wrap.style.gridTemplateColumns = '1fr';
    wrap.style.gridTemplateRows = '1fr';
    return;
  }
  const saved = loadSplitRatios();
  const place = (el, css) => { for (const k in css) el.style[k] = css[k]; };
  const getSep = (cls, area) => {
    let sep = wrap.querySelector('.split-sep[data-area="' + area + '"]');
    if (!sep) {
      sep = document.createElement('div');
      sep.className = 'split-sep ' + cls;
      sep.dataset.area = area;
      wrap.appendChild(sep);
      attachSplitDrag(tab, sep, area);
    }
    return sep;
  };
  if (layout === 'split2v') {
    const a = clampSplitRatio(saved.split2v);
    wrap.style.gridTemplateColumns = a + 'fr ' + SPLIT_SEP_PX + 'px ' + (1 - a) + 'fr';
    wrap.style.gridTemplateRows = '1fr';
    if (tab.panes[0]) place(tab.panes[0].el, { gridArea: '1 / 1' });
    if (tab.panes[1]) place(tab.panes[1].el, { gridArea: '1 / 3' });
    place(getSep('v', 'col'), { gridArea: '1 / 2' });
  } else if (layout === 'split2h') {
    const a = clampSplitRatio(saved.split2h);
    wrap.style.gridTemplateColumns = '1fr';
    wrap.style.gridTemplateRows = a + 'fr ' + SPLIT_SEP_PX + 'px ' + (1 - a) + 'fr';
    if (tab.panes[0]) place(tab.panes[0].el, { gridArea: '1 / 1' });
    if (tab.panes[1]) place(tab.panes[1].el, { gridArea: '3 / 1' });
    place(getSep('h', 'row'), { gridArea: '2 / 1' });
  } else if (layout === 'grid') {
    const g = saved.grid || {};
    const c = clampSplitRatio(g.c);
    const r = clampSplitRatio(g.r);
    wrap.style.gridTemplateColumns = c + 'fr ' + SPLIT_SEP_PX + 'px ' + (1 - c) + 'fr';
    wrap.style.gridTemplateRows = r + 'fr ' + SPLIT_SEP_PX + 'px ' + (1 - r) + 'fr';
    // 四宫格固定占位:窗格按数组顺序放 2×2,分隔条贯穿中列/中行
    const cells = ['1 / 1', '1 / 3', '3 / 1', '3 / 3'];
    tab.panes.forEach((p, i) => { if (cells[i]) place(p.el, { gridArea: cells[i] }); });
    place(getSep('v', 'col'), { gridColumn: '2', gridRow: '1 / -1' });
    place(getSep('h', 'row'), { gridRow: '2', gridColumn: '1 / -1' });
  } else if (layout === 'split12') {
    // v5.0.8/R-011 自定义 1+2 布局:左侧大窗格通栏占两行,右侧上下两个小窗格
    const g = saved.split12 || {};
    const c = clampSplitRatio(g.c);
    const r = clampSplitRatio(g.r);
    wrap.style.gridTemplateColumns = c + 'fr ' + SPLIT_SEP_PX + 'px ' + (1 - c) + 'fr';
    wrap.style.gridTemplateRows = r + 'fr ' + SPLIT_SEP_PX + 'px ' + (1 - r) + 'fr';
    if (tab.panes[0]) place(tab.panes[0].el, { gridArea: '1 / 1 / 3 / 2' });
    if (tab.panes[1]) place(tab.panes[1].el, { gridArea: '1 / 3' });
    if (tab.panes[2]) place(tab.panes[2].el, { gridArea: '3 / 3' });
    place(getSep('v', 'col'), { gridColumn: '2', gridRow: '1 / -1' });
    place(getSep('h', 'row'), { gridRow: '2', gridColumn: '3' });
  }
}

/* 分隔条拖拽:pointer capture + pointermove 实时改 fr;持久化收敛到拖拽结束落盘 */
function attachSplitDrag(tab, sep, area) {
  let dragging = false;
  let rafPending = false;
  const ratioFromEvent = (e) => {
    const rect = tab._wrap.getBoundingClientRect();
    if (area === 'col') {
      return (e.clientX - rect.left - SPLIT_SEP_PX / 2) / Math.max(1, rect.width - SPLIT_SEP_PX);
    }
    return (e.clientY - rect.top - SPLIT_SEP_PX / 2) / Math.max(1, rect.height - SPLIT_SEP_PX);
  };
  const applyRatio = (ratio) => {
    const a = clampSplitRatio(ratio);
    const wrap = tab._wrap;
    if (tab.layout === 'split2v' || tab.layout === 'split12' || (tab.layout === 'grid' && area === 'col')) {
      wrap.style.gridTemplateColumns = a + 'fr ' + SPLIT_SEP_PX + 'px ' + (1 - a) + 'fr';
    } else {
      wrap.style.gridTemplateRows = a + 'fr ' + SPLIT_SEP_PX + 'px ' + (1 - a) + 'fr';
    }
    // xterm 尺寸随 fr 变化,合并到帧内统一 fit
    if (!rafPending) {
      rafPending = true;
      requestAnimationFrame(() => { rafPending = false; fitAllPanes(tab); });
    }
  };
  const persistRatio = () => {
    // 从当前模板反读比例落盘(与拖拽终态严格一致)
    const m = area === 'col'
      ? (tab._wrap.style.gridTemplateColumns || '').match(/^([\d.]+)fr/)
      : (tab._wrap.style.gridTemplateRows || '').match(/^([\d.]+)fr/);
    const val = clampSplitRatio(m ? m[1] : SPLIT_RATIO_DEF);
    if (tab.layout === 'grid' || tab.layout === 'split12') {
      const cur = loadSplitRatios()[tab.layout] || {};
      saveSplitRatio(tab.layout, area === 'col' ? { ...cur, c: val } : { ...cur, r: val });
    } else {
      saveSplitRatio(tab.layout, val);
    }
  };
  sep.addEventListener('pointerdown', (e) => {
    e.preventDefault();
    e.stopPropagation(); // 不触发下方窗格的点击激活
    dragging = true;
    try { sep.setPointerCapture(e.pointerId); } catch {}
    sep.classList.add('dragging');
    document.body.classList.add('split-dragging'); // 拖拽期间禁用文本选择
  });
  sep.addEventListener('pointermove', (e) => {
    if (dragging) applyRatio(ratioFromEvent(e));
  });
  const finish = () => {
    if (!dragging) return;
    dragging = false;
    sep.classList.remove('dragging');
    document.body.classList.remove('split-dragging');
    persistRatio();
    fitAllPanes(tab);
  };
  sep.addEventListener('pointerup', finish);
  sep.addEventListener('pointercancel', finish);
  // 双击恢复等分(并按当前布局持久化)
  sep.addEventListener('dblclick', (e) => {
    e.preventDefault();
    applyRatio(SPLIT_RATIO_DEF);
    persistRatio();
  });
}

/* ---------- v5(M4) 分屏:活动窗格 / 布局 / 焦点 / fit ---------- */
/* 活动窗格高亮 + tab.id 换绑到活动窗格连接 + 状态栏 + 逐窗格 fit */
function setActivePane(tab, pane) {
  const idx = tab.panes.indexOf(pane);
  if (idx < 0) return;
  tab.activePane = idx;
  tab.panes.forEach((p) => p.el.classList.toggle('active-pane', p === pane));
  syncTabPrimaryId(tab);
  // §3.3⑤:切换窗格后,标签页/窗口标题跟着活动窗格的(已净化)标题走
  tab.remoteTitle = pane.remoteTitle || '';
  updateTabTitle(tab);
  if (tabs.get(activeId) === tab) updateDocumentTitle();
  $('#statusBar').textContent = pane.disconnected
    ? pane.name + ' 已断开 — 在终端按回车重连'
    : '已连接: ' + tab.name + (tab.panes.length > 1 ? '(窗格 ' + (idx + 1) + '/' + tab.panes.length + ')' : '');
  requestAnimationFrame(() => fitAllPanes(tab));
  pane.term.focus();
}

/* tab.id 换绑到活动窗格的连接 id(SFTP/转发/快捷命令等外部模块都按 tab.id 工作) */
function syncTabPrimaryId(tab) {
  const pane = tab.panes[tab.activePane];
  if (!pane || !pane.id || pane.id === tab.id) return;
  tabs.delete(tab.id);
  tab.id = pane.id;
  tabs.set(tab.id, tab);
  tab._wrap.dataset.id = tab.id;
  if (tab.tabEl) tab.tabEl.dataset.id = tab.id;
}

/* 布局变化/窗口 resize 后对所有窗格逐个 fit(可见性由 .split-wrap.active 保证) */
function fitAllPanes(tab) {
  if (!tab || !tab.panes) return;
  for (const p of tab.panes) { try { p.fit.fit(); } catch {} }
}

/* 切换布局;不足的窗格自动补开(每格独立会话,连到同一服务器) */
function setLayout(tab, layout) {
  if (!tab) return;
  tab.layout = layout;
  tab._wrap.dataset.layout = layout;
  const need = layout === 'grid' ? 4 : layout === 'split12' ? 3 : (layout === 'split2v' || layout === 'split2h') ? 2 : 1;
  if (layout === 'single') {
    // 恢复单屏:仅保留活动窗格,其余窗格关闭
    while (tab.panes.length > 1) closePane(tab, tab.panes[tab.panes.length - 1]);
  } else {
    while (tab.panes.length < need) addSessionPane(tab);
  }
  applySplitTemplate(tab); // v5(beta) 任务二:布局模板由 JS 生成(含持久化比例)
  updatePaneChrome(tab);
  requestAnimationFrame(() => fitAllPanes(tab));
}

/* 新增窗格并按当前标签的会话参数开一条独立连接 */
function addSessionPane(tab) {
  if (!tab.opts) return null;
  const pane = addPaneShell(tab);
  setActivePane(tab, pane);
  pane.term.write('\x1b[33m[新窗格: 正在连接 ' + tab.opts.host + ' ...]\x1b[0m\r\n');
  connectPane(tab, pane, tab.opts).then((ok) => {
    if (ok) {
      pane.term.write('\x1b[32m[已连接 ' + tab.opts.host + ']\x1b[0m\r\n');
      $('#statusBar').textContent = '已连接: ' + tab.name;
    }
    updatePaneChrome(tab);
    if (broadcastOn) updateBroadcastStatus(); // v5.2.0 F-R10-13:新窗格连接成功后刷新广播计数(尚未连接时为断开,自动跳过)
  });
  return pane;
}

/* 窗格关闭按钮显隐(单窗格时不显示,保留至少一个窗格) */
function updatePaneChrome(tab) {
  const multi = tab.panes.length > 1;
  for (const p of tab.panes) {
    const btn = p.el.querySelector('.pane-close');
    if (btn) btn.classList.toggle('has-panes', multi);
  }
}

function closePane(tab, pane, opts) {
  const force = !!(opts && opts.force);
  if (tab.panes.length <= 1 && !force) {
    $('#statusBar').textContent = '分屏至少保留一个窗格(关闭标签请用标签上的 ×)';
    return;
  }
  pane.userClosed = true;
  stopRetryCountdown(pane);
  clearTimeout(pane._autoTimer);
  if (pane.id) window.easyssh.disconnect(pane.id);
  const idx = tab.panes.indexOf(pane);
  try { pane.term.dispose(); } catch {}
  pane.el.remove();
  tab.panes.splice(idx, 1);
  // v5(beta) 任务四:镜像联动——关闭数据源时连带关闭其镜像(force 关闭,不受"至少一格"限制)
  if (pane._mirrors) {
    for (const m of pane._mirrors.slice()) closePane(tab, m, { force: true });
    pane._mirrors = null;
  }
  if (pane.mirror && Array.isArray(pane.mirror._mirrors)) {
    const mi = pane.mirror._mirrors.indexOf(pane);
    if (mi >= 0) pane.mirror._mirrors.splice(mi, 1);
  }
  if (tab.activePane >= tab.panes.length) tab.activePane = tab.panes.length - 1;
  applySplitTemplate(tab); // v5(beta) 任务二:窗格数变化后重建占位与分隔条
  updatePaneChrome(tab);
  setActivePane(tab, tab.panes[tab.activePane]);
  if (broadcastOn) updateBroadcastStatus(); // v5.2.0 F-R10-13:窗格数变化后刷新广播状态栏
}

/* ---------- v5(beta) 任务四:只读镜像窗格 ----------
 * 与活动窗格(数据源)同一 SSH 会话的只读副本:输出实时同步(onData 路由时向源的所有
 * 镜像补写同一份数据),输入禁用(makePaneTerm onData 直接 return,不绑回传)。
 * 镜像 pane 无独立连接 id;计入布局数组,关闭/切换逻辑与普通窗格一致。
 * 边界:断线提示只出现在数据源窗格(镜像只同步数据流,不同步状态文案);
 * 镜像的镜像自动落到其数据源;数据源关闭时镜像连带关闭。 */
function addMirrorPane(tab) {
  if (!tab || !tab.panes) return null;
  let src = tab.panes[tab.activePane];
  if (src && src.mirror) src = src.mirror; // 镜像的镜像 → 使用其数据源
  if (!src || !src.id || src.disconnected) {
    $('#statusBar').textContent = '镜像窗格需要一个已连接的窗格作为数据源';
    return null;
  }
  const pane = addPaneShell(tab);
  pane.mirror = src;
  pane.el.classList.add('mirror');
  pane.el.title = '只读镜像: ' + sanitizeTitle(src.name || tab.name, 'EasySSH'); // §3.3⑤:标题属性同样走净化
  (src._mirrors = src._mirrors || []).push(pane);
  try { pane.term.options.cursorBlink = false; } catch {}
  pane.term.write('\x1b[36m[只读镜像] 实时同步: ' + (src.name || tab.name) + '(输入已禁用)\x1b[0m\r\n');
  const hist = exportBufferText(src.term);
  if (hist) pane.term.write(hist + '\r\n'); // 回放数据源当前 scrollback,镜像即看即所得
  setActivePane(tab, pane);
  $('#statusBar').textContent = '已创建只读镜像窗格(源: ' + (src.name || tab.name) + ')';
  return pane;
}

/* Ctrl+Shift+D 循环切换布局:单屏 → 左右 → 上下 → 四宫格 → 单屏 */
function cycleLayout() {
  const t = tabs.get(activeId);
  if (!t) return;
  const order = ['single', 'split2v', 'split2h', 'grid', 'split12'];
  const next = order[(order.indexOf(t.layout || 'single') + 1) % order.length];
  setLayout(t, next);
  $('#statusBar').textContent = '分屏布局: ' + ({ single: '单屏', split2v: '左右分屏', split2h: '上下分屏', grid: '四宫格', split12: '1+2 布局' })[next];
}
/* Ctrl+Alt+方向键 在窗格间移动焦点(顺序 = 窗格数组顺序) */
function movePaneFocus(delta) {
  const t = tabs.get(activeId);
  if (!t || t.panes.length < 2) return;
  const next = (t.activePane + delta + t.panes.length) % t.panes.length;
  setActivePane(t, t.panes[next]);
}

/* ---------- v5 M2:WebGL 渲染器接入与降级(F-M2-04) ---------- */
function initWebglRenderer(tab, term) {
  try {
    if (!window.WebglAddon || !window.WebglAddon.WebglAddon) {
      console.warn('[EasySSH] addon-webgl 未加载,回退 DOM 渲染器');
      return;
    }
    const webgl = new WebglAddon.WebglAddon();
    webgl.onContextLoss(() => fallbackToDom(tab, term, webgl, 'WebGL 上下文丢失(contextLoss)'));
    term.loadAddon(webgl);
    tab.webgl = webgl;
  } catch (err) {
    console.warn('[EasySSH] WebGL 初始化失败,已回退 DOM 渲染器:', err && err.message || err);
  }
}
function fallbackToDom(tab, term, webgl, reason) {
  try {
    if (tab.webgl === webgl) tab.webgl = null;
    webgl.dispose(); // xterm 在 dispose 时自动恢复默认 DOM 渲染器
    console.warn('[EasySSH] 已回退 DOM 渲染器:', reason);
  } catch (err) { console.warn('[EasySSH] DOM 渲染器回退异常:', err); }
}

/* ---------- v5 M2:断线重连会话恢复(scrollback 文本级恢复) ----------
 * 边界说明:
 * - 恢复内容:断线前 scrollback 的纯文本(translateToString,含换行),以分隔行标注断线时长。
 * - 未恢复:ANSI 颜色/样式、alternate screen(vim/htop 等全屏程序画面)、光标位置、
 *   cwd/env(shell 集成 OSC133,标记 P2 延后,依赖服务端 shell 钩子上报提示符/目录/环境)。
 */
function exportBufferText(term) {
  try {
    const buf = term.buffer.active;
    if (!buf || buf.type !== 'normal') return ''; // alternate screen 无法可靠导出
    const lines = [];
    for (let i = 0; i < buf.length; i++) lines.push(buf.getLine(i).translateToString(true));
    // 去掉末尾全空行,避免恢复后 scrollback 底部大量空白
    while (lines.length && !lines[lines.length - 1]) lines.pop();
    return lines.join('\n');
  } catch { return ''; }
}
function restoreSessionBuffer(pane) {
  const text = pane._restoreBuf || '';
  pane._restoreBuf = '';
  const ms = Date.now() - (pane._discAt || Date.now());
  const sec = Math.round(ms / 1000);
  const dur = sec >= 60 ? Math.floor(sec / 60) + ' 分 ' + (sec % 60) + ' 秒' : sec + ' 秒';
  if (text) {
    pane.term.write('\r\n\x1b[36m── 会话已恢复(断线 ' + dur + ') ──\x1b[0m\r\n' + text + '\r\n');
  } else {
    pane.term.write('\x1b[36m── 会话已恢复(断线 ' + dur + ') ──\x1b[0m\r\n');
  }
}

/* ================= v2.11 终端体验:查找条 / 剪贴板增强 ================= */
function copySelection(term) {
  const sel = term.getSelection();
  if (!sel) return; // 无选中时放行,不影响原按键语义
  try {
    navigator.clipboard.writeText(sel).then(() => { $('#statusBar').textContent = '已复制选中内容'; }, () => {});
  } catch {}
}
function pasteToTerm(term) {
  navigator.clipboard.readText().then((text) => {
    if (text) term.paste(text);
  }).catch(() => {
    $('#statusBar').textContent = '无法读取剪贴板,请改用 Ctrl+Shift+V 粘贴';
  });
}
function openFindBar() {
  const t = tabs.get(activeId);
  if (!t) { $('#statusBar').textContent = '请先连接一个会话再使用查找'; return; }
  $('#findBar').classList.remove('hidden');
  $('#findInput').focus();
  $('#findInput').select();
}
function findInTerm(dir) {
  const t = tabs.get(activeId);
  if (!t) return;
  if (!t.search) { $('#findCount').textContent = '查找插件不可用'; return; }
  const q = $('#findInput').value;
  if (!q) return;
  const opts = {
    // v5(M3):查找高亮跟随品牌 Emerald(xterm API 仅接受具体色值,取自 --color-* token 基准)
    decorations: {
      matchBackground: 'rgba(52, 211, 153, 0.35)',
      matchOverviewRuler: '#34D399',
      activeMatchBackground: 'rgba(251, 191, 36, 0.6)',
      activeMatchColorOverviewRuler: '#FBBF24',
      activeMatchBorder: '#FBBF24',
    },
  };
  try { dir > 0 ? t.search.findNext(q, opts) : t.search.findPrevious(q, opts); } catch {}
}
function closeFindBar() {
  $('#findBar').classList.add('hidden');
  $('#findCount').textContent = '';
  for (const t of tabs.values()) {
    try { if (t.search) t.search.clearDecorations(); } catch {}
  }
  const t = tabs.get(activeId);
  if (t) t.term.focus();
}
$('#findInput').addEventListener('keydown', (e) => {
  if (e.key === 'Enter') findInTerm(e.shiftKey ? -1 : 1); // 回车下一个,Shift+回车上一个
  else if (e.key === 'Escape') closeFindBar();
  e.stopPropagation(); // 查找条按键不透传到终端
});
$('#findNext').addEventListener('click', () => findInTerm(1));
$('#findPrev').addEventListener('click', () => findInTerm(-1));
$('#findClose').addEventListener('click', closeFindBar);
$('#btnFind').addEventListener('click', openFindBar);
// 终端区域全局 Ctrl+F(焦点不在终端时也可打开)
document.addEventListener('keydown', (e) => {
  if ((e.ctrlKey || e.metaKey) && !e.shiftKey && (e.key === 'f' || e.key === 'F') && tabs.has(activeId)) {
    e.preventDefault();
    openFindBar();
  }
});

function activate(id) {
  setActiveId(id);
  for (const [tid, t] of tabs) t._wrap.classList.toggle('active', tid === id);
  $('#connectPanel').style.display = 'none';
  document.querySelectorAll('.tab').forEach((el) => el.classList.toggle('active', el.dataset.id === id));
  const t = tabs.get(id);
  if (t) {
    // 活动窗格换绑 tab.id 后再 fit(布局切换/标签切换后所有窗格尺寸都可能过期)
    setActivePane(t, t.panes[t.activePane]);
  }
  updateDocumentTitle(); // §3.3⑤:窗口标题始终取净化后的活动标签标题(无标签 → 兜底 EasySSH)
}

function closeTab(id) {
  const t0 = tabs.get(id);
  if (t0) { t0.userClosed = true; for (const p of t0.panes) { p.userClosed = true; stopRetryCountdown(p); clearTimeout(p._autoTimer); } } // v4.3.0:标记主动关闭,阻止自动重连
  // v5(M4) 分屏:断开并释放标签下所有窗格的连接
  if (t0) for (const p of t0.panes) { if (p.id) window.easyssh.disconnect(p.id); }
  const t = tabs.get(id);
  if (t) { for (const p of t.panes) { try { p.term.dispose(); } catch {} } t._wrap.remove(); tabs.delete(id); }
  const tabEl = document.querySelector('.tab[data-id="' + id + '"]');
  if (tabEl) tabEl.remove();
  const remaining = [...tabs.keys()];
  if (remaining.length) activate(remaining[remaining.length - 1]);
  else { $('#connectPanel').style.display = 'block'; $('#statusBar').textContent = 'EasySSH ' + ver + ' — 就绪'; }
  updateDocumentTitle(); // §3.3⑤:最后一个标签关闭后回到兜底标题,不残留已关闭会话的远端标题
}

/* ---------- tab bar ---------- */
/* 用户反馈 2026-11-28(浅色主题标签文字过浅):会话自定义标签颜色是内联样式,会压过 CSS 令牌,
 * 且旧会话里存的浅绿色在浅色主题下白底不可读。改为按当前主题做亮度对比度自适应:
 * 浅色主题不足够深→向深绿 #065F46 混合压深;深色主题不足够亮→向亮绿 #A7F3D0 混合提亮 */
function __hexToRgb(hex) {
  const m = /^#?([0-9a-f]{6})$/i.exec(String(hex).trim());
  if (!m) return null;
  const n = parseInt(m[1], 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}
function __relLum(r, g, b) {
  const f = (c) => { c /= 255; return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4); };
  return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
}
function tabLabelColor(raw) {
  const rgb = __hexToRgb(raw);
  if (!rgb) return ''; // 非法值交回 CSS 默认
  const light = (document.documentElement.dataset.theme || 'dark') === 'light';
  const anchor = light ? [6, 95, 46] : [167, 243, 208]; // 深绿 emerald-800 / 亮绿 emerald-200
  const ok = (l) => (light ? l <= 0.32 : l >= 0.42);
  let c = rgb, t = 0;
  while (!ok(__relLum(c[0], c[1], c[2])) && t < 1) {
    t = t >= 0.9 ? 1 : t + 0.1;
    c = rgb.map((v, i) => Math.round(v + (anchor[i] - v) * t));
  }
  return 'rgb(' + c.join(',') + ')';
}
function refreshTabLabelColors() {
  for (const [, tab] of tabs) {
    if (tab.color && tab.tabEl) tab.tabEl.style.color = tabLabelColor(tab.color);
  }
}
window.addEventListener('easyssh-theme-change', refreshTabLabelColors);
/* ---------- §3.3⑤ 标题落地口(唯一) ----------
 * 落地规则:远端 OSC 0/OSC 2 标题先过 sanitizeTitle(去 C0/C1、去换行、去孤立代理项与
 * U+2028/2029、按码点截断 200、trim、空则兜底),再写 DOM;且一律 textContent /
 * setAttribute,不用 innerHTML —— 因此 HTML 片段只会作为纯文本显示,不会被解析。 */
function updateTabTitle(tab) {
  if (!tab) return;
  const safe = sanitizeTitle(tab.remoteTitle || tab.name, 'EasySSH');
  if (tab.tabEl) {
    const label = tab.tabEl.querySelector('.tab-title');
    if (label) label.textContent = safe;
    tab.tabEl.title = safe;
    tab.tabEl.setAttribute('aria-label', '终端标签: ' + safe);
  }
}

/* 窗口标题:与「当前活动标签」同源,只写净化后的文本(Tauri 窗口标题跟随 document.title) */
function updateDocumentTitle() {
  const tab = tabs.get(activeId);
  document.title = sanitizeTitle(tab && (tab.remoteTitle || tab.name), 'EasySSH');
}

/* 远端标题(OSC 0/2)→ 净化 → 标签页 + 窗口标题;镜像窗格与数据源同流,不抢标题 */
function applyRemoteTitle(tab, pane, raw) {
  if (!pane) return;
  const safe = sanitizeTitle(raw, sanitizeTitle(tab && tab.name, 'EasySSH'));
  pane.remoteTitle = safe; // 每个窗格各自记住自己的(已净化)标题
  if (pane.mirror) return;
  // 分屏下只有「活动窗格」的标题能代表当前标签,避免多窗格互相覆盖
  if (!tab || !tab.panes || tab.panes[tab.activePane] !== pane) return;
  tab.remoteTitle = safe;
  updateTabTitle(tab);
  if (tabs.get(activeId) === tab) updateDocumentTitle();
}

function addTabEl(tab) {
  const el = document.createElement('div');
  el.className = 'tab';
  el.dataset.id = tab.id;
  // §3.3⑤:标签文字一律走 textContent(不再拼 innerHTML)——会话名/远端标题都不进 HTML 解析
  const label = document.createElement('span');
  label.className = 'tab-title';
  label.textContent = sanitizeTitle(tab.name, 'EasySSH');
  const close = document.createElement('span');
  close.className = 'x';
  close.title = '关闭标签';
  close.setAttribute('aria-label', '关闭标签');
  close.innerHTML = '<svg class="icon"><use href="#i-x"/></svg>'; // 静态常量,无外部数据
  el.append(label, close);
  el.title = label.textContent;
  el.setAttribute('aria-label', '终端标签: ' + label.textContent);
  // v2.9.0:会话设置了标签颜色则应用到标签页标题;用户反馈修复:按主题对比度校正(浅色压深/深色提亮)
  if (tab.color) el.style.color = tabLabelColor(tab.color);
  el.addEventListener('click', (e) => {
    if (e.target.closest('.x')) closeTab(tab.id); // v5(M3):closest 兼容内嵌 SVG 图标
    else activate(tab.id);
  });
  tab.tabEl = el;
  $('#tabbar').appendChild(el);
}

/* ---------- connect / reconnect ---------- */

/* 统一 SSH 连接入口:主密码解锁校验 → 指纹查库 → 连接 → 首次信任/不匹配处理。
 * 所有连接(表单提交/断线重连)都走这里;30 秒超时围住真正的网络等待,
 * 指纹确认框等待用户操作,不占超时。 */
async function connectSsh(baseOpts) {
  if (masterLocked()) {
    $('#statusBar').textContent = '主密码未解锁,请先在启动模态中输入主密码';
    return { ok: false, info: '主密码未解锁:已保存的会话密码暂时不可用,请先解锁后再连接。' };
  }
  const host = String(baseOpts.host || '');
  const port = Number(baseOpts.port) || 22;
  const connectOnce = async (opts) => {
    const race = Promise.race([
      window.easyssh.connect(opts),
      new Promise((resolve) => setTimeout(() => resolve({ ok: false, info: '连接超时(30秒无响应)' }), 30000)),
    ]);
    try { return await race; } catch (err) { return { ok: false, info: String(err && err.message || err) }; }
  };
  // 1) 查已知主机指纹:有记录 → 作为期望指纹传给主进程严格校验
  let saved = null;
  try { saved = await window.easyssh.knownHostsGet(host, port); } catch {}
  let opts = { ...baseOpts, cols: 80, rows: 24 };
  if (saved) opts.expectedFingerprint = saved;

  // 2) 连接(始终由主进程把实际指纹带回来)
  let res = await connectOnce(opts);

  // 2.5) R-20261120-005 ③ 网关 OTP:后端返回 GATEWAY_OTP_REQUIRED 错误码时,
  //      弹 6 位动态码输入框,用户输入后携带 gateway.otp 自动重试(最多 3 次)。
  for (let otpTries = 0; otpTries < 3; otpTries++) {
    if (res.ok || !/GATEWAY_OTP_REQUIRED/i.test(String(res.info || ''))) break;
    const code = await askGwOtp();
    if (!code) return { ok: false, info: '已取消网关 OTP 验证,连接中止。' };
    opts = { ...opts, gateway: { ...(baseOpts.gateway || {}), otp: code } };
    res = await connectOnce(opts);
  }

  // 3) 指纹不匹配(MITM 场景):必须拒绝;用户可选「更新指纹并连接」或取消
  if (!res.ok && res.mismatch && res.fingerprint) {
    const act = await askHostKey({
      mismatch: true, host, port,
      fp: res.fingerprint, stored: saved || res.stored,
    });
    if (act === 'update') {
      await window.easyssh.knownHostsRecord(host, port, res.fingerprint);
      opts = { ...opts, expectedFingerprint: res.fingerprint };
      res = await connectOnce(opts);
    } else {
      return { ok: false, info: '已取消连接:服务器指纹与已保存指纹不一致,可能存在中间人攻击(MITM)。' };
    }
  }

  // 4) 连接成功且该 host:port 无记录(首次连接):弹确认框,信任则保存,否则立即断开
  if (res.ok && !saved && res.fingerprint) {
    const act = await askHostKey({ mismatch: false, host, port, fp: res.fingerprint });
    if (act !== 'trust') {
      window.easyssh.disconnect(res.id); // 立刻断开该连接
      return { ok: false, info: '未信任该服务器,连接已断开(指纹未保存,下次连接会再次确认)。' };
    }
    try {
      await window.easyssh.knownHostsRecord(host, port, res.fingerprint);
    } catch (e) {
    }
  }
  return res;
}

/* R-20261120-005 ③ 网关 OTP 验证码弹窗(Promise 化):确定返回 6 位码,取消返回 null */
function askGwOtp() {
  return new Promise((resolve) => {
    const m = $('#gwOtpModal');
    const inp = $('#gwOtpInput');
    const fin = (v) => {
      m.classList.add('hidden');
      $('#gwOtpMsg').textContent = '';
      inp.value = '';
      inp.removeEventListener('keydown', onKey, true);
      ok.removeEventListener('click', onOk);
      cancel.removeEventListener('click', onCancel);
      resolve(v);
    };
    const onOk = () => {
      const code = inp.value.trim();
      if (!/^\d{6}$/.test(code)) { $('#gwOtpMsg').textContent = '请输入 6 位数字验证码'; return; }
      fin(code);
    };
    const onCancel = () => fin(null);
    const onKey = (e) => {
      if (e.key === 'Enter') { e.preventDefault(); onOk(); }
      else if (e.key === 'Escape') { e.preventDefault(); fin(null); }
    };
    const ok = $('#gwOtpOk');
    const cancel = $('#gwOtpCancel');
    ok.addEventListener('click', onOk);
    cancel.addEventListener('click', onCancel);
    inp.addEventListener('keydown', onKey, true);
    $('#gwOtpMsg').textContent = '';
    inp.value = '';
    m.classList.remove('hidden');
    setTimeout(() => inp.focus(), 50);
  });
}

/* 指纹确认模态(Promise 化):resolve('trust'|'reject'|'update'|'cancel') */
function askHostKey({ mismatch, host, port, fp, stored }) {
  return new Promise((resolve) => {
    const m = $('#hkModal');
    const fin = (v) => { m.classList.add('hidden'); $('#hkMsg').textContent = ''; resolve(v); };
    if (mismatch) {
      $('#hkTitle').textContent = '⚠ 服务器指纹不匹配!';
      $('#hkText').textContent = '目标: ' + host + ':' + port + '\n'
        + '已保存指纹: ' + (stored || '(未知)') + '\n'
        + '实际指纹:   ' + fp + '\n\n'
        + '两次指纹不一致,可能是服务器重装/更换了密钥,也可能存在中间人攻击(MITM)。连接已被拒绝。';
      $('#hkMsg').textContent = '若你确认服务器确实更换过密钥(如重装系统),可选择「更新指纹并连接」;不确定时请勿继续。';
      $('#hkTips').textContent = '指纹 = 服务器主机密钥的 SHA256 摘要;保存后每次连接自动核对,防劫持。';
      $('#hkTrust').classList.add('hidden');
      $('#hkReject').classList.add('hidden');
      $('#hkUpdate').classList.remove('hidden');
      $('#hkCancel').classList.remove('hidden');
      $('#hkUpdate').onclick = () => fin('update');
      $('#hkCancel').onclick = () => fin('cancel');
    } else {
      $('#hkTitle').textContent = '首次连接 ' + host + ':' + port;
      $('#hkText').textContent = '服务器主机指纹:\n' + fp + '\n\n请核对无误后信任保存;保存后此服务器每次连接都会自动校验该指纹。';
      $('#hkMsg').textContent = '';
      $('#hkTips').textContent = '不信任则立即断开该连接,且不保存指纹。';
      $('#hkTrust').classList.remove('hidden');
      $('#hkReject').classList.remove('hidden');
      $('#hkUpdate').classList.add('hidden');
      $('#hkCancel').classList.add('hidden');
      $('#hkTrust').onclick = () => fin('trust');
      $('#hkReject').onclick = () => fin('reject');
    }
    m.classList.remove('hidden');
  });
}

/* v5(M4) 分屏:连接/重连以「窗格」为单位(每格独立会话) */
async function connectPane(tab, pane, opts) {
  const res = await connectSsh(opts);
  if (!res.ok) {
    const first = String(res.info || '未知错误').split('\n')[0];
    pane.disconnected = true;
    pane.term.write('\r\n\x1b[31m[连接失败: ' + first + ' — 按回车重试]\x1b[0m\r\n');
    $('#connMsg').textContent = res.info || '';
    $('#statusBar').textContent = '连接失败';
    return false;
  }
  pane.id = res.id;
  flushEarlyData(pane, res.id); // v5(beta) 修复:回放窗格注册前到达的横幅/提示符
  pane.opts = opts;
  pane.disconnected = false;
  if (tab.panes[tab.activePane] === pane) syncTabPrimaryId(tab); // 活动窗格才换绑 tab.id
  return true;
}

async function reconnectPane(tab, pane) {
  if (!pane.opts) return;
  clearTimeout(pane._autoTimer); // 手动重连取消挂起的自动重连
  stopRetryCountdown(pane);
  pane.userClosed = false;
  pane._autoRetries = 0;
  pane.term.write('\x1b[33m[正在重连 ' + pane.opts.host + ' ...]\x1b[0m\r\n');
  $('#statusBar').textContent = '重连中 ' + pane.opts.host + ' ...';
  const ok = await connectPane(tab, pane, pane.opts);
  if (ok) {
    restoreSessionBuffer(pane); // v5 M2:重连成功恢复断线前 scrollback(同一窗格,不重建)
    pane.term.write('\x1b[32m[已重新连接]\x1b[0m\r\n');
    $('#statusBar').textContent = '已连接: ' + tab.name;
    if (broadcastOn) updateBroadcastStatus(); // v5.2.0 F-R10-13:手动重连成功自动重新纳入广播,刷新计数
    pane.term.focus();
  } else {
    $('#statusBar').textContent = pane.name + ' 已断开 — 按回车重连';
  }
}

/* ---------- 连接表单提交 ---------- */
/* 认证方式三态（密码 / 私钥 / Agent）：显隐统一由 agent-chip.js 的 applyAuthVisibility 负责。
 * v5.4/§1.2③：选到 Agent 时先过一次风险确认——未确认/用户取消则由 createAuthSwitch
 * 把下拉框值与内部状态一起回滚（下拉框此刻已显示 agent，必须显式写回去）。 */
initAgentChip(); // 注入 Agent 选项 + 填充风险确认文案（幂等）
authSwitch();    // 立即建立切换器单例：把"回滚目标"锁定为初始 password。
                 // （若延后到 change 事件里才首次创建，控件值已是 agent，回滚会错成 agent）
$('#authtype').addEventListener('change', async (e) => {
  const next = e.target.value;
  const r = await authSwitch().request(next);
  if (!r.ok) {
    // 回滚：createAuthSwitch 已把 select.value 写回原值，这里只需提示（onDenied 已写状态栏）
    e.target.value = authSwitch().value;
  }
});
// v5.0.8:重置连接表单为未填写初始态(取消 / 手动新建连接时,清除上一条会话回填的内容)
function resetConnectForm() {
  setPendingSess(null); // 解除会话关联,避免取消后仍按旧条目匹配更新
  const form = $('#connectForm');
  form.host.value = '';
  form.port.value = 22;
  form.username.value = '';
  setAuthMode(AUTH_PASSWORD); // v5.4/§1.2③：走程序化切换（同时复位显隐，且不触发风险确认）
  form.password.value = '';
  form.privateKey.value = '';
  form.passphrase.value = '';
  form.save.checked = true;
  resetGatewayForm(); // R-20261120-005 ③:网关折叠区一并复位为默认
  resetKnockForm(); // R-20261122-001:敲门/前置命令折叠区一并复位为默认
  $('#connMsg').textContent = '';
  // 密钥生成区一并复位(回到未生成状态)
  $('#keyInfo').style.display = 'none';
  $('#keyMsg').textContent = '';
}
$('#btnCancel').addEventListener('click', () => {
  resetConnectForm(); // v5.0.8 修复:选中连接记录后点取消,须回到空白初始新建连接状态
  $('#connectForm').host.focus();
});

// 「＋ 新建连接」:显示新建连接面板(已打开连接时该面板被隐藏,重新点击应恢复显示)
$('#btnNew').addEventListener('click', () => {
  resetConnectForm(); // v5.0.8:手动新建连接一律从空白表单开始
  $('#connectPanel').style.display = 'block';
  const form = $('#connectForm');
  form.host.focus();
});

$('#connectForm').addEventListener('submit', async (e) => {
  e.preventDefault();
  const f = new FormData(e.target);
  const opts = Object.fromEntries(f.entries());
  // v5.4/§1.2③：认证态以切换器（agent-chip.js）为准——它是"确认/回滚"的唯一事实源，
  // 回滚后它会与 select 同步；这里再兜一次，避免表单值与内部状态出现分叉。
  const mode = authSwitch().value === AUTH_AGENT
    ? AUTH_AGENT
    : (authSwitch().value === AUTH_KEY ? AUTH_KEY : AUTH_PASSWORD);
  opts.authtype = mode;
  // R-20261120-005 ③:收集网关折叠区配置(未启用时为 null,不进入 opts)
  const gwCfg = collectGatewayForm();
  if (gwCfg) opts.gateway = gwCfg;
  // R-20261122-001:收集端口敲门/前置命令配置(未启用且无命令时 knock=null,不进入 opts)
  const knockCfg = collectKnockForm();
  if (knockCfg.knock) opts.knock = knockCfg.knock;
  if (knockCfg.preConnectCommand) opts.preConnectCommand = knockCfg.preConnectCommand;
  $('#connMsg').textContent = '';
  // v5.2.0/F-R10-14:PuTTY .ppk 私钥直读导入——提交时 .ppk 路径先转换成 OpenSSH 私钥再连接
  // v5.4/§1.2③：Agent 模式下 privateKey 只作为"降级凭据"，若它仍是 .ppk 也必须先转换，
  // 否则降级时 Rust 读不了 .ppk（load_secret_key 只认 OpenSSH/PEM）。
  if ((mode === AUTH_KEY || mode === AUTH_AGENT) && opts.privateKey && /\.ppk$/i.test(opts.privateKey.trim())) {
    try {
      const conv = await window.easyssh.ppkImport(opts.privateKey.trim());
      opts.privateKey = conv.privPath; // 后续连接/保存会话均使用转换后的 .pem
      $('#connMsg').textContent = '已自动转换 PuTTY .ppk 为 OpenSSH 私钥: ' + conv.privPath;
    } catch (err) {
      $('#connMsg').textContent = '.ppk 转换失败: ' + (err && err.message || err);
      $('#statusBar').textContent = '.ppk 转换失败';
      return; // 中止提交
    }
  }
  const t0 = Date.now();
  const tick = setInterval(() => {
    $('#statusBar').textContent = '连接中 ' + opts.host + ' ... ' + Math.round((Date.now() - t0) / 1000) + ' 秒 (超时上限30秒)';
  }, 500);

  const ekey = (s) => s.host + ':' + (s.port || 22) + ':' + s.username;
  // v2.9.0:从列表点进来的会话优先按原条目匹配(克隆副本与原会话同 host:port:username,需区分)
  const eexisting = (pendingSess && ekey(pendingSess) === ekey(opts)) ? pendingSess : sessions.find((s) => ekey(s) === ekey(opts));
  const sessionForwards = (eexisting && Array.isArray(eexisting.forwards)) ? eexisting.forwards : []; // 随会话自动启动的端口转发
  // v3.0.0:统一走 connectSsh(主密码解锁校验 + 已知主机指纹确认流程,30 秒超时已内置)
  let res;
  try {
    res = await connectSsh({
      host: opts.host,
      port: Number(opts.port) || 22,
      username: opts.username,
      forwards: sessionForwards,
      // 认证凭据：密码 / 私钥 / Agent 三态统一由 agent-chip.js 映射
      // Agent 时 useAgent=true，并保留表单里原有的密钥或口令作为降级凭据
      ...connectAuthFields(mode, opts),
      gateway: gwCfg || undefined, // R-20261120-005 ③:网关配置透传后端(ssh_connect opts.gateway)
      knock: knockCfg.knock || undefined, // R-20261122-001:敲门配置透传后端(ssh_connect 前置门)
      preConnectCommand: knockCfg.preConnectCommand || undefined, // 连接前本地命令钩子
    });
  } catch (err) {
    res = { ok: false, info: String(err && err.message || err) };
  }
  clearInterval(tick);
  if (!res || typeof res.ok === 'undefined') res = { ok: false, info: '未知错误' };

  const name = opts.username + '@' + opts.host;

  if (!res.ok) {
    const first = String(res.info || '').split('\n')[0];
    let hint = '';
    // R-20261122-001:敲门/前置命令失败分类提示(前置命令钩子/配置无效/敲门超时)
    hint = knockFailHint(first);
    if (/authentication methods failed/i.test(first)) {
      if (mode === AUTH_AGENT) {
        // §1.2③：agent 是"增强路径"——失败会由 Rust 侧自动降级，这里给可自助修复的提示原文
        hint = '\n提示:Agent 认证未成功(agent 未启动 / 无可用密钥 / 服务器拒绝该公钥)。' +
          '请确认 Windows 服务已启动:管理员执行 sc config ssh-agent start=auto && sc start ssh-agent,' +
          '再用 ssh-add 载入私钥;也可直接改回「私钥文件」或「密码」认证。';
      } else if (mode === AUTH_KEY) {
        hint = '\n提示:私钥认证被服务器拒绝。请先用「密码」方式连上服务器,重新点一次「安装到当前已连服务器」' +
          '(新版本会自动修正家目录权限与 SELinux 上下文,并回读校验公钥是否写入成功),再改回「私钥文件」登录;' +
          '若安装时提示 PubkeyAuthentication no,需在服务器 /etc/ssh/sshd_config 里开启公钥认证并重启 sshd。';
        // 自动诊断:若这台服务器还有一条在线的密码连接,直接到服务器上查真实原因
        autoDiagnoseKey(opts);
      } else {
        hint = '\n提示:服务器拒绝了用户名/密码。请重新手动输入密码(注意大小写、末尾空格、输入法);' +
          '若勾选了保存会话,之前可能保存了错误密码并被覆盖,连接成功后会自动更新为正确密码。';
      }
    } else if (/timed out|timeout/i.test(first)) {
      hint = '\n提示:网络不通或服务器防火墙拦截,请确认 IP/端口可达。';
    } else if (/ECONNREFUSED/i.test(first)) {
      hint = '\n提示:端口未开放,确认 SSH 服务是否运行、端口是否正确。';
    }
    // 显示完整报错(含 main 追加的「本机已加载私钥」指纹与握手跟踪),不再截断成首行
    $('#connMsg').textContent = '连接失败: ' + first + hint
      + (String(res.info || '').includes('\n') ? '\n' + String(res.info).split('\n').slice(1).join('\n') : '');
    $('#statusBar').textContent = '连接失败: ' + first;
    return;
  }

  // 保存会话:密码连接存密码;密钥连接存私钥路径(私钥文件持久保存在 keys/ 目录,重启后可直接复用)
  if (opts.save) {
    const key = (s) => s.host + ':' + (s.port || 22) + ':' + s.username;
    const nk = key({ host: opts.host, port: opts.port, username: opts.username });
    // v2.9.0:优先定位点进来的那条会话(克隆副本与原会话同 key,避免改错条目)
    let existing = (pendingSess && key(pendingSess) === nk) ? sessions.indexOf(pendingSess) : -1;
    if (existing < 0) existing = sessions.findIndex((s) => key(s) === nk);
    const rec = { host: opts.host, port: opts.port, username: opts.username };
    // v2.9.0:重新保存会话时保留用户已有的显示名称/分组/备注/标签颜色(旧配置没有这些字段也不受影响)
    const prevSess = existing >= 0 ? sessions[existing] : null;
    if (prevSess) for (const f of ['name', 'group', 'note', 'color']) if (typeof prevSess[f] !== 'undefined' && prevSess[f] !== '') rec[f] = prevSess[f];
    // v5.4/§1.2③：认证字段按三态落盘——
    //  Agent ⇒ use_agent:true，password/privateKey/passphrase 置空但保留键（切回原方式时由表单原值重新写回）
    //  密钥  ⇒ use_agent:false + privateKey/passphrase
    //  密码  ⇒ use_agent:false + password
    Object.assign(rec, authRecordFields(mode, opts));
    if (existing >= 0) sessions[existing] = rec; else sessions.push(rec);
    rec.forwards = sessionForwards; // 端口转发配置随会话持久化
    if (gwCfg) rec.gateway = gwCfg; // R-20261120-005 ③:网关配置随会话持久化(token/密码等凭据导出时剔除)
    if (knockCfg.knock) rec.knock = knockCfg.knock; // R-20261122-001:敲门配置随会话持久化(SPA 密钥后端加密落盘)
    if (knockCfg.preConnectCommand) rec.preConnectCommand = knockCfg.preConnectCommand; // 前置命令随会话持久化
    // v5(beta) 修复:保存不再阻塞终端创建——save_config invoke 曾在此永久悬挂,
    // 导致标签/终端不创建、连接显示已断开且终端空白。改为先建终端,保存异步旁路。
    saveSessionsGuard(sessions)
      .then(() => renderSessions())
      .catch(() => { try { renderSessions(); } catch {} });
  }

  // v2.9.0:标签页标题颜色随会话的 color 字段(无则默认皮肤色)
  const tab = { id: res.id, name, color: (eexisting && eexisting.color) || '', opts: {
    host: opts.host, port: Number(opts.port) || 22, username: opts.username,
    authtype: opts.authtype, // 必须随 opts 保存:断线按回车重连时主进程要靠它选认证分支,否则密钥连接会被当成密码重连
    forwards: sessionForwards, // 重连时主进程随 ready 自动重启这些转发
    // v5.4/§1.2③：Agent 会话重连时同样要带 useAgent=true（否则重连会退化成纯密钥/密码）
    ...connectAuthFields(mode, opts),
    knock: knockCfg.knock || undefined, // R-20261122-001:重连时不重复敲门(后端内存标记),配置需随 opts 保存
    preConnectCommand: knockCfg.preConnectCommand || undefined,
  }, disconnected: false };
  try {
    makeTerm(tab);
    addTabEl(tab);
    tabs.set(tab.id, tab);
    // v5 修复:提交路径此前不注册首窗格(pane.id/opts/disconnected 均为默认值)——
    // pane.disconnected 恒 true → activate 即显示「已断开」且回车走重连分支(pane.opts
    // 为 null 直接 return,键盘永久无效);pane.id 为 null → ssh-data 路由 MISS,数据全进缓存。
    const pane0 = tab.panes[0];
    pane0.id = res.id;
    pane0.opts = tab.opts;
    pane0.disconnected = false;
    flushEarlyData(pane0, tab.id); // 回放窗格注册前到达的横幅与提示符
    activate(tab.id);
  } catch (err) {
    $('#connMsg').textContent = '终端初始化失败: ' + (err && err.message || err);
    window.easyssh.disconnect(tab.id);
  }
});

/* 密钥登录失败自动诊断:借同服务器仍在网的密码连接,到服务器上查真实拒绝原因 */
async function autoDiagnoseKey(opts) {
  const key = (t) => t && t.opts && t.opts.host + ':' + t.opts.port + ':' + t.opts.username;
  const target = opts.host + ':' + (Number(opts.port) || 22) + ':' + opts.username;
  let live = null;
  for (const t of tabs.values()) if (!t.disconnected && key(t) === target) live = t;
  if (!live) return;
  try {
    const raw = await window.easyssh.diagnoseKey(live.id, generatedPub || '');
    const sec = (name) => {
      const m = raw.match(new RegExp('@@' + name + '\\n([\\s\\S]*?)(?=@@[A-Z_]+\\n|$)'));
      return m ? m[1].trim() : '';
    };
    const findings = [];
    const who = sec('WHO');
    const user = (who.split('\n')[0] || '').trim();
    const perms = sec('PERMS').split('\n');
    for (const line of perms) {
      const m = line.match(/^([d\-][rwxstST-]{9})\s/);
      if (!m) continue;
      const p = m[1];
      const name = line.split(/\s+/).pop();
      if (p[5] === 'w' || p[8] === 'w') findings.push('✗ ' + name + ' 对组/其他用户可写(' + p + '),sshd StrictModes 会拒绝读取 authorized_keys —— 已在新版「安装公钥」中自动修复,请重新点一次「安装到当前已连服务器」');
      const owner = line.split(/\s+/)[2];
      if (/authorized_keys$/.test(name) && user && owner && owner !== user) findings.push('✗ ' + name + ' 属主是 ' + owner + ',不是登录用户 ' + user + ',sshd 会拒绝;请在服务器执行: chown ' + user + ':' + user + ' ' + name);
    }
    const sel = sec('SELINUX');
    if (/^Enforcing/im.test(sel) && /ssh_home_t/.test(sel) === false && /no-selinux/.test(sel) === false) {
      findings.push('✗ SELinux 处于 Enforcing 且 ~/.ssh 上下文不是 ssh_home_t —— 已在新版「安装公钥」中自动 restorecon,请重新点一次「安装到当前已连服务器」');
    }
    const cfg = sec('SSHD_CONFIG');
    const cfgv = (k) => { const m = cfg.match(new RegExp('^' + k + '\\s+(\\S+)', 'mi')); return m ? m[1] : ''; };
    if (/^no$/i.test(cfgv('pubkeyauthentication'))) findings.push('✗ 服务器 sshd 关闭了公钥认证(PubkeyAuthentication no):请修改 /etc/ssh/sshd_config 为「PubkeyAuthentication yes」并执行 systemctl restart sshd');
    const akf = cfgv('authorizedkeysfile');
    if (akf && !/\.ssh\/authorized_keys/.test(akf)) findings.push('✗ 服务器 sshd 的 AuthorizedKeysFile 是「' + akf + '」(不是默认的 .ssh/authorized_keys),公钥需要写到这里');
    if (/^no$/i.test(cfgv('permitrootlogin'))) findings.push('✗ 服务器 sshd 禁止 root 登录(PermitRootLogin no)');
    const am = cfgv('authenticationmethods');
    if (am && am.split(',').length > 1) findings.push('✗ 服务器要求多步认证 AuthenticationMethods=' + am + ',单一密钥无法直接登录');
    if (/dropbear-present/.test(raw) && !/sshd-binary|pubkeyauthentication/i.test(cfg)) findings.push('ℹ 服务器可能是 dropbear(非 OpenSSH),配置项名称不同,以上 sshd 配置段可能为空');
    if (sec('KEY_PRESENT') === '0') findings.push('✗ 公钥不在服务器 authorized_keys 里 —— 请点「安装到当前已连服务器」重新安装');
    else if (sec('KEY_PRESENT') === '') findings.push('? 无法确认公钥是否已写入服务器 authorized_keys(本机公钥文件读取失败)');
    const fp = sec('AUTHKEYS_FP');
    const logs = sec('SSHD_LOG');
    let diag = '\n---- 自动诊断(来自服务器) ----';
    diag += '\n' + (findings.length ? findings.join('\n') : '未发现明显配置问题;下面是服务器 authorized_keys 指纹与 sshd 日志中的拒绝记录:');
    if (fp && fp !== 'fingerprint-tool-unavailable') diag += '\n[服务器 authorized_keys 指纹]\n' + fp + '\n(与本机公钥比对:指纹不一致说明服务器装的是旧公钥,请重新点「安装到当前已连服务器」)';
    if (logs) diag += '\n[服务器日志(仅拒绝/错误记录)]\n' + (logs.trim() ? logs : '(最近日志中没有密钥拒绝记录——若刚连接失败,请再试一次密钥登录后重新查看)');
    $('#connMsg').textContent += diag;
  } catch { /* 诊断通道不可用时静默,保留基础提示 */ }
}

/* ---------- main -> renderer 数据 ----------
 * v5(M4) 分屏:数据/断线事件按「连接 id → 窗格」路由,不再只看 tab.id */
function findPaneByConnId(id) {
  for (const t of tabs.values()) {
    if (!t.panes) continue;
    const p = t.panes.find((x) => x.id === id);
    if (p) return { tab: t, pane: p };
  }
  return null;
}
function findTabByPane(pane) {
  for (const t of tabs.values()) if (t.panes && t.panes.includes(pane)) return t;
  return null;
}
/* v5(beta) 修复:窗格注册前到达的早期数据(横幅/提示符)缓存,窗格绑 id 后回放 */
const earlyData = new Map();
const earlyClosed = new Set();
function flushEarlyData(pane, id) {
  const arr = earlyData.get(id);
  if (arr) {
    for (const d of arr) pane.term.write(d);
    earlyData.delete(id);
  }
  if (earlyClosed.has(id)) {
    earlyClosed.delete(id);
    pane.disconnected = true;
    pane.term.write('\r\n\x1b[33m[连接已断开 — 按回车重连]\x1b[0m\r\n');
    if (pane.opts && !pane.userClosed) scheduleAutoReconnect(pane);
  }
}
window.easyssh.onData((id, data) => {
  const hit = findPaneByConnId(id);
  if (!hit) {
    const arr = earlyData.get(id) || [];
    arr.push(data);
    earlyData.set(id, arr);
    return;
  }
  hit.pane.term.write(data);
  // v5(beta) 任务四:同一数据流补写到该窗格的所有只读镜像
  if (hit.pane._mirrors) {
    for (const m of hit.pane._mirrors) {
      if (!m.el || !m.el.isConnected) continue;
      try { m.term.write(data); } catch {}
    }
  }
});
window.easyssh.onClosed((id) => {
  const hit = findPaneByConnId(id) || (tabs.has(id) ? { tab: tabs.get(id), pane: tabs.get(id).panes[tabs.get(id).activePane] } : null);
  if (!hit) { earlyClosed.add(id); return; }
  const { tab, pane } = hit;
  if (pane && !pane.disconnected && pane.id === id) {
    pane.disconnected = true;
    // v5 M2:断线瞬间先导出 scrollback 文本,重连成功后写回恢复
    pane._restoreBuf = exportBufferText(pane.term);
    pane._discAt = Date.now();
    stopRetryCountdown(pane);
    clearTimeout(pane._autoTimer);
    // v4.3.0 健壮性:自动重连——2/4/8 秒指数退避,最多 3 次;用户主动关闭不自动重连
    if (pane.opts && !pane.userClosed) {
      pane._autoRetries = 0;
      scheduleAutoReconnect(pane);
      // 若断的是活动窗格,状态栏同步提示;其余窗格不受影响
      if (tab.panes[tab.activePane] === pane) $('#statusBar').textContent = pane.name + ' 已断开 — 自动重连中';
    } else {
      pane.term.write('\r\n\x1b[33m[连接已断开 — 按回车重连]\x1b[0m\r\n');
      if (tab.panes[tab.activePane] === pane) $('#statusBar').textContent = pane.name + ' 已断开 — 按回车重连';
    }
    if (broadcastOn) updateBroadcastStatus(); // v5.2.0 F-R10-13:窗格断开后同步数减少,刷新广播状态栏
  }
});
// v4.3.0 自动重连调度:失败后指数退避继续,3 次失败或用户操作后停止
// v5 M2:断线期间状态栏倒计时「已断开 — 将在 X 秒后第 N 次重试」(指数退避 2/4/8s)
// v5(M4) 分屏:调度对象从 tab 改为 pane(每个窗格独立重连,互不影响)
function stopRetryCountdown(p) {
  clearInterval(p._cdTimer);
  p._cdTimer = null;
}
function startRetryCountdown(p, delayMs, attempt) {
  stopRetryCountdown(p);
  const endAt = Date.now() + delayMs;
  const tick = () => {
    if (p.userClosed || !p.disconnected) { stopRetryCountdown(p); return; }
    const left = Math.max(0, Math.ceil((endAt - Date.now()) / 1000));
    $('#statusBar').textContent = p.name + ' 已断开 — 将在 ' + left + ' 秒后第 ' + attempt + ' 次重试';
  };
  tick();
  p._cdTimer = setInterval(tick, 500);
}
function scheduleAutoReconnect(p) {
  stopRetryCountdown(p);
  if (p.userClosed || p._autoRetries >= 3) {
    if (!p.userClosed) {
      p.term.write('\r\n\x1b[31m[自动重连失败(已尝试 3 次) — 按回车手动重连]\x1b[0m\r\n');
      $('#statusBar').textContent = p.name + ' 已断开 — 按回车手动重连';
    }
    return;
  }
  const delay = 2000 * Math.pow(2, p._autoRetries);
  p._autoRetries++;
  startRetryCountdown(p, delay, p._autoRetries);
  p.term.write('\r\n\x1b[33m[连接已断开 — ' + (delay / 1000) + ' 秒后自动重连(第 ' + p._autoRetries + '/3 次),按回车立即重试]\x1b[0m\r\n');
  p._autoTimer = setTimeout(async () => {
    stopRetryCountdown(p);
    if (p.userClosed || !p.disconnected) return;
    $('#statusBar').textContent = '重连中 ' + p.opts.host + ' ...';
    const t = findTabByPane(p);
    if (!t) return; // 窗格所属标签已关闭,放弃重连
    const ok = await connectPane(t, p, p.opts);
    if (ok) {
      p._autoRetries = 0;
      restoreSessionBuffer(p); // v5 M2:重连成功恢复断线前 scrollback(同一窗格,不重建)
      p.term.write('\x1b[32m[已自动重连]\x1b[0m\r\n');
      $('#statusBar').textContent = '已连接: ' + (t ? t.name : p.name);
      if (broadcastOn) updateBroadcastStatus(); // v5.2.0 F-R10-13:重连成功自动重新纳入广播(下次输入生效),刷新计数
    } else {
      scheduleAutoReconnect(p);
    }
  }, delay);
}

window.addEventListener('resize', () => { const t = tabs.get(activeId); if (t) fitAllPanes(t); });

/* ================= v5.0.x 侧栏折叠开关 ================= */
/* 点击左侧栏边界按钮缩回/展开侧栏;状态持久化,折叠后通知终端重新 fit 占满区域 */
const SIDEBAR_COLLAPSED_KEY = 'easyssh.sidebarCollapsed';
const sidebarToggle = $('#sidebarToggle');
function setSidebarCollapsed(collapsed) {
  document.getElementById('bodyrow').classList.toggle('sidebar-collapsed', collapsed);
  try { localStorage.setItem(SIDEBAR_COLLAPSED_KEY, collapsed ? '1' : '0'); } catch {}
  if (sidebarToggle) sidebarToggle.title = collapsed ? '展开侧边栏' : '收起侧边栏';
  // 等宽度过渡结束后让终端重新 fit;再补一次兜底(过渡被跳过/被主题禁用时)
  setTimeout(() => window.dispatchEvent(new Event('resize')), 220);
  setTimeout(() => window.dispatchEvent(new Event('resize')), 450);
}
if (sidebarToggle) {
  sidebarToggle.addEventListener('click', () => {
    const row = document.getElementById('bodyrow');
    setSidebarCollapsed(!row.classList.contains('sidebar-collapsed'));
  });
  // 恢复上次状态(默认展开)
  let restoreCollapsed = false;
  try { restoreCollapsed = localStorage.getItem(SIDEBAR_COLLAPSED_KEY) === '1'; } catch {}
  if (restoreCollapsed) setSidebarCollapsed(true);
}

/* ================= v5.0.12 工具栏/快捷指令行 折叠开关 ================= */
/* 点击快捷指令行下方的细条:把 #toolbar(功能行)与 #quickbar(快捷指令行)一并向上缩回隐藏,
 * 终端区占满;再点展开。状态持久化,切换后通知终端重新 fit */
const BARS_COLLAPSED_KEY = 'easyssh.barsCollapsed';
const barsToggle = $('#barsToggle');
function setBarsCollapsed(collapsed) {
  document.getElementById('main').classList.toggle('bars-collapsed', collapsed);
  try { localStorage.setItem(BARS_COLLAPSED_KEY, collapsed ? '1' : '0'); } catch {}
  if (barsToggle) barsToggle.title = collapsed ? '展开工具栏/快捷指令行' : '收起工具栏/快捷指令行';
  // 等布局收缩后让终端重新 fit;补一次兜底
  setTimeout(() => window.dispatchEvent(new Event('resize')), 80);
  setTimeout(() => window.dispatchEvent(new Event('resize')), 250);
}
if (barsToggle) {
  barsToggle.addEventListener('click', () => {
    const main = document.getElementById('main');
    setBarsCollapsed(!main.classList.contains('bars-collapsed'));
  });
  // 恢复上次状态(默认展开)
  let restoreBars = false;
  try { restoreBars = localStorage.getItem(BARS_COLLAPSED_KEY) === '1'; } catch {}
  if (restoreBars) setBarsCollapsed(true);
}

/* ================= R-20261230-002 分隔条拖拽(与点击缩展并存) =================
 * 左缘 #sidebarToggle：按住拖动改 #sidebar 宽度(160–600px)，点击仍缩回/展开；
 * quickbar 下 #barsToggle：按住拖动改 #quickbar 高度(上区合计 72px–80% 视口高)，点击仍缩回/展开。
 * 判定：按下起点记录，位移 > DRAG_THRESHOLD_PX(5px) 判拖拽，否则放行原有 click。
 * 拖拽用 setPointerCapture，终端 canvas/webview 不会吞 move；body.layout-dragging 禁用文本选择；
 * 宽高持久化 localStorage(easyssh.sidebarWidth / easyssh.barsH)，启动恢复 + resize 时 clamp。 */
const SIDEBAR_WIDTH_KEY = 'easyssh.sidebarWidth';
const BARS_H_KEY = 'easyssh.barsH';
const sidebar = document.getElementById('sidebar');
const quickbar = document.getElementById('quickbar');

/** 拖拽中禁用文本选择 + 关掉侧栏宽度过渡(实时跟手) */
function setLayoutDragging(on) {
  document.body.classList.toggle('layout-dragging', on);
  document.getElementById('bodyrow').classList.toggle('layout-dragging', on);
  document.getElementById('main').classList.toggle('layout-dragging', on);
}

/** rAF 合并派发 resize，让 xterm fit 跟随布局变化 */
let layoutDragRaf = false;
function notifyLayoutResize() {
  if (layoutDragRaf) return;
  layoutDragRaf = true;
  requestAnimationFrame(() => { layoutDragRaf = false; window.dispatchEvent(new Event('resize')); });
}

/* --- 左侧垂直分隔条：拖动改侧栏宽度 --- */
let sidebarSuppressClick = false; // pointerup 先清 dragState,click 后到:用模块级旗标压住拖后 click
if (sidebarToggle && sidebar) {
  let dragState = null; // { startX }
  sidebarToggle.addEventListener('pointerdown', (e) => {
    if (e.button !== 0) return;
    // 折叠态宽度被 CSS 归零，拖拽无意义——放行 click 展开；窄屏(<600px)侧栏是顶部抽屉，宽度不可拖
    if (document.getElementById('bodyrow').classList.contains('sidebar-collapsed')) return;
    if (window.innerWidth < 600) return;
    try { sidebarToggle.setPointerCapture(e.pointerId); } catch {}
    dragState = { startX: e.clientX };
  });
  sidebarToggle.addEventListener('pointermove', (e) => {
    if (!dragState) return;
    if (!sidebarSuppressClick && isDragGesture(e.clientX - dragState.startX, 0, DRAG_THRESHOLD_PX)) {
      sidebarSuppressClick = true;
      setLayoutDragging(true);
    }
    if (!sidebarSuppressClick) return;
    const w = clampSidebarWidth(e.clientX + 3); // 6px 细条,取中线对齐
    sidebar.style.width = w + 'px';
    sidebar.style.minWidth = w + 'px';
    notifyLayoutResize();
  });
  const finishSidebarDrag = () => {
    if (!dragState) return;
    dragState = null;
    if (!sidebarSuppressClick) return; // 未超阈值:走原有 click 缩展
    setLayoutDragging(false);
    try { localStorage.setItem(SIDEBAR_WIDTH_KEY, String(clampSidebarWidth(parseFloat(sidebar.style.width) || 230))); } catch {}
    notifyLayoutResize();
    // click 事件紧随 pointerup 到达,消费后复位(下一轮 pointerdown 前若未消费也复位)
    setTimeout(() => { sidebarSuppressClick = false; }, 0);
  };
  sidebarToggle.addEventListener('pointerup', finishSidebarDrag);
  sidebarToggle.addEventListener('pointercancel', () => { if (dragState) { dragState = null; sidebarSuppressClick = false; setLayoutDragging(false); } });
  sidebarToggle.addEventListener('click', (e) => {
    if (sidebarSuppressClick) { e.preventDefault(); e.stopPropagation(); sidebarSuppressClick = false; }
  }, true); // capture:拖拽结束的 click 不触发缩展
  // 恢复持久化宽度(clamp 后应用)
  try {
    const saved = parseFloat(localStorage.getItem(SIDEBAR_WIDTH_KEY));
    if (Number.isFinite(saved)) {
      const w = clampSidebarWidth(saved);
      sidebar.style.width = w + 'px';
      sidebar.style.minWidth = w + 'px';
    }
  } catch {}
}

/* --- 上侧横向分隔条：拖动改 quickbar 高度(上区合计钳 72px–80% 视口) --- */
let barsSuppressClick = false;
if (barsToggle && quickbar) {
  let dragState = null; // { startY, startH, toolbarH }
  barsToggle.addEventListener('pointerdown', (e) => {
    if (e.button !== 0) return;
    if (document.getElementById('main').classList.contains('bars-collapsed')) return;
    try { barsToggle.setPointerCapture(e.pointerId); } catch {}
    barsSuppressClick = false;
    dragState = {
      startY: e.clientY,
      startH: quickbar.getBoundingClientRect().height,
      toolbarH: (document.getElementById('toolbar') || {}).offsetHeight || 0,
    };
  });
  barsToggle.addEventListener('pointermove', (e) => {
    if (!dragState) return;
    if (!barsSuppressClick && isDragGesture(0, e.clientY - dragState.startY, DRAG_THRESHOLD_PX)) {
      barsSuppressClick = true;
      setLayoutDragging(true);
    }
    if (!barsSuppressClick) return;
    const qh = clampQuickbarHeight(
      dragState.startH + (e.clientY - dragState.startY),
      dragState.toolbarH,
      window.innerHeight
    );
    quickbar.style.height = qh + 'px';
    notifyLayoutResize();
  });
  const finishBarsDrag = () => {
    if (!dragState) return;
    dragState = null;
    if (!barsSuppressClick) return;
    setLayoutDragging(false);
    try { localStorage.setItem(BARS_H_KEY, String(parseFloat(quickbar.style.height) || 0)); } catch {}
    notifyLayoutResize();
    setTimeout(() => { barsSuppressClick = false; }, 0);
  };
  barsToggle.addEventListener('pointerup', finishBarsDrag);
  barsToggle.addEventListener('pointercancel', () => { if (dragState) { dragState = null; barsSuppressClick = false; setLayoutDragging(false); } });
  barsToggle.addEventListener('click', (e) => {
    if (barsSuppressClick) { e.preventDefault(); e.stopPropagation(); barsSuppressClick = false; }
  }, true);
  // 恢复持久化高度(clamp 后应用;quickbar:empty 时 CSS display:none,不冲突)
  try {
    const saved = parseFloat(localStorage.getItem(BARS_H_KEY));
    if (Number.isFinite(saved) && saved > 0) {
      const toolbarH = (document.getElementById('toolbar') || {}).offsetHeight || 0;
      quickbar.style.height = clampQuickbarHeight(saved, toolbarH, window.innerHeight) + 'px';
    }
  } catch {}
}

/* 窗口 resize 时对已持久化宽高做 clamp(防小屏启动溢出/"拖没了") */
window.addEventListener('resize', () => {
  if (sidebar && !document.getElementById('bodyrow').classList.contains('sidebar-collapsed')) {
    const cur = parseFloat(sidebar.style.width);
    if (Number.isFinite(cur)) {
      const w = clampSidebarWidth(cur);
      if (w !== cur) { sidebar.style.width = w + 'px'; sidebar.style.minWidth = w + 'px'; }
    }
  }
  if (quickbar) {
    const cur = parseFloat(quickbar.style.height);
    if (Number.isFinite(cur) && cur > 0) {
      const toolbarH = (document.getElementById('toolbar') || {}).offsetHeight || 0;
      const qh = clampQuickbarHeight(cur, toolbarH, window.innerHeight);
      if (qh !== cur) quickbar.style.height = qh + 'px';
    }
  }
});

/* ================= v2.3 密钥登录 ================= */
let generatedPub = null;
$('#btnGenKey').addEventListener('click', async () => {
  $('#keyMsg').textContent = '';
  try {
    const k = await window.easyssh.generateKey();
    generatedPub = k.pubLine;
    $('#keyPrivPath').textContent = k.privPath;
    $('#keyPubPath').textContent = k.pubPath;
    $('#keyPubText').value = k.pubLine;
    $('#keyInfo').style.display = 'flex';
    // 自动把私钥路径填入连接表单并切到私钥认证
    $('#authtype').value = 'key';
    $('#authtype').dispatchEvent(new Event('change'));
    $('#connectForm').privateKey.value = k.privPath;
    $('#statusBar').textContent = '密钥已生成: ' + k.privPath;
  } catch (e) {
    $('#keyMsg').textContent = '生成失败: ' + (e.message || e);
  }
});
// v5.2.0/F-R10-14:导入 PuTTY .ppk——选文件→后端转换→私钥路径自动填入连接表单(与 btnGenKey 交互一致)
$('#btnImportPpk').addEventListener('click', async () => {
  $('#keyMsg').textContent = '';
  try {
    const paths = await window.easyssh.pickOpen();
    const path = Array.isArray(paths) ? paths[0] : paths;
    if (!path) return; // 用户取消选择
    const r = await window.easyssh.ppkImport(path);
    $('#authtype').value = 'key';
    $('#authtype').dispatchEvent(new Event('change'));
    $('#connectForm').privateKey.value = r.privPath;
    $('#keyMsg').textContent = '.ppk 导入成功(已转换为 OpenSSH 私钥并填入上方)';
    $('#statusBar').textContent = '.ppk 已导入: ' + r.privPath;
  } catch (e) {
    $('#keyMsg').textContent = '.ppk 导入失败: ' + (e.message || e);
  }
});

$('#btnCopyPub').addEventListener('click', async () => {
  try { await navigator.clipboard.writeText($('#keyPubText').value); $('#keyMsg').textContent = ''; $('#statusBar').textContent = '公钥已复制到剪贴板'; }
  catch { $('#keyPubText').select(); document.execCommand('copy'); $('#statusBar').textContent = '公钥已复制到剪贴板'; }
});
$('#btnInstallKey').addEventListener('click', async () => {
  if (!generatedPub) { $('#keyMsg').textContent = '请先生成密钥对'; return; }
  const t = tabs.get(activeId);
  if (!t || t.disconnected) { $('#keyMsg').textContent = '请先用密码连接一台服务器,再安装公钥'; return; }
  $('#keyMsg').textContent = '';
  try {
    const msg = await window.easyssh.installKey(t.id, generatedPub);
    $('#statusBar').textContent = msg;
    $('#keyMsg').textContent = '';
    alert(msg + '\n现在可以把认证方式切到「私钥文件」登录了(私钥路径已自动生成)。');
  } catch (e) {
    $('#keyMsg').textContent = '安装失败: ' + (e.message || e);
  }
});

/* ================= v5(M4) F-M4-01 分屏交互入口 ================= */
// 工具栏「分屏」下拉菜单
$('#btnSplit').addEventListener('click', (e) => {
  e.stopPropagation();
  const m = $('#splitMenu');
  const r = $('#btnSplit').getBoundingClientRect();
  m.style.left = r.left + 'px';
  m.style.top = (r.bottom + 4) + 'px';
  m.classList.toggle('hidden');
});
document.addEventListener('click', (e) => { if (!e.target.closest('#splitMenu')) $('#splitMenu').classList.add('hidden'); });
/* v5(beta) 任务四:向分屏菜单动态注入「镜像窗格」项(index.html 不在本代理文件归属内) */
(function injectMirrorMenuItem() {
  const m = $('#splitMenu');
  if (!m || m.querySelector('[data-mirror]')) return;
  const item = document.createElement('div');
  item.className = 'ctx-item';
  item.setAttribute('role', 'menuitem');
  item.dataset.mirror = '';
  item.textContent = '镜像窗格(只读副本)';
  m.appendChild(item);
})();
$('#splitMenu').addEventListener('click', (e) => {
  const item = e.target.closest('.ctx-item');
  if (!item) return;
  $('#splitMenu').classList.add('hidden');
  const t = tabs.get(activeId);
  if (!t) { $('#statusBar').textContent = '请先连接一个会话,再使用分屏'; return; }
  if (item.dataset.newpane !== undefined) { addSessionPane(t); return; }
  if (item.dataset.mirror !== undefined) { addMirrorPane(t); return; } // v5(beta) 任务四
  setLayout(t, item.dataset.layout);
});
/* ---------- v5.2.0 F-R10-13 批量命令广播(多会话同步输入) ----------
 * 开启后,任一已连接、非 mirror 窗格的每次按键(含回车执行)都会同步写入
 * 【跨所有标签】的所有其它已连接非 mirror 窗格;断开窗格自动跳过,重连后自动纳入。
 * 开关不持久化:每次启动默认关闭(安全默认)。 */
let broadcastOn = false;

/* 收集当前所有可广播窗格:遍历 tabs Map(含全部标签)的每个 pane,
 * 排除 mirror(只读镜像无独立连接)与 disconnected(断开),且必须有连接 id。 */
function broadcastPanes() {
  const list = [];
  for (const t of tabs.values()) {
    for (const p of (t.panes || [])) {
      if (!p.mirror && !p.disconnected && p.id) list.push(p);
    }
  }
  return list;
}

/* 把源窗格的一次按键广播到其它所有已连接窗格(逐窗格检查连接状态,断开的自动跳过) */
function broadcastKey(srcPane, d) {
  for (const t of tabs.values()) {
    for (const p of (t.panes || [])) {
      if (p !== srcPane && !p.mirror && !p.disconnected && p.id) window.easyssh.write(p.id, d);
    }
  }
}

/* 广播开启期间刷新状态栏计数(窗格数变化/断线/重连时调用)。
 * 动态数字文案与「分屏布局: 」同样保持中文(仅注册前缀键供 i18n 前缀展示,不整段替换)。 */
function updateBroadcastStatus() {
  if (!broadcastOn) return;
  const n = broadcastPanes().length;
  $('#statusBar').textContent = n >= 2
    ? '广播输入: 已同步 ' + n + ' 个会话'
    : '广播输入: 已同步 ' + n + ' 个会话(当前仅 ' + n + ' 个在线会话,广播暂无同步对象)';
}

/* 开启广播确认模态(独立 modal,复用现有 modal 样式;点遮罩/×/取消都视为不开启) */
function confirmBroadcast(n) {
  return new Promise((resolve) => {
    const modal = $('#broadcastModal');
    $('#broadcastMsg').textContent = '当前共有 ' + n + ' 个已连接会话,开启后你的每一次按键都会同步发送到其它 ' + (n - 1) + ' 个会话。';
    modal.classList.remove('hidden');
    const done = (val) => {
      modal.classList.add('hidden');
      $('#broadcastOk').removeEventListener('click', onOk);
      $('#broadcastCancel').removeEventListener('click', onCancel);
      $('#broadcastX').removeEventListener('click', onCancel);
      modal.removeEventListener('click', onOverlay);
      resolve(val);
    };
    const onOk = () => done(true);
    const onCancel = () => done(false);
    const onOverlay = (e) => { if (e.target === modal) done(false); };
    $('#broadcastOk').addEventListener('click', onOk);
    $('#broadcastCancel').addEventListener('click', onCancel);
    $('#broadcastX').addEventListener('click', onCancel);
    modal.addEventListener('click', onOverlay);
  });
}

/* 切换广播开关:开启时 ≥2 会话先弹确认,1 个会话允许开启但状态栏提示无同步对象 */
async function toggleBroadcast() {
  if (broadcastOn) {
    broadcastOn = false;
    document.body.classList.remove('broadcasting');
    const btn = $('#btnBroadcast');
    btn.classList.remove('active');
    btn.setAttribute('aria-pressed', 'false');
    $('#statusBar').textContent = '广播已关闭';
    return;
  }
  const n = broadcastPanes().length;
  if (n >= 2 && !(await confirmBroadcast(n))) return; // 用户取消则不开启
  broadcastOn = true;
  document.body.classList.add('broadcasting');
  const btn = $('#btnBroadcast');
  btn.classList.add('active');
  btn.setAttribute('aria-pressed', 'true');
  $('#statusBar').textContent = n >= 2
    ? '广播输入: 已同步 ' + n + ' 个会话'
    : '广播已开启: 当前仅 ' + n + ' 个在线会话,广播暂无同步对象';
}

$('#btnBroadcast').addEventListener('click', toggleBroadcast);

// 全局快捷键:Ctrl+Shift+D 循环布局;Ctrl+Shift+B 切换广播(v5.2.0 F-R10-13);Ctrl+Alt+方向键 移动窗格焦点
document.addEventListener('keydown', (e) => {
  if ((e.ctrlKey || e.metaKey) && e.shiftKey && !e.altKey) {
    const k = (e.key || '').toLowerCase();
    if (k === 'd') { e.preventDefault(); cycleLayout(); return; }
    if (k === 'b') { e.preventDefault(); toggleBroadcast(); return; } // v5.2.0 F-R10-13
  }
  if ((e.ctrlKey || e.metaKey) && e.altKey) {
    if (e.key === 'ArrowRight' || e.key === 'ArrowDown') { e.preventDefault(); movePaneFocus(1); return; }
    if (e.key === 'ArrowLeft' || e.key === 'ArrowUp') { e.preventDefault(); movePaneFocus(-1); return; }
  }
});

/* v5(M4):分屏 API 导出(命令面板等模块复用;不与 palette.js 形成加载期循环依赖) */
export { setLayout, cycleLayout, addSessionPane };
