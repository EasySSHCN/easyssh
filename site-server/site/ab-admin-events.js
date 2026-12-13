/* ab-admin-events.js — 官网后台「登录防护」标签页数据加载（20261209a）
 * 依赖：页面登录后有全局 state.user / state.token（各站 admin.html 同构）
 * 数据源：POST api/feedback/ab_events.php { action:"abevents", user, token }
 */
(function () {
  window.loadAbevents = function () {
    var st = window.state || {};
    fetch('api/feedback/ab_events.php', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', 'X-Requested-With': 'fetch' },
      body: JSON.stringify({ action: 'abevents', user: st.user || '', token: st.token || '' })
    })
      .then(function (r) { return r.json(); })
      .then(function (j) {
        var box = document.getElementById('tab-abevents');
        if (!box) return;
        if (!j || !j.ok) { box.innerHTML = '<div style="color:var(--red)">' + ((j && j.message) || '加载失败') + '</div>'; return; }
        var ev = j.events || [];
        var day = ev.filter(function (e) { return (e.ts || 0) >= Date.now() - 86400000; });
        var logins = day.filter(function (e) { return e.type === 'login'; }).length;
        var byIp = {};
        day.forEach(function (e) { if (e.type !== 'login') byIp[e.ip] = (byIp[e.ip] || 0) + 1; });
        var L = {
          login: '登录尝试', 'budget-deny': '超预算封禁', 'risk-deny': '风险拒绝',
          'pow-fail': 'PoW 失败', 'slide-fail': '滑条失败', 'slide-block': '滑条封禁',
          'ticket-reject': '票据无效', 'bad-session': '坏会话', 'rate-limit': '限速'
        };
        var html = '<div class="stats-cards">' +
          '<div class="stat-card"><div class="num">' + logins + '</div><div class="label">24h 登录尝试</div></div>' +
          '<div class="stat-card"><div class="num">' + (day.length - logins) + '</div><div class="label">24h 异常事件</div></div>' +
          '<div class="stat-card"><div class="num">' + Object.keys(byIp).length + '</div><div class="label">涉及 IP</div></div>' +
          '</div>';
        if (!ev.length) {
          html += '<div style="color:var(--text-dim)">暂无记录</div>';
        } else {
          html += '<table style="width:100%;font-size:13px;border-collapse:collapse"><thead><tr>' +
            '<th style="text-align:left;padding:4px 8px;border-bottom:1px solid var(--border)">时间</th>' +
            '<th style="text-align:left;padding:4px 8px;border-bottom:1px solid var(--border)">类型</th>' +
            '<th style="text-align:left;padding:4px 8px;border-bottom:1px solid var(--border)">IP</th></tr></thead><tbody>';
          ev.slice(-60).reverse().forEach(function (e) {
            var d = new Date(e.ts || 0);
            var p = function (n) { return String(n).padStart(2, '0'); };
            html += '<tr><td style="padding:4px 8px">' + p(d.getMonth() + 1) + '-' + p(d.getDate()) + ' ' + p(d.getHours()) + ':' + p(d.getMinutes()) + '</td>' +
              '<td style="padding:4px 8px">' + (L[e.type] || e.type) + '</td>' +
              '<td style="padding:4px 8px">' + (e.ip || '') + '</td></tr>';
          });
          html += '</tbody></table>';
        }
        box.innerHTML = html;
      })
      .catch(function () {
        var b = document.getElementById('tab-abevents');
        if (b) b.innerHTML = '<div style="color:var(--red)">拉取失败</div>';
      });
  };
})();
