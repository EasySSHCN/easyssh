/* ab-admin-events.js — 官网后台「登录防护」标签页数据加载与呈现（20261209c / 20261214a 四站统一）
 * 20261214a 变更：
 *   ① 登录态读取改为 sessionStorage（fb_user/fb_token）优先，window.state 兜底——
 *      修复 EasySSH admin.html 的 state 在 IIFE 闭包内未暴露 window.state 导致恒 401；
 *   ② 接口路径支持 window.ABEV_API_BASE 覆盖（XDownload 站目录为大写 API/）；
 *   ③ 页面缺 .adm-btn 样式时自注入兜底样式（EasySSH/EasyRDP/XDownload 无该类）。
 * 依赖：页面登录后 sessionStorage 有 fb_user/fb_token（各站 admin.html 同构）
 * 数据源：POST api/feedback/ab_events.php
 *   { action:"abevents", user, token }                    → { ok, events:[...] }
 *   { action:"abevents_delete", user, token, indices }    → { ok, removed, total }
 *   { action:"abevents_clear",  user, token }             → { ok, removed, total }
 * 呈现：统计卡（24h 窗口）+ 选择列（表头全选本页/行复选）+ 工具行（删除选中/清空记录）
 *       + 可排序表格（表头点击切换升/降序；行分隔线/列分隔线/行悬停高亮；
 *         双皮肤走 style.css 既有变量，零新增色值）
 *       + 完整分页（首页/上一页/页码窗口/下一页/末页 + 每页条数自定义数字输入框，
 *         默认 20，min 1 / max 100；input 实时生效 + change 归一（非法→20、超上限→100）+ 焦点保持）
 * 选择语义：跨页保留勾选（键=返回数组的原始下标 __i，排序/翻页不影响）；
 *          重新拉取后下标基准变化，强制清空勾选集防误删。
 */
(function () {
  var TYPE_LABELS = {
    login: '登录尝试', 'budget-deny': '超预算封禁', 'risk-deny': '风控拒绝',
    'pow-fail': 'PoW 失败', 'slide-fail': '滑条失败', 'slide-block': '滑条封禁',
    'ticket-reject': '票据无效', 'bad-session': '坏会话', 'rate-limit': '限流'
  };
  var COLS = [
    { key: 'ts', label: '时间' },
    { key: 'type', label: '类型' },
    { key: 'ip', label: 'IP' }
  ];
  var DEFAULT_PAGE_SIZE = 20;
  var MAX_PAGE_SIZE = 100;

  /* 接口路径：XDownload 站为大写 API/，由 admin.html 预置 window.ABEV_API_BASE 覆盖 */
  function apiUrl() {
    try { return window.ABEV_API_BASE || 'api/feedback/ab_events.php'; } catch (e) { return 'api/feedback/ab_events.php'; }
  }

  /* 登录态：sessionStorage 优先（EasySSH），localStorage 次之（XDownload ADMIN-MEM-20.6.317），
     window.state 兜底（Jmail） */
  function authState() {
    var out = { user: '', token: '' };
    var read = function (store) {
      try {
        var s = window[store];
        if (s) {
          if (!out.user) out.user = s.getItem('fb_user') || '';
          if (!out.token) out.token = s.getItem('fb_token') || '';
        }
      } catch (e) {}
    };
    read('sessionStorage'); read('localStorage');
    try {
      var w = window.state || {};
      if (!out.user) out.user = w.user || '';
      if (!out.token) out.token = w.token || '';
    } catch (e) {}
    return out;
  }

  function readPerPref(def) {
    try {
      var n = parseInt(localStorage.getItem('abev_page_size') || '', 10);
      if (isFinite(n) && n >= 1 && n <= MAX_PAGE_SIZE) return n;
    } catch (e) {}
    return def;
  }

  var st = { events: [], page: 1, pageSize: readPerPref(DEFAULT_PAGE_SIZE), sortKey: 'ts', sortDir: 'desc', sel: {} };

  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  }

  function pad2(n) { return String(n).padStart(2, '0'); }

  function fmtTs(ts) {
    var d = new Date(ts || 0);
    return pad2(d.getMonth() + 1) + '-' + pad2(d.getDate()) + ' ' + pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  }

  /* ---------- 纯逻辑（挂 __abevTest 供自动化断言） ---------- */

  function sortEvents(events, key, dir) {
    var k = key || st.sortKey;
    var d = (dir || st.sortDir) === 'asc' ? 1 : -1;
    return (events || []).slice().sort(function (a, b) {
      var va = a ? a[k] : undefined, vb = b ? b[k] : undefined;
      if (k === 'ts') { va = Number(va) || 0; vb = Number(vb) || 0; return (va - vb) * d; }
      va = String(va == null ? '' : va).toLowerCase();
      vb = String(vb == null ? '' : vb).toLowerCase();
      if (va < vb) return -d;
      if (va > vb) return d;
      return 0;
    });
  }

  /* 页码窗口：1 … cur-2..cur+2 … total（省略号只在跨度 ≥2 页时使用） */
  function pageItems(totalPages, cur) {
    if (!(totalPages >= 1)) totalPages = 1;
    if (!(cur >= 1)) cur = 1;
    if (cur > totalPages) cur = totalPages;
    var out = [];
    var winStart = Math.max(1, cur - 2);
    var winEnd = Math.min(totalPages, cur + 2);
    var p;
    if (winStart > 1) {
      out.push(1);
      if (winStart === 3) out.push(2);           /* 只缺 1 页时直接列出，不用省略号 */
      else if (winStart > 3) out.push('…');
    }
    for (p = winStart; p <= winEnd; p++) out.push(p);
    if (winEnd < totalPages) {
      if (winEnd === totalPages - 2) out.push(totalPages - 1); /* 同上：只缺 1 页直接列出 */
      else if (winEnd < totalPages - 2) out.push('…');
      out.push(totalPages);
    }
    return out;
  }

  function normalizePageSize(v) {
    var n = parseInt(v, 10);
    if (isNaN(n) || n < 1) return DEFAULT_PAGE_SIZE;
    if (n > MAX_PAGE_SIZE) return MAX_PAGE_SIZE;
    return n;
  }

  function selCount() { return Object.keys(st.sel).length; }

  /* ---------- 样式（幂等注入；全部引用 style.css 既有变量，双皮肤自动生效） ---------- */

  function ensureStyle() {
    if (document.getElementById('ab-ev-style')) return;
    var s = document.createElement('style');
    s.id = 'ab-ev-style';
    s.textContent =
      /* 20261214a：全站 CSS 变量名不一致，此处统一给兜底色（var 兜底链） */
      '.abev-error{color:var(--danger,var(--red,#ff6b6b));}' +
      '.abev-empty{color:var(--text-secondary,var(--text-dim,#8fa3b8));margin-top:12px;}' +
      '.abev-tools{display:flex;gap:8px;align-items:center;flex-wrap:wrap;margin-top:14px;}' +
      '.abev-msg{color:var(--danger,var(--red,#ff6b6b));font-size:13px;}' +
      '.abev-table-wrap{border:1px solid var(--border,#2a2f3a);border-radius:var(--radius-md,10px);overflow:hidden;margin-top:12px;}' +
      '.abev-table{width:100%;font-size:13px;border-collapse:collapse;}' +
      '.abev-table thead th{text-align:left;padding:9px 12px;background:var(--surface-alt,rgba(148,163,184,.08));color:var(--text-secondary,var(--text-dim,#8fa3b8));' +
      'border-bottom:2px solid var(--border,#2a2f3a);border-right:1px solid var(--border,#2a2f3a);font-weight:600;white-space:nowrap;' +
      'cursor:pointer;user-select:none;}' +
      '.abev-table thead th:last-child{border-right:none;}' +
      '.abev-table thead th:hover{color:var(--primary,var(--accent,#34d399));}' +
      '.abev-table thead th.abev-sorted{color:var(--primary,var(--accent,#34d399));}' +
      '.abev-table thead th .abev-arrow{font-size:10px;margin-left:4px;}' +
      '.abev-table tbody td{padding:8px 12px;border-bottom:1px solid var(--border,#2a2f3a);border-right:1px solid var(--border,#2a2f3a);}' +
      '.abev-table tbody td:last-child{border-right:none;}' +
      '.abev-table tbody tr:last-child td{border-bottom:none;}' +
      '.abev-table tbody tr:hover td{background:var(--surface-alt,rgba(148,163,184,.08));}' +
      '.abev-table .abev-col-sel{text-align:center;width:44px;padding:8px 4px;}' +
      '.abev-table thead th.abev-col-sel{cursor:default;}' +
      '.abev-table thead th.abev-col-sel:hover{color:var(--text-secondary);}' +
      /* 20261209 统一：复选框直接吃全局 #sel-all,.sel-item 规则（accent 红色/15px），删本地 input 规则 */
      /* 20261209 统一：分页容器改挂全局 .fb-pager（卡片外观/间距与四 tab 一致），
         每页条数 span 改挂 .pg-size（输入框 70px 与全站一致），删除本地 .abev-pager/.abev-per 双规则 */
      '.abev-summary{margin-left:8px;}';
    document.head.appendChild(s);
    /* 20261214a：页面无 .adm-btn 体系时（EasySSH/EasyRDP/XDownload）注入兜底按钮样式；
       已有该类体系的页面（Jmail）跳过，避免重复规则改变既有观感 */
    try {
      var hasAdmBtn = false;
      Array.prototype.forEach.call(document.styleSheets, function (sheet) {
        var rules;
        try { rules = sheet.cssRules || sheet.rules; } catch (e) { return; }
        if (!rules) return;
        Array.prototype.forEach.call(rules, function (r) {
          if (r && r.selectorText && r.selectorText.indexOf('adm-btn') >= 0) hasAdmBtn = true;
        });
      });
      if (!hasAdmBtn) {
        var s2 = document.createElement('style');
        s2.id = 'abev-admbtn-style';
        s2.textContent =
          '.adm-btn{display:inline-flex;align-items:center;gap:6px;padding:6px 14px;font-size:13px;cursor:pointer;' +
          'border:1px solid var(--border,#2a2f3a);border-radius:var(--radius-md,10px);background:transparent;color:var(--text,#e6e9f0);}' +
          '.adm-btn.danger{border-color:var(--danger,var(--red,#ff6b6b));color:var(--danger,var(--red,#ff6b6b));}' +
          '.adm-btn:hover:not(:disabled){filter:brightness(1.15);}' +
          '.adm-btn:disabled{opacity:.4;cursor:not-allowed;}';
        document.head.appendChild(s2);
      }
    } catch (e) {}
  }

  /* ---------- 渲染 ---------- */

  function render(box) {
    ensureStyle();
    /* 附原始下标（排序/分页只重排视图，勾选键始终指向本次返回数组的原始下标） */
    var ev = st.events.map(function (e, i) { if (e && typeof e === 'object') e.__i = i; return e; });
    ev = sortEvents(ev);
    var total = ev.length;
    var totalPages = Math.max(1, Math.ceil(total / st.pageSize));
    if (st.page > totalPages) st.page = totalPages;
    if (st.page < 1) st.page = 1;
    var start = (st.page - 1) * st.pageSize;
    var rows = ev.slice(start, start + st.pageSize);
    var pageIdx = rows.map(function (e) { return e && e.__i; });

    var html = '';

    /* 统计卡（24h 窗口，与分页无关） */
    var dayStart = Date.now() - 86400000;
    var day = st.events.filter(function (e) { return (Number(e && e.ts) || 0) >= dayStart; });
    var logins = day.filter(function (e) { return e.type === 'login'; }).length;
    var byIp = {};
    day.forEach(function (e) { if (e.type !== 'login' && e.ip) byIp[e.ip] = (byIp[e.ip] || 0) + 1; });
    html += '<div class="stats-cards">' +
      '<div class="stat-card"><div class="num">' + logins + '</div><div class="label">24h 登录尝试</div></div>' +
      '<div class="stat-card"><div class="num">' + (day.length - logins) + '</div><div class="label">24h 异常事件</div></div>' +
      '<div class="stat-card"><div class="num">' + Object.keys(byIp).length + '</div><div class="label">涉及 IP</div></div>' +
      '</div>';

    /* 工具行（统计卡与表格之间）：删除选中 / 清空记录 + 操作反馈（20261209 统一 adm-btn 体系） */
    var n = selCount();
    html += '<div class="abev-tools">' +
      '<button type="button" class="adm-btn danger" id="abev-del"' + (n ? '' : ' disabled') + '>删除选中（' + n + '）</button>' +
      '<button type="button" class="adm-btn danger" id="abev-clear"' + (total ? '' : ' disabled') + '>清空记录</button>' +
      '<span id="abev-msg" class="abev-msg"></span>' +
      '</div>';

    if (!total) {
      html += '<div class="abev-empty">暂无记录</div>';
      box.innerHTML = html;
      return;
    }

    /* 表格（选择列 + 列分隔 + 行分隔 + 悬停高亮 + 表头点击排序） */
    html += '<div class="abev-table-wrap"><table class="abev-table"><thead><tr>';
    html += '<th class="abev-col-sel"><input type="checkbox" id="abev-selall" class="sel-item" aria-label="全选本页" /></th>';
    COLS.forEach(function (c) {
      var sorted = st.sortKey === c.key;
      html += '<th data-abev-sort="' + c.key + '"' +
        (sorted ? ' class="abev-sorted" aria-sort="' + (st.sortDir === 'asc' ? 'ascending' : 'descending') + '"' : '') +
        '>' + esc(c.label) +
        (sorted ? '<span class="abev-arrow">' + (st.sortDir === 'asc' ? '▲' : '▼') + '</span>' : '') +
        '</th>';
    });
    html += '</tr></thead><tbody>';
    rows.forEach(function (e) {
      var checked = (e && e.__i != null && st.sel[e.__i]) ? ' checked' : '';
      html += '<tr><td class="abev-col-sel"><input type="checkbox" class="abev-sel sel-item" data-idx="' + (e ? e.__i : '') + '"' + checked + ' /></td>' +
        '<td>' + esc(fmtTs(e && e.ts)) + '</td>' +
        '<td>' + esc(TYPE_LABELS[e && e.type] || (e && e.type) || '') + '</td>' +
        '<td>' + esc(e && e.ip) + '</td></tr>';
    });
    html += '</tbody></table></div>';

    /* 完整分页（首页/上一页/页码窗口/下一页/末页 + 每页条数输入框 + 摘要同行）
       20261209 统一：容器挂全局 .fb-pager、每页条数挂 .pg-size（20261209 统一收敛说明见样式段） */
    html += '<div class="fb-pager">';
    html += '<button type="button" class="pg-btn" data-abev-page="1"' + (st.page <= 1 ? ' disabled' : '') + '>首页</button>';
    html += '<button type="button" class="pg-btn" data-abev-page="' + (st.page - 1) + '"' + (st.page <= 1 ? ' disabled' : '') + '>上一页</button>';
    pageItems(totalPages, st.page).forEach(function (it) {
      if (it === '…') { html += '<span class="pg-gap">…</span>'; return; }
      html += '<button type="button" class="pg-btn' + (it === st.page ? ' on' : '') + '" data-abev-page="' + it + '">' + it + '</button>';
    });
    html += '<button type="button" class="pg-btn" data-abev-page="' + (st.page + 1) + '"' + (st.page >= totalPages ? ' disabled' : '') + '>下一页</button>';
    html += '<button type="button" class="pg-btn" data-abev-page="' + totalPages + '"' + (st.page >= totalPages ? ' disabled' : '') + '>末页</button>';
    html += '<span class="pg-size">每页 <input type="number" id="abev-per" min="1" max="' + MAX_PAGE_SIZE + '" step="1" value="' + st.pageSize + '" /> 条</span>';
    html += '<span class="abev-summary">第 ' + (start + 1) + '–' + (start + rows.length) + ' 条 · 共 ' + total + ' 条</span>';
    html += '</div>';

    box.innerHTML = html;

    /* ---- 事件绑定 ---- */
    Array.prototype.forEach.call(box.querySelectorAll('th[data-abev-sort]'), function (th) {
      th.addEventListener('click', function () {
        var k = this.getAttribute('data-abev-sort');
        if (st.sortKey === k) st.sortDir = (st.sortDir === 'asc' ? 'desc' : 'asc');
        else { st.sortKey = k; st.sortDir = 'desc'; }
        render(box);
      });
    });
    Array.prototype.forEach.call(box.querySelectorAll('.pg-btn[data-abev-page]'), function (b) {
      b.addEventListener('click', function () {
        var p = parseInt(this.getAttribute('data-abev-page'), 10);
        if (!isNaN(p) && p >= 1) { st.page = p; render(box); }
      });
    });

    /* 选择列：全选本页 + 行勾选（跨页保留） */
    var selall = document.getElementById('abev-selall');
    if (selall) {
      updateSelUI(box);
      selall.addEventListener('change', function () {
        var on = this.checked;
        pageIdx.forEach(function (i) { if (i != null) { if (on) st.sel[i] = true; else delete st.sel[i]; } });
        Array.prototype.forEach.call(box.querySelectorAll('.abev-sel'), function (c) {
          c.checked = on && st.sel[c.getAttribute('data-idx')];
        });
        updateSelUI(box);
      });
    }
    Array.prototype.forEach.call(box.querySelectorAll('.abev-sel'), function (c) {
      c.addEventListener('change', function () {
        var i = parseInt(this.getAttribute('data-idx'), 10);
        if (isNaN(i)) return;
        if (this.checked) st.sel[i] = true; else delete st.sel[i];
        updateSelUI(box);
      });
    });

    /* 删除选中 / 清空记录 */
    var msg = function (t) { var m = document.getElementById('abev-msg'); if (m) m.textContent = t || ''; };
    var delBtn = document.getElementById('abev-del');
    var clrBtn = document.getElementById('abev-clear');
    function manage(url, body, busyText, confirmText) {
      if (!window.confirm(confirmText)) return;
      msg('');
      delBtn.disabled = true; clrBtn.disabled = true;
      var oldDel = delBtn.textContent;
      delBtn.textContent = busyText;
      var s = authState();
      body.user = s.user || ''; body.token = s.token || '';
      fetch(apiUrl(), {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', 'X-Requested-With': 'fetch' },
        body: JSON.stringify(body)
      })
        .then(function (r) { return r.json(); })
        .then(function (j) {
          if (!j || !j.ok) {
            delBtn.textContent = oldDel;
            delBtn.disabled = !selCount(); clrBtn.disabled = false;
            msg((j && j.message) || '操作失败');
            return;
          }
          st.sel = {};            /* 下标基准已变，强制清空勾选集防误删 */
          window.loadAbevents();  /* 重新拉取渲染 */
        })
        .catch(function () {
          delBtn.textContent = oldDel;
          delBtn.disabled = !selCount(); clrBtn.disabled = false;
          msg('网络失败，请重试');
        });
    }
    if (delBtn) {
      delBtn.addEventListener('click', function () {
        var n2 = selCount();
        if (!n2) return;
        manage('delete', { action: 'abevents_delete', indices: Object.keys(st.sel).map(Number) },
          '删除中…', '确认删除选中的 ' + n2 + ' 条事件记录？该操作不可恢复。');
      });
    }
    if (clrBtn) {
      clrBtn.addEventListener('click', function () {
        if (clrBtn.disabled) return;
        manage('clear', { action: 'abevents_clear' },
          '清空中…', '确认清空全部 ' + total + ' 条事件记录？该操作不可恢复。');
      });
    }

    /* 每页条数输入框 */
    var per = document.getElementById('abev-per');
    if (per) {
      var rerenderFocus = function () {
        render(box);
        var el = document.getElementById('abev-per');      /* 重建后恢复焦点与光标到末尾 */
        if (el) { try { el.focus(); var L = String(el.value).length; el.setSelectionRange(L, L); } catch (e) {} }
      };
      per.addEventListener('input', function () {
        var v = parseInt(this.value, 10);
        if (isNaN(v) || v < 1 || v > MAX_PAGE_SIZE) return; /* 中间态不生效（焦点天然保持） */
        if (v === st.pageSize) return;
        st.pageSize = v; st.page = 1;
        try { localStorage.setItem('abev_page_size', String(v)); } catch (e) {}
        rerenderFocus();
      });
      per.addEventListener('change', function () {
        var v = normalizePageSize(this.value);
        if (v !== st.pageSize) { st.pageSize = v; st.page = 1; }
        try { localStorage.setItem('abev_page_size', String(st.pageSize)); } catch (e) {}
        rerenderFocus();
      });
    }
  }

  /* 全选框三态 + 删除按钮计数（当前页视角） */
  function updateSelUI(box) {
    var selall = document.getElementById('abev-selall');
    var delBtn = document.getElementById('abev-del');
    var n = selCount();
    if (delBtn) {
      delBtn.textContent = '删除选中（' + n + '）';
      delBtn.disabled = !n;
    }
    if (!selall) return;
    var pageBoxes = box.querySelectorAll('.abev-sel');
    var checkedInPage = 0;
    Array.prototype.forEach.call(pageBoxes, function (c) { if (c.checked) checkedInPage++; });
    selall.checked = pageBoxes.length > 0 && checkedInPage === pageBoxes.length;
    try { selall.indeterminate = checkedInPage > 0 && checkedInPage < pageBoxes.length; } catch (e) {}
  }

  /* ---------- 对外入口 ---------- */

  window.loadAbevents = function () {
    var box = document.getElementById('tab-abevents');
    if (!box) return;
    var s = authState(); /* 20261214a：sessionStorage 优先，window.state 兜底 */
    fetch(apiUrl(), {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Requested-With': 'fetch' },
      body: JSON.stringify({ action: 'abevents', user: s.user || '', token: s.token || '' })
    })
      .then(function (r) { return r.json(); })
      .then(function (j) {
        if (!j || !j.ok) {
          box.innerHTML = '<div class="abev-error">' + esc((j && j.message) || '加载失败') + '</div>';
          return;
        }
        st.events = j.events || [];
        st.page = 1;
        st.sel = {};            /* 下标基准已变，强制清空勾选集防误删 */
        render(box);
      })
      .catch(function () {
        var b = document.getElementById('tab-abevents');
        if (b) b.innerHTML = '<div class="abev-error">拉取失败</div>';
      });
  };

  /* 自动化断言钩子（纯逻辑，无副作用） */
  window.__abevTest = { sortEvents: sortEvents, pageItems: pageItems, normalizePageSize: normalizePageSize };
})();
