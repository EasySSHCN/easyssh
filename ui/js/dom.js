/* ============================================================
 * dom.js — 通用 DOM 工具（从 renderer.js 提取）
 * 职责：选择器快捷方式、HTML 转义、通用尺寸格式化
 * ============================================================ */

/* 全局选择器快捷方式（原 renderer.js 首行 const $） */
export const $ = (s) => document.querySelector(s);

/* HTML 转义（原 v2.9.0 会话列表使用的 escH，SFTP/传输队列复用） */
export function escH(v) {
  return String(v === null || v === undefined ? '' : v).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}

/* 字节数人性化（原 SFTP 面板 fmtSize） */
export function fmtSize(n) {
  if (n < 1024) return n + ' B';
  if (n < 1048576) return (n / 1024).toFixed(1) + ' KB';
  if (n < 1073741824) return (n / 1048576).toFixed(1) + ' MB';
  return (n / 1073741824).toFixed(2) + ' GB';
}

/* 传输速率人性化（原传输队列 fmtSpeed） */
export function fmtSpeed(bps) {
  if (!bps || bps <= 0) return '';
  if (bps < 1024) return Math.round(bps) + ' B/s';
  if (bps < 1048576) return (bps / 1024).toFixed(1) + ' KB/s';
  return (bps / 1048576).toFixed(1) + ' MB/s';
}

/* ============================================================
 * E6 扫码接力(会话二维码;加密与 PNG 生成在 src-tauri qrrelay.rs)——
 * 以下为纯解析函数,零 DOM 依赖,可在 Node 单测中直接 import。
 * ============================================================ */

/* 配对码 32 字符 → 8 组×4 字符(容忍空格/大小写;非法输入返回空数组) */
export function fmtPairingGroups(code) {
  const c = String(code || '').replace(/\s+/g, '').toUpperCase();
  if (!/^[0-9A-Z]{32}$/.test(c)) return [];
  const out = [];
  for (let i = 0; i < 32; i += 4) out.push(c.slice(i, i + 4));
  return out;
}

/* qr_export 返回结构校验:{dataUrl(png data url), encrypted, pairingCode, ttlSeconds} */
export function validateQrResult(r) {
  if (!r || typeof r !== 'object') return { ok: false, reason: '返回为空' };
  if (typeof r.dataUrl !== 'string' || !r.dataUrl.startsWith('data:image/png;base64,')) return { ok: false, reason: '二维码图片数据缺失' };
  if (typeof r.encrypted !== 'boolean') return { ok: false, reason: '加密标志缺失' };
  if (r.encrypted && fmtPairingGroups(r.pairingCode).length !== 8) return { ok: false, reason: '配对码格式错误' };
  if (!Number.isFinite(r.ttlSeconds) || r.ttlSeconds <= 0) return { ok: false, reason: '有效期缺失' };
  return { ok: true };
}
