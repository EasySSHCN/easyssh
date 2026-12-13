/* ============================================================
 * mobile-viewport.js — W-A1 移动端键盘高度修正（Android WebView）
 *
 * 软键盘弹出时 visualViewport 高度收缩，将终端区 maxHeight 修正到
 * 可视高度内，防止键盘遮挡输入行/命令行；旋转（orientationchange）
 * 后同样重算。桌面无键盘弹出、visualViewport 不收缩，逻辑零影响。
 *
 * 由 index.html 以普通 <script> 引入（先于 js/main.js，自足无依赖）。
 * ============================================================ */
(function () {
  'use strict';
  var vv = window.visualViewport;
  if (!vv) return; // 旧 WebView 无 visualViewport：跳过，退回默认布局行为
  var area = null;
  function apply() {
    if (!area) area = document.getElementById('terminalArea');
    if (!area) return;
    // 键盘可见判定：可视高度比窗口高度缩了 120px 以上
    var kb = vv.height < window.innerHeight - 120;
    area.style.maxHeight = kb ? Math.round(vv.height) + 'px' : '';
  }
  vv.addEventListener('resize', apply);
  vv.addEventListener('scroll', apply);
  window.addEventListener('orientationchange', function () { setTimeout(apply, 250); });
  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', apply);
  } else {
    apply();
  }
})();
