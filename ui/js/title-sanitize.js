/* ============================================================
 * title-sanitize.js — 窗口/标签标题注入防护（开发设计方案 §3.3⑤）
 *
 * 背景：远端可随时输出 OSC 0 / OSC 2（`ESC ] 0 ; <title> BEL` /
 * `ESC ] 2 ; <title> ST`），xterm 会把它解析成「终端标题」（OSC 1 只改图标名）。
 * 若 `<title>` 里混入控制字符、换行、超长内容或 HTML 片段，会造成显示注入：
 * 换行伪造提示行、标题栏被撑爆、以及任何把它当 HTML 插入的地方触发 XSS。
 *
 * 本模块只做「纯字符串 → 纯字符串」的净化，不碰 DOM，因此：
 *   - 浏览器侧由 ui/js/terminal.js 引入（并挂到 window.sanitizeTitle 便于单测）；
 *   - Node 侧由 ui/js/title-sanitize.selftest.mjs 直接 import（无需打包器）。
 *
 * 规则（按顺序）：
 *   1) 去掉全部 C0（U+0000–U+001F，含 \r \n \t 与 ESC \x1b）与 C1（U+0080–U+009F）；
 *      顺带收口 DEL（U+007F）；
 *   2) 去掉孤立代理项（U+D800–U+DFFF）与行/段分隔符 U+2028 / U+2029；
 *   3) 按 Unicode 码点截断到 200（不是 UTF-16 code unit，故 emoji 不会被切半个）；
 *   4) 首尾空白 trim；
 *   5) 结果为空串时返回调用方给的兜底（默认 "EasySSH"）。
 * ============================================================ */

/** 标题最多保留的 Unicode 码点数（超出部分丢弃，不补省略号，避免标题被再次撑爆） */
export const TITLE_MAX_CODEPOINTS = 200;

/** 空标题兜底（应用名） */
export const TITLE_FALLBACK = 'EasySSH';

/**
 * 单个码点是否必须被剔除。
 * 注意：成对代理项在 for..of 迭代里会被合成一个码点（> U+FFFF），
 * 只有「孤立代理项」才会以自身码点出现，所以这条判断正好只打中孤立的那种。
 */
function isForbiddenCodePoint(cp) {
  if (cp <= 0x1f) return true;                 // C0，含 \x00-\x1f（\r \n \t \x1b …）
  if (cp === 0x7f) return true;                // DEL
  if (cp >= 0x80 && cp <= 0x9f) return true;   // C1
  if (cp === 0x2028 || cp === 0x2029) return true; // 行分隔符 / 段分隔符
  if (cp >= 0xd800 && cp <= 0xdfff) return true;   // 孤立代理项
  return false;
}

/**
 * 过滤 + 按码点截断 + trim。空结果返回 ''（不套兜底，便于调用方自行决定）。
 * @param {unknown} input
 * @returns {string}
 */
function filterTitleText(input) {
  const src = input == null ? '' : String(input);
  let out = '';
  let taken = 0;
  // for..of 按 Unicode 码点迭代，emoji（代理对）作为一个整体参与截断计数
  for (const ch of src) {
    const cp = ch.codePointAt(0);
    if (isForbiddenCodePoint(cp)) continue;
    out += ch;
    if (++taken >= TITLE_MAX_CODEPOINTS) break;
  }
  return out.trim();
}

/**
 * 净化一个来自终端（OSC 0 / OSC 2）或任何外部来源的标题。
 * @param {unknown} raw 原始标题文本（任意类型，内部会 String 化；null/undefined 视为空）
 * @param {string} [fallback] 净化后为空时的兜底文本（默认 "EasySSH"）
 * @returns {string} 可直接写入 document.title / textContent / aria-label 的安全文本
 */
export function sanitizeTitle(raw, fallback = TITLE_FALLBACK) {
  const cleaned = filterTitleText(raw);
  if (cleaned) return cleaned;
  const fb = filterTitleText(fallback);
  return fb || TITLE_FALLBACK;
}

/* 便于无打包器的单测/控制台直接取用（Node 下无 window，跳过） */
if (typeof window !== 'undefined') {
  window.sanitizeTitle = sanitizeTitle;
  window.__TITLE_MAX_CODEPOINTS = TITLE_MAX_CODEPOINTS;
  window.__TITLE_FALLBACK = TITLE_FALLBACK;
}
