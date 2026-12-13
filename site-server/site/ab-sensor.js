/* ab-sensor.js — L1 无感行为传感器（20261207a）
 * 职责：被动采集人类操作特征（指针轨迹/按键间隔/点击/滚动/可见性），
 *       不采集按键内容、不做任何判定——判定全在服务端。
 * CSP：script-src 'self' 兼容，无内联。隐私：只存时间戳与坐标量化值。
 */
'use strict';
window.ABSensor = (function () {
  let p = [], k = [], c = [], s = [];      // 指针/按键/点击/滚动
  let t0 = 0, vis = 0, blur = 0, started = false;
  const MAX = 3000;
  let lastPX = 0, lastPY = 0, lastPT = 0;

  function now() { return Math.round(performance.now()); }

  function onPointerMove(e) {
    const t = now(), x = Math.round(e.clientX), y = Math.round(e.clientY);
    if (t - lastPT < 25 && Math.abs(x - lastPX) + Math.abs(y - lastPY) < 5) return; // 采样限流
    if (p.length >= MAX) return;
    p.push(t, x, y);
    lastPT = t; lastPX = x; lastPY = y;
  }
  function onPointerDown(e) {
    if (c.length < MAX) c.push(now(), Math.round(e.clientX), Math.round(e.clientY));
  }
  function onKeyDown() { if (k.length < MAX) k.push(now()); }     // 只记时刻，不记键值
  function onWheel() { if (s.length < MAX) s.push(now(), Math.round(window.scrollY)); }
  function onVis() { vis++; }
  function onBlur() { blur++; }

  function start() {
    if (started) return; started = true;
    t0 = now();
    document.addEventListener('pointermove', onPointerMove, { passive: true });
    document.addEventListener('pointerdown', onPointerDown, { passive: true });
    document.addEventListener('keydown', onKeyDown, { passive: true });
    document.addEventListener('wheel', onWheel, { passive: true });
    document.addEventListener('visibilitychange', onVis);
    window.addEventListener('blur', onBlur);
  }
  function reset() {           // 重试前清空，t0 不变（页面停留时长是有效信号）
    p = []; k = []; c = []; s = []; vis = 0; blur = 0;
    lastPT = 0; lastPX = 0; lastPY = 0;
  }
  function collect() {
    let res = -1;
    try { res = (performance.getEntriesByType('resource') || []).length; } catch (e) {}
    return {
      t0: t0, now: now(), vis: vis, blur: blur,
      p: p, k: k, c: c, s: s,
      res: res,                                   // 静态资源加载计数（服务端交叉校验）
      ua: navigator.userAgent, lang: navigator.language || '',
      tz: (Intl.DateTimeFormat().resolvedOptions().timeZone) || '',
      w: screen.width, h: screen.height, dpr: window.devicePixelRatio || 1
    };
  }
  return { start: start, reset: reset, collect: collect };
})();
ABSensor.start();
