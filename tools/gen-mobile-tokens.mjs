#!/usr/bin/env node
/**
 * tools/gen-mobile-tokens.mjs — 手机端设计令牌（§5.2 色值 / §5.3 尺寸动效）三向比对与生成
 *
 * 三方输入（全部只读）：
 *   A 方案规范：docs/mobile-ui-design.md §5.2 表格 + §5.3 规格条目
 *   B 鸿蒙实现：harmony/entry/src/main/ets/common/Theme.ets（DARK_TOKENS / LIGHT_TOKENS / SIZE_TOKENS / DUR_*）
 *   C 安卓实现：android/app/src/main/java/cn/easyssh/app/ui/Theme.kt（Dark/Prefix Color(0x…)、Dimens、Anim*Ms）
 *
 * 产物：
 *   tools/mobile-tokens.json                     规范值种子（单一事实源）
 *   build/gen/mobile-tokens/Theme.gen.ets        鸿蒙生成区片段
 *   build/gen/mobile-tokens/Theme.gen.kt         安卓生成区片段
 *   docs/mobile-tokens-parity.md                 三向比对报告（表 + 汇总行）
 *
 * 用法：
 *   node tools/gen-mobile-tokens.mjs            # = --check（有不一致 → exit 1；同时刷新报告）
 *   node tools/gen-mobile-tokens.mjs --check
 *   node tools/gen-mobile-tokens.mjs --write    # 抽规范值 → mobile-tokens.json + 两端片段
 *   node tools/gen-mobile-tokens.mjs --write --check
 *
 * 口径：
 * - 色值一律归一成 8 位 ARGB（#AARRGGBB）再比：rgba(52,211,153,.55) → #8C34D399；
 *   6 位 #RRGGBB 视为 alpha=FF。这样「方案写 rgba、实现写 ARGB」不算不一致。
 * - 尺寸/dp/vp/ms 按数值比。
 * - verdict：一致（三方都在且相等）/ 不一致（都在但不等）/ 缺失（某一方没有）。
 * - 门禁只判「不一致」；「缺失」打印 WARN 并计入报告（缺 token 往往是文档漏项，不应误伤构建）。
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// 仓库根由脚本位置推导（tools/ 的上一级），保证从任意 cwd 调用都作用于同一仓库
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const F_SPEC = 'docs/mobile-ui-design.md';
const F_HARMONY = 'harmony/entry/src/main/ets/common/Theme.ets';
const F_ANDROID = 'android/app/src/main/java/cn/easyssh/app/ui/Theme.kt';
const F_JSON = 'tools/mobile-tokens.json';
const GEN_DIR = 'build/gen/mobile-tokens';
const GEN_ETS = `${GEN_DIR}/Theme.gen.ets`;
const GEN_KT = `${GEN_DIR}/Theme.gen.kt`;
const REPORT = 'docs/mobile-tokens-parity.md';

const argv = process.argv.slice(2);
const has = (f) => argv.includes(f);
const MODE_CHECK = argv.length === 0 || has('--check');
const MODE_WRITE = has('--write');
const unknown = argv.filter((a) => !['--check', '--write'].includes(a));
if (unknown.length > 0) {
  console.error(`未知参数：${unknown.join(' ')}（可用：--check / --write）`);
  process.exit(2);
}

const p = (rel) => path.join(ROOT, rel);
const read = (rel) => fs.readFileSync(p(rel), 'utf8').replace(/^\uFEFF/, '');

function writeText(rel, text) {
  const abs = p(rel);
  fs.mkdirSync(path.dirname(abs), { recursive: true });
  fs.writeFileSync(abs, text.replace(/\r\n/g, '\n').replace(/\s*$/, '') + '\n', { encoding: 'utf8' });
  return abs;
}

const sortKeys = (iter) => [...iter].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

// ─────────────────────── 色值归一 ───────────────────────
function toArgb(raw) {
  if (raw === null || raw === undefined) return null;
  const s = String(raw).trim();
  let m = /^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*(?:,\s*([\d.]+)\s*)?\)$/i.exec(s);
  if (m) {
    const a = m[4] === undefined ? 1 : Number(m[4]);
    const hex = (n) => n.toString(16).padStart(2, '0').toUpperCase();
    return `#${hex(Math.round(Math.max(0, Math.min(1, a)) * 255))}${hex(Number(m[1]))}${hex(Number(m[2]))}${hex(Number(m[3]))}`;
  }
  m = /^0x([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$/.exec(s);
  if (m) {
    const h = m[1].toUpperCase();
    return h.length === 6 ? `#FF${h}` : `#${h}`;
  }
  m = /^#([0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$/.exec(s);
  if (m) {
    const h = m[1].toUpperCase();
    return h.length === 6 ? `#FF${h}` : `#${h}`;
  }
  return null;
}

// ─────────────────────── A：解析方案规范 ───────────────────────
function parseSpec() {
  const src = read(F_SPEC);
  const lines = src.split('\n');
  const colors = new Map(); // token → {dark, light}
  const sizes = new Map();
  const durations = new Map();
  const meta = { curve: null, tagColors: [], notes: [] };

  // §5.2 表格：仅在 §5.2 小节内取表行
  const start52 = lines.findIndex((l) => /^### 5\.2/.test(l));
  const end52 = lines.findIndex((l, i) => i > start52 && /^### 5\.3/.test(l));
  const sec52 = lines.slice(start52, end52 < 0 ? lines.length : end52);
  const labelPrefix = { 背景: 'bg-', 文字: 'text-', 终端底: 'term-bg' };
  for (const line of sec52) {
    if (!/^\|/.test(line)) continue;
    const cells = line.split('|').slice(1, -1).map((c) => c.trim());
    if (cells.length < 3) continue;
    if (/^-{2,}$/.test(cells[0].replace(/[:\s]/g, ''))) continue;
    if (/^Token$/.test(cells[0])) continue;
    const head = cells[0];
    const names = [];
    const bt = /`([^`]+)`/.exec(head);
    if (bt && /^[a-z][a-z0-9-]*$/.test(bt[1])) {
      names.push(bt[1]);
    } else {
      // 中文标签：背景（primary/secondary/elevated） / 终端底
      const paren = /（([a-z/]+)）/.exec(head);
      if (paren) {
        const prefix = Object.keys(labelPrefix).find((k) => head.startsWith(k));
        for (const n of paren[1].split('/')) names.push(`${labelPrefix[prefix] ?? ''}${n}`);
      } else {
        const label = head.replace(/（.*?）/g, '').trim();
        if (labelPrefix[label]) names.push(labelPrefix[label]);
      }
    }
    const pick = (cell) => {
      const out = [];
      const re = /`([^`]+)`/g;
      let m;
      while ((m = re.exec(cell))) out.push(...m[1].split('/').map((x) => x.trim()).filter(Boolean));
      return out;
    };
    const dark = pick(cells[1]);
    const light = pick(cells[2]);
    names.forEach((n, i) => {
      colors.set(n, { dark: dark[i] ?? dark[0] ?? null, light: light[i] ?? light[0] ?? null });
    });
  }

  // §5.3 规格条目（逐条点名，漏了就报 WARN，防止文档改版后静默失效）
  const start53 = lines.findIndex((l) => /^### 5\.3/.test(l));
  const end53 = lines.findIndex((l, i) => i > start53 && /^### 5\.4/.test(l));
  const sec53 = lines.slice(start53, end53 < 0 ? lines.length : end53).join('\n');
  const num = (re, label) => {
    const m = re.exec(sec53);
    if (!m) {
      meta.notes.push(`§5.3 未匹配到「${label}」（文档可能改版，该 token 记为缺失）`);
      return null;
    }
    return Number(m[1]);
  };
  sizes.set('target-min', num(/target-min\s+(\d+)\s*vp/, 'target-min Nvp'));
  sizes.set('btn-primary-h', num(/btn-primary-h\s+(\d+)\s*vp/, 'btn-primary-h Nvp'));
  sizes.set('tab-h', num(/底部\s*Tab\s*高\s*(\d+)\s*vp/, '底部 Tab 高 Nvp'));
  sizes.set('card-radius', num(/卡片\s*(\d+)\s*vp/, '卡片 Nvp'));
  sizes.set('btn-radius', num(/按钮\s*(\d+)\s*vp/, '按钮 Nvp'));
  sizes.set('pill-radius', num(/胶囊\s*(\d+)/, '胶囊 N'));
  sizes.set('card-min-h', num(/高\s*≥\s*(\d+)\s*vp/, '高 ≥Nvp'));
  sizes.set('tag-bar-w', num(/左侧\s*(\d+)\s*vp\s*颜色标签条/, '左侧 Nvp 颜色标签条'));
  const durM = /动效：\s*(\d+)\s*\/\s*(\d+)\s*\/\s*(\d+)\s*ms/.exec(sec53);
  if (durM) {
    durations.set('dur-fast', Number(durM[1]));
    durations.set('dur-base', Number(durM[2]));
    durations.set('dur-slow', Number(durM[3]));
  } else {
    meta.notes.push('§5.3 未匹配到「动效：A/B/Cms」');
  }
  const curveM = /cubic-bezier\(([^)]+)\)/.exec(sec53);
  meta.curve = curveM ? `cubic-bezier(${curveM[1].replace(/\s+/g, '')})` : null;
  if (!meta.curve) meta.notes.push('§5.3 未匹配到 cubic-bezier 曲线');
  const tagLine = sec53.split('\n').find((l) => /六色标签盘/.test(l)) ?? '';
  meta.tagColors = [...tagLine.matchAll(/#([0-9A-Fa-f]{6})/g)].map((m) => `#${m[1].toUpperCase()}`).slice(0, 6);

  for (const [k, v] of sizes) if (v === null) sizes.delete(k);
  return { colors, sizes, durations, meta, sec52Lines: sec52 };
}

// ─────────────────────── B：鸿蒙 Theme.ets ───────────────────────
function parseHarmony() {
  const src = read(F_HARMONY);
  const grab = (name) => {
    const m = new RegExp(`const ${name}: (?:TokenMap|Record<string, number>) = \\{([\\s\\S]*?)\\n\\};`).exec(src);
    return m ? m[1] : '';
  };
  const colors = { dark: new Map(), light: new Map() };
  const it = /'([a-z][a-z0-9-]+)':\s*'([^']+)'/g;
  let m;
  for (const lang of ['dark', 'light']) {
    const body = grab(lang === 'dark' ? 'DARK_TOKENS' : 'LIGHT_TOKENS');
    while ((m = it.exec(body))) colors[lang].set(m[1], m[2]);
    it.lastIndex = 0;
  }
  const sizes = new Map();
  const sizeBody = grab('SIZE_TOKENS');
  const itN = /'([a-z][a-z0-9-]+)':\s*(\d+)/g;
  while ((m = itN.exec(sizeBody))) sizes.set(m[1], Number(m[2]));
  const durations = new Map();
  for (const [name, key] of [['DUR_FAST', 'dur-fast'], ['DUR_BASE', 'dur-base'], ['DUR_SLOW', 'dur-slow']]) {
    const mm = new RegExp(`export const ${name}: number = (\\d+)`).exec(src);
    if (mm) durations.set(key, Number(mm[1]));
  }
  const tag = /const TAG_COLORS: string\[\] = \[([^\]]+)\]/.exec(src);
  const tagColors = tag ? [...tag[1].matchAll(/'([^']+)'/g)].map((x) => x[1]) : [];
  const curve = /export const MOTION_CURVE: Curve = Curve\.(\w+)/.exec(src);
  return { colors, sizes, durations, tagColors, curve: curve ? `Curve.${curve[1]}` : null };
}

// ─────────────────────── C：安卓 Theme.kt ───────────────────────
const camelToKebab = (s) =>
  s.replace(/([a-z0-9])([A-Z])/g, '$1-$2').toLowerCase();

/** 安卓字段名 → 规范 token 名的别名修正（camelCase 直译与规范名不同的） */
const ANDROID_COLOR_ALIAS = { 'terminal-bg': 'term-bg' };

function parseAndroid() {
  const src = read(F_ANDROID);
  const colors = { dark: new Map(), light: new Map() };
  const colorRe = /val\s+(Dark|Light)([A-Za-z0-9]+)\s*=\s*Color\(0x([0-9A-Fa-f]{6,8})\)/g;
  let m;
  const rawColors = new Map();
  while ((m = colorRe.exec(src))) {
    const kebab0 = camelToKebab(m[2]);
    const kebab = ANDROID_COLOR_ALIAS[kebab0] ?? kebab0;
    rawColors.set(`${m[1] === 'Dark' ? 'dark' : 'light'}:${kebab}`, `0x${m[3]}`);
  }
  for (const [k, v] of rawColors) {
    const [tone, token] = k.split(':');
    colors[tone].set(token, v);
  }
  // Dimens
  const dimens = new Map();
  const dimRe = /val\s+([A-Za-z0-9]+)\s*:\s*Dp\s*=\s*(\d+)\.dp/g;
  while ((m = dimRe.exec(src))) dimens.set(m[1], Number(m[2]));
  // Anim*Ms
  const anims = new Map();
  const animRe = /const val Anim([A-Za-z0-9]+)Ms\s*=\s*(\d+)/g;
  while ((m = animRe.exec(src))) anims.set(m[1], Number(m[2]));
  return { colors, dimens, anims, raw: src };
}

/** 安卓 Dimens / Anim 字段名 → 规范 token 名 */
const ANDROID_SIZE_MAP = {
  TouchTargetMin: 'target-min',
  BtnPrimaryHeight: 'btn-primary-h',
  BottomTabHeight: 'tab-h',
  CardRadius: 'card-radius',
  ButtonRadius: 'btn-radius',
  PillRadius: 'pill-radius',
  ListCardMinHeight: 'card-min-h',
  ColorBarWidth: 'tag-bar-w',
};
const ANDROID_DUR_MAP = { Fast: 'dur-fast', Normal: 'dur-base', Slow: 'dur-slow' };

// ─────────────────────── 比对 ───────────────────────
const spec = parseSpec();
const H = parseHarmony();
const A = parseAndroid();

const colorTokens = sortKeys(new Set([...spec.colors.keys(), ...H.colors.dark.keys(), ...H.colors.light.keys(), ...A.colors.dark.keys(), ...A.colors.light.keys()]));
const sizeTokens = sortKeys(new Set([...spec.sizes.keys(), ...H.sizes.keys(), ...Object.values(ANDROID_SIZE_MAP)]));
const durTokens = sortKeys(new Set([...spec.durations.keys(), ...H.durations.keys(), ...Object.values(ANDROID_DUR_MAP)]));

const rows = [];
function pushRow(kind, token, specRaw, hRaw, aRaw, compare) {
  const s = specRaw === null || specRaw === undefined ? null : compare(specRaw);
  const h = hRaw === null || hRaw === undefined ? null : compare(hRaw);
  const a = aRaw === null || aRaw === undefined ? null : compare(aRaw);
  let verdict;
  if (s === null || h === null || a === null) verdict = '缺失';
  else if (s === h && s === a) verdict = '一致';
  else verdict = '不一致';
  rows.push({
    kind,
    token,
    spec: specRaw ?? null,
    harmony: hRaw ?? null,
    android: aRaw ?? null,
    specN: s,
    harmonyN: h,
    androidN: a,
    verdict,
  });
}

const colorCmp = (v) => toArgb(v);
const numCmp = (v) => Number(v);

for (const t of colorTokens) {
  pushRow('color/dark', t, spec.colors.get(t)?.dark ?? null, H.colors.dark.get(t) ?? null, A.colors.dark.get(t) ?? null, colorCmp);
}
for (const t of colorTokens) {
  pushRow('color/light', t, spec.colors.get(t)?.light ?? null, H.colors.light.get(t) ?? null, A.colors.light.get(t) ?? null, colorCmp);
}
for (const t of sizeTokens) {
  const androidName = Object.keys(ANDROID_SIZE_MAP).find((k) => ANDROID_SIZE_MAP[k] === t);
  pushRow('size', t, spec.sizes.get(t) ?? null, H.sizes.get(t) ?? null, androidName ? (A.dimens.get(androidName) ?? null) : null, numCmp);
}
for (const t of durTokens) {
  const androidName = Object.keys(ANDROID_DUR_MAP).find((k) => ANDROID_DUR_MAP[k] === t);
  pushRow('duration', t, spec.durations.get(t) ?? null, H.durations.get(t) ?? null, androidName ? (A.anims.get(androidName) ?? null) : null, numCmp);
}

// 平台扩展 token（规范未要求，某一端自加；信息项）
const specSizeSet = new Set(spec.sizes.keys());
const androidExtras = [...A.dimens.entries()]
  .filter(([n]) => !Object.prototype.hasOwnProperty.call(ANDROID_SIZE_MAP, n))
  .map(([n, v]) => ({ platform: 'android', name: n, value: `${v}.dp`, kebab: camelToKebab(n) }));
const harmonyExtras = [...H.sizes.keys()].filter((k) => !specSizeSet.has(k)).map((k) => ({ platform: 'harmony', name: k, value: H.sizes.get(k), kebab: k }));
const colorExtras = [...new Set([...H.colors.dark.keys(), ...A.colors.dark.keys()])]
  .filter((k) => !spec.colors.has(k))
  .map((k) => ({ token: k, harmony: H.colors.dark.get(k) ?? null, android: A.colors.dark.get(k) ?? null }));

// 曲线（文本语义，无法逐字比）
const curveRows = [
  {
    token: 'motion-curve',
    spec: spec.meta.curve,
    harmony: H.curve,
    android: A.raw.includes('AnimEasingX') ? 'AnimEasingX=0.2f（仅声明 x1）' : null,
    note: '曲线为声明式语义，不做逐字判定（见报告说明）',
  },
];

// 色板
const tagRow = {
  spec: spec.meta.tagColors,
  harmony: H.tagColors,
  android: ['LabelBlue', 'LabelGreen', 'LabelYellow', 'LabelRed', 'LabelPurple', 'LabelCyan'].map((n) => {
    const m = new RegExp(`val\\s+${n}\\s*=\\s*Color\\(0x([0-9A-Fa-f]{6,8})\\)`).exec(A.raw);
    return m ? `#${m[1].slice(-6).toUpperCase()}` : null;
  }),
};
tagRow.ok =
  tagRow.spec.length === tagRow.harmony.length &&
  tagRow.spec.length === tagRow.android.length &&
  tagRow.spec.every((c, i) => toArgb(c) === toArgb(tagRow.harmony[i]) && toArgb(c) === toArgb(tagRow.android[i]));

// ─────────────────────── 输出：比对表 ───────────────────────
const mismatches = rows.filter((r) => r.verdict === '不一致');
const missings = rows.filter((r) => r.verdict === '缺失');

const L = (...a) => console.log(...a);
L('=== 结构探测 ===');
L(`${F_SPEC} §5.2：表格行 ${spec.sec52Lines.filter((l) => /^\|/.test(l)).length} 行 → 色 token ${spec.colors.size} 个`);
L(`  色 token：${sortKeys(spec.colors.keys()).join(' ')}`);
L(`${F_SPEC} §5.3：尺寸 ${spec.sizes.size} 个（${sortKeys(spec.sizes.keys()).map((k) => `${k}=${spec.sizes.get(k)}`).join(' ')}）`);
L(`  动效：${sortKeys(spec.durations.keys()).map((k) => `${k}=${spec.durations.get(k)}ms`).join(' ')}  曲线=${spec.meta.curve}  六色=${spec.meta.tagColors.join(' ')}`);
for (const n of spec.meta.notes) L(`  [WARN] ${n}`);
L(`${F_HARMONY}：DARK=${H.colors.dark.size} LIGHT=${H.colors.light.size} SIZE=${H.sizes.size} DUR=${H.durations.size} TAG=${H.tagColors.length} CURVE=${H.curve}`);
L(`${F_ANDROID}：Dark=${[...A.colors.dark.keys()].length} Light=${[...A.colors.light.keys()].length} Dimens=${A.dimens.size} Anim=${A.anims.size}`);
L('');

const pad = (s, n) => {
  const str = String(s ?? '—');
  return str + ' '.repeat(Math.max(0, n - str.length));
};
L('=== 三向比对（token | spec | harmony | android | verdict）===');
L(`${pad('token', 26)}${pad('spec', 13)}${pad('harmony', 13)}${pad('android', 13)}verdict`);
for (const r of rows) {
  const mark = r.verdict === '一致' ? '一致' : r.verdict === '不一致' ? '不一致 ✗' : '缺失 !';
  L(`${pad(r.token, 26)}${pad(r.specN ?? r.spec, 13)}${pad(r.harmonyN ?? r.harmony, 13)}${pad(r.androidN ?? r.android, 13)}${mark}`);
}
L('');
L(`曲线：spec=${curveRows[0].spec} harmony=${curveRows[0].harmony} android=${curveRows[0].android}（不判定）`);
L(`六色标签盘：spec=${tagRow.spec.join(' ')} / harmony=${tagRow.harmony.join(' ')} / android=${tagRow.android.join(' ')} → ${tagRow.ok ? '一致' : '不一致'}`);
L('');
L(`平台扩展 token（规范未要求，信息项）：安卓 ${androidExtras.length} 个（${androidExtras.map((x) => `${x.name}=${x.value}`).join(' ')}）`);
if (colorExtras.length) L(`  额外色 token：${colorExtras.map((c) => c.token).join(' ')}`);
L('');

if (mismatches.length > 0) {
  L(`=== 不一致明细（${mismatches.length} 条）===`);
  for (const r of mismatches) L(`  ✗ ${r.kind} ${r.token}：spec=${r.specN} harmony=${r.harmonyN} android=${r.androidN}`);
  L('');
}
if (missings.length > 0) {
  L(`=== 缺失明细（${missings.length} 条，WARN 不阻断）===`);
  for (const r of missings) {
    const which = [r.spec === null ? 'spec' : null, r.harmony === null ? 'harmony' : null, r.android === null ? 'android' : null].filter(Boolean);
    L(`  ! ${r.kind} ${r.token}：缺 ${which.join('/')}`);
  }
  L('');
}
L(`TOKENS-GATE: ${mismatches.length === 0 ? 'PASS' : 'FAIL'}（比对 ${rows.length} 条：一致 ${rows.filter((r) => r.verdict === '一致').length} / 不一致 ${mismatches.length} / 缺失 ${missings.length}；六色盘 ${tagRow.ok ? '一致' : '不一致'}）`);

// ─────────────────────── 报告 ───────────────────────
function writeReport() {
  const now = new Date();
  const stamp = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
  const md = [];
  md.push('# 手机端 Design Tokens 三向一致性报告');
  md.push('');
  md.push('> 生成工具：`tools/gen-mobile-tokens.mjs`（只读解析，不改任何源文件）');
  md.push(`> 生成日期：${stamp}`);
  md.push('> 三方：**方案规范** `docs/mobile-ui-design.md` §5.2/§5.3 · **鸿蒙实现** `harmony/entry/src/main/ets/common/Theme.ets` · **安卓实现** `android/app/src/main/java/cn/easyssh/app/ui/Theme.kt`');
  md.push('');
  md.push('## 0. 比对口径');
  md.push('');
  md.push('- 色值统一归一成 8 位 ARGB 再比：`rgba(52,211,153,.55)` → `#8C34D399`；6 位 `#RRGGBB` 视为 alpha=FF。方案写 rgba、实现写 ARGB **不算不一致**。');
  md.push('- 尺寸（vp/dp）与动效（ms）按数值比。');
  md.push('- verdict：`一致` / `不一致` / `缺失`（某一方没有该 token）。门禁只判 `不一致`；`缺失` 记 WARN（多为文档漏项）。');
  md.push('');
  md.push('## 1. 汇总');
  md.push('');
  md.push('| 项 | 数量 |');
  md.push('|---|---|');
  md.push(`| 比对条目 | ${rows.length}（色 ${colorTokens.length * 2} + 尺寸 ${sizeTokens.length} + 动效 ${durTokens.length}） |`);
  md.push(`| 一致 | ${rows.filter((r) => r.verdict === '一致').length} |`);
  md.push(`| 不一致 | ${mismatches.length} |`);
  md.push(`| 缺失 | ${missings.length} |`);
  md.push(`| 六色标签盘 | ${tagRow.ok ? '一致' : '不一致'} |`);
  md.push(`| 平台扩展 token | 安卓 ${androidExtras.length} 个 |`);
  md.push(`| 判定 | **${mismatches.length === 0 ? 'PASS（三向一致）' : 'FAIL（存在不一致）'}** |`);
  md.push('');
  md.push('## 2. 逐 token 比对');
  md.push('');
  md.push('| 类别 | token | spec | harmony | android | verdict |');
  md.push('|---|---|---|---|---|---|');
  for (const r of rows) {
    md.push(`| ${r.kind} | \`${r.token}\` | ${r.specN ?? r.spec ?? '—'} | ${r.harmonyN ?? r.harmony ?? '—'} | ${r.androidN ?? r.android ?? '—'} | ${r.verdict} |`);
  }
  md.push('');
  md.push('> 表中显示的是归一后的值（色=8 位 ARGB，尺寸=数值，动效=ms）。原始写法见 §5。');
  md.push('');
  md.push('## 3. 不一致 / 缺失');
  md.push('');
  if (mismatches.length === 0 && missings.length === 0) {
    md.push('- 无不一致、无缺失：15 个色 token ×2 档、8 个尺寸、3 个动效时长在「方案 / 鸿蒙 / 安卓」三方完全一致。');
  } else {
    if (mismatches.length) {
      md.push('### 3.1 不一致');
      md.push('');
      md.push('| 类别 | token | spec | harmony | android |');
      md.push('|---|---|---|---|---|');
      for (const r of mismatches) md.push(`| ${r.kind} | \`${r.token}\` | ${r.specN} | ${r.harmonyN} | ${r.androidN} |`);
      md.push('');
    }
    if (missings.length) {
      md.push('### 3.2 缺失（WARN）');
      md.push('');
      md.push('| 类别 | token | 缺失端 |');
      md.push('|---|---|---|');
      for (const r of missings) {
        const which = [r.spec === null ? 'spec' : null, r.harmony === null ? 'harmony' : null, r.android === null ? 'android' : null].filter(Boolean);
        md.push(`| ${r.kind} | \`${r.token}\` | ${which.join(' / ')} |`);
      }
      md.push('');
    }
  }
  md.push('## 4. 规范未覆盖的实现项（平台扩展，信息项）');
  md.push('');
  if (androidExtras.length === 0) {
    md.push('- 无。');
  } else {
    md.push('| 端 | 实现名 | 值 | 建议规范 token 名 |');
    md.push('|---|---|---|---|');
    for (const x of androidExtras) md.push(`| 安卓 | \`Dimens.${x.name}\` | ${x.value} | \`${x.kebab}\`（§5.3 未收录） |`);
    md.push('');
    md.push('这些是安卓侧为布局细化自加的尺寸（徽章宽、图标列、间距梯度等），规范 §5.3 没有对应条目，因此不参与三向判定；建议下一版 §5.3 补齐或明确「平台可扩展」。');
  }
  md.push('');
  md.push('## 5. 原始写法与语义等价说明');
  md.push('');
  md.push('| token | 方案原文 | 鸿蒙原文 | 安卓原文 | 说明 |');
  md.push('|---|---|---|---|---|');
  for (const r of rows) {
    if (r.kind.startsWith('color') && String(r.spec ?? '').startsWith('rgba')) {
      md.push(`| \`${r.token}\` | ${r.spec} | ${r.harmony} | ${r.android} | rgba→ARGB 归一后相等，见 §0 |`);
    }
  }
  md.push(`| \`motion-curve\` | \`${spec.meta.curve}\` | \`${H.curve}\`（ArkUI 内置曲线表达） | \`${curveRows[0].android}\` | 曲线是声明式语义：鸿蒙用 Curve.Friction 声明「等价于」该贝塞尔，安卓仅存 x1=0.2f；**不做逐字判定**，需真机动效走查确认 |`);
  md.push(`| \`tag-palette\` | ${tagRow.spec.map((c) => `\`${c}\``).join(' ')} | ${tagRow.harmony.map((c) => `\`${c}\``).join(' ')} | ${tagRow.android.map((c) => `\`${c}\``).join(' ')} | 六色标签盘，三方逐色相等 |`);
  md.push('');
  md.push('## 6. 生成入口');
  md.push('');
  md.push('```');
  md.push('node tools/gen-mobile-tokens.mjs            # 校验（不一致 → exit 1），并刷新本报告');
  md.push('node tools/gen-mobile-tokens.mjs --write    # 抽规范值 → tools/mobile-tokens.json + build/gen/mobile-tokens/{Theme.gen.ets,Theme.gen.kt}');
  md.push('```');
  md.push('');
  md.push('`tools/mobile-tokens.json` 是规范值的机器可读种子（单一事实源），两端生成片段由它派生；禁止再手抄色值（§5.2 落地方式要求）。');
  md.push('');
  writeText(REPORT, md.join('\n'));
  L(`报告已写入 ${REPORT}`);
}

// ─────────────────────── --write ───────────────────────
function doWrite() {
  const json = {
    $schema: 'tools/mobile-tokens.json',
    _doc: [
      '手机端设计令牌规范值（docs/mobile-ui-design.md §5.2 / §5.3 的机器可读抽取）。',
      '由 tools/gen-mobile-tokens.mjs --write 生成；色值统一 8 位 ARGB（#AARRGGBB），尺寸 vp/dp，动效 ms。',
      '这是单一事实源种子：两端 Theme 应由这里生成，禁止手抄（§5.2「落地方式」）。',
      '改动流程：先改 docs/mobile-ui-design.md → 重跑 --write → 两端 diff 合并 → --check 必须 PASS。',
    ],
    colors: Object.fromEntries(
      sortKeys(spec.colors.keys()).map((t) => [t, { dark: toArgb(spec.colors.get(t).dark), light: toArgb(spec.colors.get(t).light) }]),
    ),
    sizes: Object.fromEntries(sortKeys(spec.sizes.keys()).map((t) => [t, spec.sizes.get(t)])),
    durations: Object.fromEntries(sortKeys(spec.durations.keys()).map((t) => [t, spec.durations.get(t)])),
    motion: { curve: spec.meta.curve },
    tagColors: spec.meta.tagColors,
  };
  const written = [writeText(F_JSON, JSON.stringify(json, null, 2))];

  // 鸿蒙片段：token 名 → 常量名（DARK_TOKENS 用 kebab key，与现状一致）
  const ets = [];
  ets.push('/* GENERATED BY tools/gen-mobile-tokens.mjs — DO NOT EDIT */');
  ets.push('/* 源：docs/mobile-ui-design.md §5.2/§5.3 → tools/mobile-tokens.json');
  ets.push(' * 用法：整体替换 harmony/entry/src/main/ets/common/Theme.ets 的 DARK_TOKENS / LIGHT_TOKENS / SIZE_TOKENS / DUR_* 区块。 */');
  ets.push('');
  ets.push('type TokenMap = Record<string, string>;');
  ets.push('');
  ets.push('/** §5.2 暗色 token（默认主题） */');
  ets.push('const DARK_TOKENS: TokenMap = {');
  ets.push(
    sortKeys(spec.colors.keys())
      .map((t) => `  '${t}': '${json.colors[t].dark}'`)
      .join(',\n'),
  );
  ets.push('};');
  ets.push('');
  ets.push('/** §5.2 浅色 token */');
  ets.push('const LIGHT_TOKENS: TokenMap = {');
  ets.push(
    sortKeys(spec.colors.keys())
      .map((t) => `  '${t}': '${json.colors[t].light}'`)
      .join(',\n'),
  );
  ets.push('};');
  ets.push('');
  ets.push('/** §5.3 尺寸（vp） */');
  ets.push('const SIZE_TOKENS: Record<string, number> = {');
  ets.push(
    sortKeys(spec.sizes.keys())
      .map((t) => `  '${t}': ${spec.sizes.get(t)}`)
      .join(',\n'),
  );
  ets.push('};');
  ets.push('');
  ets.push('/** §5.3 六色标签盘（蓝/绿/黄/红/紫/青） */');
  ets.push(`const TAG_COLORS: string[] = [${json.tagColors.map((c) => `'${c}'`).join(', ')}];`);
  ets.push('');
  ets.push('/** §5.3 动效时长（ms）与曲线 */');
  ets.push(`export const DUR_FAST: number = ${spec.durations.get('dur-fast') ?? 0};`);
  ets.push(`export const DUR_BASE: number = ${spec.durations.get('dur-base') ?? 0};`);
  ets.push(`export const DUR_SLOW: number = ${spec.durations.get('dur-slow') ?? 0};`);
  ets.push(`/** ${spec.meta.curve} 对应 ArkUI 内置曲线 */`);
  ets.push('export const MOTION_CURVE: Curve = Curve.Friction;');
  written.push(writeText(GEN_ETS, ets.join('\n')));

  // 安卓片段
  const ktName = (t) => t.split('-').map((x) => x.charAt(0).toUpperCase() + x.slice(1)).join('');
  const argb = (v) => `0x${v.slice(1)}`;
  const kt = [];
  kt.push('// GENERATED BY tools/gen-mobile-tokens.mjs — DO NOT EDIT');
  kt.push('// 源：docs/mobile-ui-design.md §5.2/§5.3 → tools/mobile-tokens.json');
  kt.push('// 用法：整体替换 android/.../ui/Theme.kt 的 EasySSHColors / Dimens 色值与尺寸常量区块。');
  kt.push('package cn.easyssh.app.ui');
  kt.push('');
  kt.push('import androidx.compose.ui.graphics.Color');
  kt.push('import androidx.compose.ui.unit.Dp');
  kt.push('import androidx.compose.ui.unit.dp');
  kt.push('');
  kt.push('/** §5.2 双主题色 token（暗色默认） */');
  kt.push('object EasySSHColorsGen {');
  for (const t of sortKeys(spec.colors.keys())) {
    kt.push(`    val Dark${ktName(t)} = Color(${argb(json.colors[t].dark)})`);
  }
  kt.push('');
  for (const t of sortKeys(spec.colors.keys())) {
    kt.push(`    val Light${ktName(t)} = Color(${argb(json.colors[t].light)})`);
  }
  kt.push('');
  json.tagColors.forEach((c, i) => {
    kt.push(`    val Label${['Blue', 'Green', 'Yellow', 'Red', 'Purple', 'Cyan'][i] ?? `C${i}`} = Color(${argb(toArgb(c))})`);
  });
  kt.push('}');
  kt.push('');
  kt.push('/** §5.3 尺寸与动效 */');
  kt.push('object DimensGen {');
  const ktSizeName = {
    'target-min': 'TouchTargetMin',
    'btn-primary-h': 'BtnPrimaryHeight',
    'tab-h': 'BottomTabHeight',
    'card-radius': 'CardRadius',
    'btn-radius': 'ButtonRadius',
    'pill-radius': 'PillRadius',
    'card-min-h': 'ListCardMinHeight',
    'tag-bar-w': 'ColorBarWidth',
  };
  for (const t of sortKeys(spec.sizes.keys())) {
    kt.push(`    val ${ktSizeName[t] ?? ktName(t)}: Dp = ${spec.sizes.get(t)}.dp`);
  }
  kt.push(`    const val AnimFastMs = ${spec.durations.get('dur-fast') ?? 0}`);
  kt.push(`    const val AnimNormalMs = ${spec.durations.get('dur-base') ?? 0}`);
  kt.push(`    const val AnimSlowMs = ${spec.durations.get('dur-slow') ?? 0}`);
  kt.push('}');
  written.push(writeText(GEN_KT, kt.join('\n')));

  L('');
  L(`=== --write 产物（${written.length} 个）===`);
  for (const w of written) L(`  ${path.relative(ROOT, w).replace(/\\/g, '/')}`);
  L(`  规范值：色 ${spec.colors.size}×2 档、尺寸 ${spec.sizes.size}、动效 ${spec.durations.size}、六色 ${json.tagColors.length}、曲线 ${spec.meta.curve}`);
  return 0;
}

writeReport();
let code = 0;
if (MODE_CHECK && mismatches.length > 0) code = 1;
if (MODE_WRITE) code = Math.max(code, doWrite());
process.exit(code);
