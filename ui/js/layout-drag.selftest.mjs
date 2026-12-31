/* ============================================================
 * layout-drag.selftest.mjs — R-20261230-002 分隔条拖拽 纯函数自测
 *
 * 运行：node ui/js/layout-drag.selftest.mjs
 * 期望：SELFTEST=PASS n=<断言条数>   且 exit=0
 *
 * 说明：layout-drag.js 只做「数值 → 数值」的纯计算（拖拽阈值判定 / clamp
 * 边界），不碰 DOM；浏览器侧由 ui/js/terminal.js 引入，Node 侧直接 import。
 * ============================================================ */
import {
  DRAG_THRESHOLD_PX,
  SIDEBAR_W_MIN,
  SIDEBAR_W_MAX,
  BARS_TOTAL_MIN,
  BARS_TOTAL_MAX_RATIO,
  QUICKBAR_H_MIN,
  clamp,
  isDragGesture,
  clampSidebarWidth,
  clampQuickbarHeight,
} from './layout-drag.js';

let n = 0;
const fails = [];

function eq(name, actual, expected) {
  n += 1;
  if (actual !== expected) fails.push(`${name}: 期望 ${JSON.stringify(expected)} 实得 ${JSON.stringify(actual)}`);
}
function ok(name, cond, detail) {
  n += 1;
  if (!cond) fails.push(`${name}: ${detail || '断言为假'}`);
}

/* ---------- 1) 拖拽阈值判定 ---------- */
eq('threshold 常量=5', DRAG_THRESHOLD_PX, 5);
ok('位移 5px 不判拖拽(边界内)', !isDragGesture(5, 0));
ok('位移 -5px 不判拖拽', !isDragGesture(0, -5));
ok('位移 6px 判拖拽(x 轴)', isDragGesture(6, 0));
ok('位移 6px 判拖拽(y 轴)', isDragGesture(0, 6));
ok('y 轴 1px + x 轴 6px 判拖拽', isDragGesture(6, 1));
ok('对角 3,4px 合计 5 不判拖拽', !isDragGesture(3, 4));
ok('位移 100px 判拖拽', isDragGesture(100, 100));
ok('自定义阈值生效', !isDragGesture(10, 0, 10) && isDragGesture(11, 0, 10));

/* ---------- 2) clamp ---------- */
eq('clamp 正常区间', clamp(50, 10, 100), 50);
eq('clamp 下溢', clamp(5, 10, 100), 10);
eq('clamp 上溢', clamp(200, 10, 100), 100);
eq('clamp 边界值', clamp(10, 10, 100), 10);
eq('clamp NaN 回退 min', clamp(NaN, 10, 100), 10);
eq('clamp Infinity 回退 max', clamp(Infinity, 10, 100), 100);

/* ---------- 3) 侧栏宽度 clamp 160–600 ---------- */
eq('SIDEBAR_W_MIN=160', SIDEBAR_W_MIN, 160);
eq('SIDEBAR_W_MAX=600', SIDEBAR_W_MAX, 600);
eq('侧栏 230 默认保持', clampSidebarWidth(230), 230);
eq('侧栏 100 → 160', clampSidebarWidth(100), 160);
eq('侧栏 0 → 160(防拖没了)', clampSidebarWidth(0), 160);
eq('侧栏 800 → 600', clampSidebarWidth(800), 600);
eq('侧栏 NaN → 160', clampSidebarWidth(NaN), 160);

/* ---------- 4) quickbar 高度 clamp(上区合计 72px–80% 视口) ---------- */
eq('BARS_TOTAL_MIN=72', BARS_TOTAL_MIN, 72);
eq('BARS_TOTAL_MAX_RATIO=0.8', BARS_TOTAL_MAX_RATIO, 0.8);
eq('QUICKBAR_H_MIN=32', QUICKBAR_H_MIN, 32);
// toolbar 高 36，拖到 quickbar 100 → 合计 136 在区间内，原样返回
eq('quickbar 100 保持', clampQuickbarHeight(100, 36, 800), 100);
// 上区合计不足 72 → quickbar 至少 72-36=36
eq('上区过矮 → 36', clampQuickbarHeight(4, 36, 800), 36);
// 无 toolbar(tb=0)时上区合计下限 72 → quickbar=72
eq('quickbar 下限(无 toolbar)=72', clampQuickbarHeight(1, 0, 800), 72);
// 80% 视口：800*0.8=640 上限 → quickbar ≤ 640-36=604
eq('上区超高 → 604', clampQuickbarHeight(900, 36, 800), 604);
eq('quickbar NaN → 下限 32', clampQuickbarHeight(NaN, 36, 800), 36);
eq('viewportH 非有限 → 只有下限生效', clampQuickbarHeight(5000, 36, NaN), 5000);

/* ---------- 5) 持久化回读往返语义(存的是 clamp 后的值,读回应恒等) ---------- */
for (const w of [160, 230, 400, 600]) {
  eq(`宽度往返 ${w}`, clampSidebarWidth(clampSidebarWidth(w)), clampSidebarWidth(w));
}
const tb = 36, vh = 800;
const q = clampQuickbarHeight(200, tb, vh);
eq('高度往返恒等', clampQuickbarHeight(q, tb, vh), q);

if (fails.length) {
  console.error(`SELFTEST=FAIL n=${n}`);
  for (const f of fails) console.error('  - ' + f);
  process.exit(1);
}
console.log(`SELFTEST=PASS n=${n}`);
