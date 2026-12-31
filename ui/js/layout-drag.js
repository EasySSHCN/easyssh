/* ============================================================
 * layout-drag.js — 左侧栏宽度 / 上区高度 可拖拽分隔条 纯函数（R-20261230-002）
 *
 * 背景：#sidebarToggle（左缘垂直细条）与 #barsToggle（quickbar 下横向细条）
 * 原本只有「点击缩回/展开」。本模块补充「按住拖动」改变 #sidebar 宽度与
 * #toolbar+#quickbar 区域高度，并把纯逻辑（阈值判定 / clamp 边界）抽出，
 * 供 Node 自测（layout-drag.selftest.mjs）直接 import，不碰 DOM。
 *
 * DOM 接线在 ui/js/terminal.js「v5.0.x 侧栏折叠开关」段之后：
 *   - mousedown 起点记录，位移 > DRAG_THRESHOLD_PX 判拖拽，否则维持 click 缩展；
 *   - 拖拽用 setPointerCapture，终端 canvas/webview 不会吞 pointermove；
 *   - 拖拽中 body.layout-dragging 禁用文本选择（CSS）；
 *   - 拖拽结束落盘 localStorage（easyssh.sidebarWidth / easyssh.barsH），
 *     启动恢复 + window resize 时 clamp（对齐既有 easyssh.sidebarCollapsed 口径）。
 * ============================================================ */

/** 拖拽判定阈值(px)：位移超过它判拖拽，否则算点击 */
export const DRAG_THRESHOLD_PX = 5;

/** 侧栏宽度边界(px)：防拖没了 */
export const SIDEBAR_W_MIN = 160;
export const SIDEBAR_W_MAX = 600;

/** 上区(toolbar+quickbar 合计)高度边界：最小 72px(两行可用)，最大 80% 视口高 */
export const BARS_TOTAL_MIN = 72;
export const BARS_TOTAL_MAX_RATIO = 0.8;
/** quickbar 自身最小高度(拖拽只改 quickbar 行，toolbar 行高由内容决定) */
export const QUICKBAR_H_MIN = 32;

/** 数值 clamp（NaN 回退 min；±Infinity 自然收敛到 max/min） */
export function clamp(v, min, max) {
  const n = Number(v);
  if (Number.isNaN(n)) return min;
  return Math.min(max, Math.max(min, n));
}

/**
 * 是否判为拖拽手势：位移（任一轴）超过阈值即拖拽。
 * @param {number} dx 位移 x
 * @param {number} dy 位移 y
 * @param {number} [threshold=DRAG_THRESHOLD_PX]
 * @returns {boolean}
 */
export function isDragGesture(dx, dy, threshold = DRAG_THRESHOLD_PX) {
  return Math.abs(dx) > threshold || Math.abs(dy) > threshold;
}

/** 侧栏宽度钳制：160–600px */
export function clampSidebarWidth(px) {
  return clamp(px, SIDEBAR_W_MIN, SIDEBAR_W_MAX);
}

/**
 * quickbar 高度钳制（上区拖拽口径）：
 * 上区合计 = toolbarH + quickbarH，钳在 [BARS_TOTAL_MIN, 0.8*viewportH]，
 * 且 quickbar 自身 ≥ QUICKBAR_H_MIN；返回最终 quickbar 高度。
 * viewportH 非有限时按 toolbarH+QUICKBAR_H_MIN 下限兜底。
 */
export function clampQuickbarHeight(px, toolbarH, viewportH) {
  const tb = Number.isFinite(Number(toolbarH)) ? Number(toolbarH) : 0;
  const totalMax = Number.isFinite(Number(viewportH))
    ? Math.max(BARS_TOTAL_MIN, Number(viewportH) * BARS_TOTAL_MAX_RATIO)
    : Number.POSITIVE_INFINITY;
  const totalMin = Math.max(BARS_TOTAL_MIN, tb + QUICKBAR_H_MIN);
  const total = clamp(tb + Number(px), totalMin, totalMax);
  return Math.max(QUICKBAR_H_MIN, total - tb);
}
