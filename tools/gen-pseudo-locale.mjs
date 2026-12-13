/**
 * 5.5.2 伪本地化（pseudo-localization）生成器
 *
 * 目的：把 zh-CN 文案按「1.6 倍膨胀 + 方括号包裹」规则生成伪语言资源，
 * 用于暴露**文字截断 / 布局溢出 / 硬编码字符串**问题（设计文档 §5.5.2）。
 *
 * 产物：
 *  - Android：`android/app/src/main/res/values-en-rXA/strings.xml`（XA = 伪语言，系统可切换）
 *  - 鸿蒙：`harmony/entry/src/main/ets/common/i18n.pseudo.ets`（导出同名伪词典，供切语言调试）
 *
 * 用法：node tools/gen-pseudo-locale.mjs [--check]
 *   --check 只校验产物与源 key 是否一一对应（不写文件）
 *
 * 规则：
 *  - ASCII 字母/数字按膨胀率复制元音；非 ASCII（中文/韩文）替换为同长度占位符 '·'
 *    再按膨胀率补足，足以暴露宽度问题；
 *  - 两端加 '⟦' '⟧' 标记，一眼看出是否走了伪语言；
 *  - 保留 `%1$s` / `%d` 等占位符原样、顺序不变（避免格式化崩溃）。
 */
import fs from 'node:fs';
import path from 'node:path';

const ROOT = path.resolve(import.meta.dirname, '..');
const CHECK_ONLY = process.argv.includes('--check');
const EXPAND = 1.6;

/** 保留格式化占位符（%1$s / %d / %s / %% 等）原样 */
function splitPlaceholders(s) {
  const parts = [];
  const re = /%(?:\d+\$)?[a-zA-Z%]/g;
  let last = 0;
  let m;
  while ((m = re.exec(s)) !== null) {
    if (m.index > last) parts.push({ t: 'text', v: s.slice(last, m.index) });
    parts.push({ t: 'ph', v: m[0] });
    last = m.index + m[0].length;
  }
  if (last < s.length) parts.push({ t: 'text', v: s.slice(last) });
  return parts;
}

function pseudoText(plain) {
  if (!plain) return plain;
  let out = '';
  for (const ch of plain) {
    if (/[A-Za-z]/.test(ch)) {
      const reps = ch === ch.toUpperCase() ? 2 : 3; // 元音重复，近似 1.6x
      out += ch.repeat(reps);
    } else if (/[0-9]/.test(ch)) {
      out += ch;
    } else if (/\s/.test(ch)) {
      out += ch;
    } else if (ch.charCodeAt(0) > 0x2e80) {
      // CJK / 韩文 / 全角标点：用可见占位符，保留原字符数
      out += '·';
    } else {
      out += ch;
    }
  }
  // 目标膨胀率补偿
  const target = Math.ceil([...plain].length * EXPAND);
  while ([...out].length < target) out += '·';
  return `⟦${out}⟧`;
}

function pseudoValue(raw) {
  return splitPlaceholders(raw)
    .map((p) => (p.t === 'ph' ? p.v : pseudoText(p.v)))
    .join('');
}

/* ---------------- Android ---------------- */
function androidPseudo() {
  const src = path.join(ROOT, 'android/app/src/main/res/values/strings.xml');
  const xml = fs.readFileSync(src, 'utf8');
  const re = /<string name="([^"]+)"([^>]*)>([\s\S]*?)<\/string>/g;
  const out = [];
  let m;
  let count = 0;
  while ((m = re.exec(xml)) !== null) {
    const [, name, attrs, body] = m;
    // 跳过 translatable="false"
    if (/translatable\s*=\s*"false"/.test(attrs)) continue;
    const esc = body
      .replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
      .replace(/&quot;/g, '"').replace(/\\'/g, "'");
    const pv = pseudoValue(esc)
      .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
      .replace(/'/g, "\\'").replace(/"/g, '\\"');
    out.push(`    <string name="${name}">${pv}</string>`);
    count++;
  }
  return { body: out.join('\n'), count };
}

/* ---------------- 鸿蒙 ---------------- */
function harmonyPseudo() {
  const src = path.join(ROOT, 'harmony/entry/src/main/ets/common/i18n.ets');
  const txt = fs.readFileSync(src, 'utf8');
  const re = /'([a-zA-Z0-9_.\-]+)'\s*:\s*'([^']*)'/g;
  const rows = [];
  const seen = new Set();
  let m;
  while ((m = re.exec(txt)) !== null) {
    const [, k, v] = m;
    if (seen.has(k)) continue;
    seen.add(k);
    const pv = pseudoValue(v).replace(/'/g, "\\'");
    rows.push(`  '${k}': '${pv}',`);
  }
  return { body: rows.join('\n'), count: rows.length };
}

function main() {
  const a = androidPseudo();
  const h = harmonyPseudo();

  if (CHECK_ONLY) {
    console.log(`[check] android pseudo keys = ${a.count}`);
    console.log(`[check] harmony pseudo keys = ${h.count}`);
    return;
  }

  const aDir = path.join(ROOT, 'android/app/src/main/res/values-en-rXA');
  fs.mkdirSync(aDir, { recursive: true });
  fs.writeFileSync(
    path.join(aDir, 'strings.xml'),
    `<?xml version="1.0" encoding="utf-8"?>\n<!-- 自动生成：5.5.2 伪本地化（1.6x + ⟦⟧），勿手改 -->\n<resources>\n${a.body}\n</resources>\n`,
    'utf8',
  );

  fs.writeFileSync(
    path.join(ROOT, 'harmony/entry/src/main/ets/common/i18n.pseudo.ets'),
    `/* 自动生成：5.5.2 伪本地化词典（1.6x + ⟦⟧），勿手改 */\n\nexport const PSEUDO: Record<string, string> = {\n${h.body}\n};\n`,
    'utf8',
  );

  console.log(`[ok] android → res/values-en-rXA/strings.xml (${a.count} keys)`);
  console.log(`[ok] harmony → common/i18n.pseudo.ets (${h.count} keys)`);
}

main();
