// v4.3.0:从 index.html 内联脚本抽出(配合 CSP script-src 'self')
// v4:自绘窗口控制（无原生标题栏）
// v5.2.10-android 适配:移动端(Android)无窗口最小化/最大化/关闭概念——隐藏标题栏右侧三按钮,桌面逻辑不动
window.addEventListener('DOMContentLoaded', function () {
  if (/Android/i.test(navigator.userAgent)) {
    var wc = document.getElementById('winControls');
    if (wc) wc.style.display = 'none';
    return;
  }
  try {
    var cur = window.__TAURI__.window.getCurrentWindow();
    var on = function (id, fn) { var el = document.getElementById(id); if (el) el.addEventListener('click', fn); };
    on('winMin', function () { cur.minimize(); });
    on('winMax', function () { cur.toggleMaximize(); });
    on('winClose', function () { cur.close(); });
  } catch (e) { console.error('win controls', e); }
});
