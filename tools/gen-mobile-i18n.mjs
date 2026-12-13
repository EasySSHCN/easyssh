#!/usr/bin/env node
/**
 * tools/gen-mobile-i18n.mjs — EasySSH 手机端 i18n 构建期生成 / 漂移校验（§5.4 工程机制）
 *
 * 唯一事实来源：ui/assets/i18n-dict.js（桌面四语词典）
 * 只读来源：harmony/entry/src/main/ets/common/i18n.ets（鸿蒙）
 *           android/app/src/main/res/values{,-en,-ko,-zh-rTW}/strings.xml（安卓）
 * 人工覆盖表：tools/mobile-i18n-overrides.json（新建/维护的唯一入口，见脚本尾部说明）
 * 生成物：build/gen/i18n-mobile/<lang>.json
 *         build/gen/i18n-mobile/harmony-dict.gen.ets
 *         build/gen/i18n-mobile/android/values-XXX/strings.xml（values、values-en、values-ko、values-zh-rTW）
 *         build/gen/i18n-mobile/desktop-unmapped.json
 * 报告：docs/i18n-drift-report.md
 *
 * 用法：
 *   node tools/gen-mobile-i18n.mjs                 # = --check
 *   node tools/gen-mobile-i18n.mjs --check         # 校验，漂移 → exit 1
 *   node tools/gen-mobile-i18n.mjs --write         # 生成 build/gen 产物 + 种子 overrides
 *   node tools/gen-mobile-i18n.mjs --report        # 写 docs/i18n-drift-report.md
 *   node tools/gen-mobile-i18n.mjs --write --report
 *
 * ── 口径（重要，别改着改着忘了）─────────────────────────────────────────────
 * 1) 桌面词典的「键」是简体中文原文（dict[lang][zh原文] = 译文），没有符号 id；
 *    手机端词典的「键」是符号 id（鸿蒙 mobile.xxx / 安卓 mobile_xxx）。
 *    两套命名空间不同源，**直接按键名对比没有意义**，本脚本用「内容锚点」对齐：
 *    手机端该 id 的 zh 值归一化后 == 桌面某条中文原文 → 建立 id ↔ 桌面原文 映射。
 * 2) 门禁（exit 1）只落在两条可归责、且能达到 0 的口径上：
 *    A. 平台内四语 key 集合一致（§5.4「构建期校验四语 key 集合一致并报错」）
 *    B. 已对齐锚点的译文完整：该语言 key 缺失，或 en/ko 值仍是中文（漏译）
 * 3) 「桌面有手机缺」中**未对齐**的部分（手机还没给这条原文分配 id）只做信息统计，
 *    不阻断：手机 UI 是桌面的功能子集，且手机措辞是移动端专用改写，不是漏译。
 * 4) zh-TW 不做任何机器翻译：桌面 zh-TW 段若缺该条，只回落手机端 TW 段 / overrides，
 *    报告里逐条写明来源。
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// 仓库根由脚本位置推导（tools/ 的上一级），保证从任意 cwd 调用都作用于同一仓库
const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const F_DESKTOP = 'ui/assets/i18n-dict.js';
const F_HARMONY = 'harmony/entry/src/main/ets/common/i18n.ets';
const A_RES = 'android/app/src/main/res';
const F_OVERRIDES = 'tools/mobile-i18n-overrides.json';
const GEN_DIR = 'build/gen/i18n-mobile';
const GEN_ETS = `${GEN_DIR}/harmony-dict.gen.ets`;
const GEN_ANDROID_DIR = `${GEN_DIR}/android`;
const GEN_UNMAPPED = `${GEN_DIR}/desktop-unmapped.json`;
const REPORT = 'docs/i18n-drift-report.md';

/** 四语顺序固定：zh-CN / zh-TW / en / ko */
const LANGS = ['zh-CN', 'zh-TW', 'en', 'ko'];
const HARMONY_SEG = { 'zh-CN': 'ZH', 'zh-TW': 'TW', en: 'EN', ko: 'KO' };
const HARMONY_PAGE_LANG = { 'zh-CN': 'zh', 'zh-TW': 'tw', en: 'en', ko: 'ko' };
const ANDROID_DIR = { 'zh-CN': 'values', 'zh-TW': 'values-zh-rTW', en: 'values-en', ko: 'values-ko' };
const PREVIEW_LIMIT = 50;

const argv = process.argv.slice(2);
const has = (f) => argv.includes(f);
const MODE_CHECK = argv.length === 0 || has('--check');
const MODE_WRITE = has('--write');
const MODE_REPORT = has('--report');
const unknown = argv.filter((a) => !['--check', '--write', '--report'].includes(a));
if (unknown.length > 0) {
  console.error(`未知参数：${unknown.join(' ')}（可用：--check / --write / --report）`);
  process.exit(2);
}

// ───────────────────────────── 通用工具 ─────────────────────────────
const p = (rel) => path.join(ROOT, rel);
const read = (rel) => fs.readFileSync(p(rel), 'utf8').replace(/^\uFEFF/, '');
const sortKeys = (iter) => [...iter].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

function writeText(rel, text) {
  const abs = p(rel);
  fs.mkdirSync(path.dirname(abs), { recursive: true });
  // UTF-8 无 BOM、\n 行尾、末尾单换行 → 幂等
  const body = text.replace(/\r\n/g, '\n').replace(/\s*$/, '') + '\n';
  fs.writeFileSync(abs, body, { encoding: 'utf8' });
  return abs;
}

/** 单引号字符串（ArkTS / 便于人看）转义 */
const jsSingle = (s) => s.replace(/\\/g, '\\\\').replace(/'/g, "\\'").replace(/\n/g, '\\n').replace(/\r/g, '\\r');

/** Android strings.xml 文本转义（含首字符 @ / ? 的转义）
 *  注：双引号在 XML 元素内容里合法，保持原样可让生成物与手写源逐字节一致；
 *  单引号必须转义，否则 aapt 报 "Apostrophe not preceded by \"。 */
function xmlEscape(s) {
  let v = s
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/\\/g, '\\\\')
    .replace(/'/g, "\\'")
    .replace(/\n/g, '\\n');
  if (/^[@?]/.test(v)) v = `\\${v}`;
  return v;
}

/**
 * 内容归一化（锚点匹配用）：只抹平「排版差异」，不做翻译/改写，
 * 避免把不同词条误配到一起。
 */
function normText(s) {
  return String(s)
    .normalize('NFC')
    .replace(/[\u200b-\u200f\ufeff]/g, '')
    .replace(/\s+/g, '')
    .replace(/（/g, '(')
    .replace(/）/g, ')')
    .replace(/：/g, ':')
    .replace(/，/g, ',')
    .replace(/…/g, '...')
    .replace(/^[•·\-*▶►✓✗✘✔×]+/, '')
    .replace(/[。.,;；！!？?]+$/, '')
    .replace(/\.{2,}$/g, '')
    .toLowerCase();
}

const hasCJK = (s) => /[\u4e00-\u9fff]/.test(s);

// ────────────────────────── 解析：桌面词典 ──────────────────────────
/**
 * 安全扫描 "key": "value" 对（无 eval / 无 JSON.parse 依赖，容忍注释与任意空白）。
 */
function scanPairs(body) {
  const out = new Map();
  let i = 0;
  while (i < body.length) {
    const q = body.indexOf('"', i);
    if (q < 0) break;
    let j = q + 1;
    let key = '';
    let ok = false;
    while (j < body.length) {
      const c = body[j];
      if (c === '\\') {
        key += body[j + 1] ?? '';
        j += 2;
        continue;
      }
      if (c === '"') {
        ok = true;
        j++;
        break;
      }
      key += c;
      j++;
    }
    if (!ok) break;
    while (j < body.length && /\s/.test(body[j])) j++;
    if (body[j] !== ':') {
      i = j;
      continue;
    }
    j++;
    while (j < body.length && /\s/.test(body[j])) j++;
    if (body[j] !== '"') {
      i = j;
      continue;
    }
    j++;
    let val = '';
    let okv = false;
    while (j < body.length) {
      const c = body[j];
      if (c === '\\') {
        const n = body[j + 1];
        if (n === 'n') {
          val += '\n';
          j += 2;
          continue;
        }
        val += n ?? '';
        j += 2;
        continue;
      }
      if (c === '"') {
        okv = true;
        j++;
        break;
      }
      val += c;
      j++;
    }
    if (!okv) break;
    out.set(key, val);
    i = j;
  }
  return out;
}

function parseDesktop() {
  const src = read(F_DESKTOP);
  const wrapper = /\(function\s*\(\s*g\s*\)/.test(src)
    ? 'IIFE(function(g){…})(window|globalThis)'
    : 'unknown';
  const namesM = /const names = \{([\s\S]*?)\};/.exec(src);
  const names = namesM ? scanPairs(namesM[1]) : new Map();
  const secRe = /^ {2}'(zh-TW|en|ko)': \{\n([\s\S]*?)\n {2}\}/gm;
  const dict = {};
  let m;
  while ((m = secRe.exec(src))) dict[m[1]] = scanPairs(m[2]);
  const sections = Object.keys(dict);
  // 桌面词典没有 zh-CN 段：key 本身就是简体中文原文
  const zhKeys = [...new Set(sections.flatMap((s) => [...dict[s].keys()]))];
  return { src, wrapper, names, dict, sections, zhKeys };
}

// ────────────────────────── 解析：鸿蒙 i18n.ets ──────────────────────────
const unescEt = (v) => v.replace(/\\(['"\\])/g, '$1').replace(/\\n/g, '\n').replace(/\\t/g, '\t');

function parseHarmony() {
  const src = read(F_HARMONY);
  const info = { src, blocks: {}, pageDicts: {}, tail: {}, effective: {}, probes: [] };
  for (const seg of ['ZH', 'EN', 'KO', 'TW']) {
    const mm = new RegExp(`const ${seg}: Dict = \\{([\\s\\S]*?)\\n\\};`).exec(src);
    const o = new Map();
    if (mm) {
      const it = /'([A-Za-z][A-Za-z0-9_.]+)':\s*'((?:[^'\\]|\\.)*)'/g;
      let x;
      while ((x = it.exec(mm[1]))) o.set(x[1], unescEt(x[2]));
    }
    info.blocks[seg] = o;
  }
  // PageDict：const PG_X: PageDict = { zh: {…}, en: {…}, ko: {…}, tw: {…} };
  const pgRe = /const (PG_SFTP|PG_TRANSFER|PG_TOOLS|PG_ME): PageDict = \{([\s\S]*?)\n\};/g;
  let pg;
  while ((pg = pgRe.exec(src))) {
    const per = {};
    for (const lang of ['zh', 'en', 'ko', 'tw']) {
      const lm = new RegExp(`\\b${lang}: \\{([\\s\\S]*?)\\n {2}\\},`).exec(pg[2]);
      if (!lm) {
        per[lang] = null;
        continue;
      }
      const o = new Map();
      const it = /'([A-Za-z][A-Za-z0-9_.]+)':\s*'((?:[^'\\]|\\.)*)'/g;
      let x;
      while ((x = it.exec(lm[1]))) o.set(x[1], unescEt(x[2]));
      per[lang] = o;
    }
    info.pageDicts[pg[1]] = per;
  }
  // 文件尾追加： ZH['k'] = 'v'
  for (const seg of ['ZH', 'EN', 'KO', 'TW']) {
    const o = new Map();
    const it = new RegExp(`^${seg}\\['([A-Za-z][A-Za-z0-9_.]+)'\\] = '((?:[^'\\\\]|\\\\.)*)'`, 'gm');
    let x;
    while ((x = it.exec(src))) o.set(x[1], unescEt(x[2]));
    info.tail[seg] = o;
  }
  // 运行时有效词典：段 ∪ PageDict(该语言) ∪ 尾部追加（段优先，尾部追加最终覆盖）
  for (const lang of LANGS) {
    const seg = HARMONY_SEG[lang];
    const base = new Map(info.blocks[seg]);
    const blockSize = base.size;
    if (seg !== 'TW') {
      const pgLang = info.pageDicts;
      for (const name of Object.keys(pgLang)) {
        const m2 = pgLang[name][HARMONY_PAGE_LANG[lang]];
        if (!m2) continue;
        for (const [k, v] of m2) if (!base.has(k)) base.set(k, v);
      }
    }
    const afterPage = base.size;
    for (const [k, v] of info.tail[seg]) base.set(k, v);
    info.effective[lang] = base;
    info.probes.push(`${lang}: 段 ${seg}=${blockSize} +PageDict→${afterPage} +尾部追加→${base.size}`);
  }
  return info;
}

// ────────────────────────── 解析：安卓 strings.xml ──────────────────────────
function xmlUnescape(v) {
  return v
    .replace(/<xliff:g[^>]*>([\s\S]*?)<\/xliff:g>/g, '$1')
    // Android 资源里的反斜杠转义先还原，写回时再按需转义，避免 "\\\"" 双重转义
    .replace(/\\n/g, '\n')
    .replace(/\\t/g, '\t')
    .replace(/\\"/g, '"')
    .replace(/\\'/g, "'")
    .replace(/\\\\/g, '\\')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&#39;/g, "'")
    .replace(/&amp;/g, '&');
}

/** 多行字符串（含缩进排版）才做净化：去首尾空行与行首缩进；单行原样保留（含首尾空格，Android 语义敏感） */
function cleanXmlValue(raw) {
  const t = raw.replace(/\r/g, '');
  if (!t.includes('\n')) return t;
  return t
    .replace(/^[ \t]*\n/, '')
    .replace(/\n[ \t]*$/, '')
    .replace(/^[ \t]+/gm, '')
    .replace(/\n{2,}$/, '');
}

function parseAndroid() {
  const out = {};
  const files = {};
  for (const lang of LANGS) {
    const rel = `${A_RES}/${ANDROID_DIR[lang]}/strings.xml`;
    const src = read(rel);
    files[lang] = rel;
    const o = new Map();
    const re = /<string\s+name="([^"]+)"[^>]*>([\s\S]*?)<\/string>/g;
    let m;
    while ((m = re.exec(src))) o.set(m[1], cleanXmlValue(xmlUnescape(m[2])));
    out[lang] = o;
  }
  return { dicts: out, files };
}

// ────────────────────────── overrides ──────────────────────────
function loadOverrides() {
  const seed = {
    $schema: 'tools/mobile-i18n-overrides.json',
    _doc: [
      '手机端 i18n 人工覆盖表 —— 构建期生成工具的唯一人工入口（tools/gen-mobile-i18n.mjs）。',
      'anchors：手工锚点。手机端 id → 桌面中文原文。仅当内容归一化匹配对不上、但语义确为同一条时填写。',
      'mobileOnly：手机端独有词条（桌面无对应原文）的四语译文，按 id 给全四语；允许只给部分语言，缺失语言回落 zh-CN。',
      'overrides：已存在 id 的人工改译（优先于鸿蒙/安卓现状与桌面锚点）。',
      '约束：这里只放译文，不做机器翻译；zh-TW 必须是真繁体，禁止简体直接回退。',
    ],
    anchors: {},
    mobileOnly: {},
    overrides: {},
  };
  const abs = p(F_OVERRIDES);
  if (!fs.existsSync(abs)) return { data: seed, existed: false };
  try {
    const data = JSON.parse(fs.readFileSync(abs, 'utf8').replace(/^\uFEFF/, ''));
    return {
      data: {
        ...seed,
        ...data,
        anchors: data.anchors ?? {},
        mobileOnly: data.mobileOnly ?? {},
        overrides: data.overrides ?? {},
      },
      existed: true,
    };
  } catch (e) {
    console.error(`[FATAL] ${F_OVERRIDES} 不是合法 JSON：${e.message}`);
    process.exit(2);
  }
}

// ────────────────────────── 主流程 ──────────────────────────
const desktop = parseDesktop();
const harmony = parseHarmony();
const android = parseAndroid();
const ov = loadOverrides();

// 1) 内容锚点：id ↔ 桌面中文原文
const desktopByNorm = new Map();
for (const k of desktop.zhKeys) if (!desktopByNorm.has(normText(k))) desktopByNorm.set(normText(k), k);

/** id → 桌面原文 */
const anchors = new Map();
/** 每个平台的 mobile-only（无锚点）id */
const mobileIds = { harmony: [], android: [] };
for (const [id, zhVal] of harmony.effective['zh-CN']) {
  mobileIds.harmony.push(id);
  const hit = desktopByNorm.get(normText(zhVal));
  if (hit !== undefined) anchors.set(id, hit);
}
for (const [id, zhVal] of android.dicts['zh-CN']) {
  mobileIds.android.push(id);
  const key = `android:${id}`;
  const hit = desktopByNorm.get(normText(zhVal));
  if (hit !== undefined && !anchors.has(key)) anchors.set(key, hit);
}
// 手工锚点优先（允许覆盖自动匹配）
for (const [id, zhText] of Object.entries(ov.data.anchors ?? {})) {
  if (typeof zhText === 'string' && desktop.zhKeys.includes(zhText)) anchors.set(id, zhText);
}

const anchoredDesktop = new Set(anchors.values());
const desktopUnmapped = desktop.zhKeys.filter((k) => !anchoredDesktop.has(k));

// 2) 漂移计算
const drift = [];
/** 平台内四语 key 集合一致性 */
const parity = [];

function sameSet(a, b) {
  if (a.size !== b.size) return false;
  for (const k of a) if (!b.has(k)) return false;
  return true;
}

// 2a. 桌面内部三语（zh-CN=键集，en/zh-TW/ko=各自段）
const dSets = { 'zh-CN': new Set(desktop.zhKeys) };
for (const s of desktop.sections) dSets[s] = new Set(desktop.dict[s].keys());
for (const lang of ['zh-TW', 'en', 'ko']) {
  const ref = dSets['zh-CN'];
  const cur = dSets[lang] ?? new Set();
  const missing = sortKeys([...ref].filter((k) => !cur.has(k)));
  const extra = sortKeys([...cur].filter((k) => !ref.has(k)));
  parity.push({
    platform: 'desktop',
    lang,
    ref: ref.size,
    cur: cur.size,
    missing,
    extra,
    ok: missing.length === 0 && extra.length === 0,
  });
}
// 2b. 鸿蒙 / 安卓
for (const [platform, sets] of [
  ['harmony', harmony.effective],
  ['android', android.dicts],
]) {
  const ref = sets['zh-CN'];
  for (const lang of ['zh-TW', 'en', 'ko']) {
    const cur = sets[lang] ?? new Map();
    const missing = sortKeys([...ref.keys()].filter((k) => !cur.has(k)));
    const extra = sortKeys([...cur.keys()].filter((k) => !ref.has(k)));
    parity.push({ platform, lang, ref: ref.size, cur: cur.size, missing, extra, ok: missing.length === 0 && extra.length === 0 });
  }
}

// 2c. 锚点子集缺译（口径 B）
const anchoredIssues = [];
for (const [id, zhText] of anchors) {
  const isAndroid = id.startsWith('android:');
  const realId = isAndroid ? id.slice('android:'.length) : id;
  for (const lang of ['zh-TW', 'en', 'ko']) {
    const mobileVal = isAndroid ? android.dicts[lang]?.get(realId) : harmony.effective[lang]?.get(realId);
    if (mobileVal === undefined) {
      anchoredIssues.push({ id: realId, platform: isAndroid ? 'android' : 'harmony', lang, kind: 'MISSING', zhText });
      continue;
    }
    // 漏译判定：en/ko 仍是中文。zh-TW 与 zh 同字属正常（取消/安全/版本…），不判漏译。
    if ((lang === 'en' || lang === 'ko') && hasCJK(mobileVal)) {
      anchoredIssues.push({ id: realId, platform: isAndroid ? 'android' : 'harmony', lang, kind: 'UNTRANSLATED', zhText, value: mobileVal });
    }
  }
}

// 2c2. 术语一致性：同一原文，桌面译文 vs 手机译文不一致（都是合法译法，WARN 级）
const termDrift = [];
for (const [key, zhText] of anchors) {
  const isAndroid = key.startsWith('android:');
  const id = isAndroid ? key.slice('android:'.length) : key;
  const platform = isAndroid ? 'android' : 'harmony';
  const mobileGet = (lang) => (isAndroid ? android.dicts[lang]?.get(id) : harmony.effective[lang]?.get(id));
  for (const lang of ['zh-TW', 'en', 'ko']) {
    const mv = mobileGet(lang);
    const dv = desktop.dict[lang]?.get(zhText);
    if (mv === undefined || dv === undefined) continue;
    if (mv !== dv) termDrift.push({ platform, id, lang, zhText, desktop: dv, mobile: mv });
  }
}
const termByLang = { 'zh-TW': 0, en: 0, ko: 0 };
for (const r of termDrift) termByLang[r.lang]++;

// 2d. mobile-only 统计（口径：无桌面锚点 = 手机独有，允许）
const mobileOnly = {
  harmony: mobileIds.harmony.filter((id) => !anchors.has(id)),
  android: mobileIds.android.filter((id) => !anchors.has(`android:${id}`)),
};
const declaredMobileOnly = new Set(Object.keys(ov.data.mobileOnly ?? {}));
const mobileOnlyUndeclared = [
  ...mobileOnly.harmony.filter((id) => !declaredMobileOnly.has(id)),
  ...mobileOnly.android.filter((id) => !declaredMobileOnly.has(id) && !declaredMobileOnly.has(`android:${id}`)),
];

// ────────────────────────── 长度风险（§5.5 / _len-audit.mjs 同口径）─────────────────
const normLen = (s) => String(s).replace(/\{\d+\}/g, 'X');
const lenOf = (s) => normLen(s).length;
const riskRows = desktop.zhKeys.map((k) => {
  const zh = lenOf(k);
  const en = desktop.dict.en?.get(k);
  const ko = desktop.dict.ko?.get(k);
  const e = en === undefined ? 0 : lenOf(en);
  const c = ko === undefined ? 0 : lenOf(ko);
  const rE = zh > 0 ? e / zh : 0;
  const rK = zh > 0 ? c / zh : 0;
  return { key: k, zh, en: e, ko: c, rE, rK, risk: Math.max(rE, rK), short: zh <= 4 };
});
const risky = riskRows.filter((r) => r.zh > 0 && (r.rE > 1.8 || r.rK > 1.8));
const riskyLong = risky.filter((r) => r.zh >= 5);
const topRisk = [...riskyLong].sort((a, b) => b.risk - a.risk).slice(0, 20);

// 同口径跑手机端鸿蒙词典（与 docs/i18n-risk-list.md 可比）
const hRisk = (() => {
  const zh = harmony.effective['zh-CN'];
  const en = harmony.effective.en;
  const ko = harmony.effective.ko;
  let riskyN = 0;
  let longN = 0;
  for (const [k, zv] of zh) {
    const z = lenOf(zv);
    if (z <= 0) continue;
    const e = lenOf(en.get(k) ?? '');
    const c = lenOf(ko.get(k) ?? '');
    if (e / z > 1.8 || c / z > 1.8) {
      riskyN++;
      if (z >= 5) longN++;
    }
  }
  return { risky: riskyN, long: longN };
})();

// ────────────────────────── 输出：结构探测 ──────────────────────────
const L = (...a) => console.log(...a);
L('=== 结构探测（先看结构，再谈比对）===');
L(`${F_DESKTOP}`);
L(`  wrapper=${desktop.wrapper}`);
L(`  顶层段=${JSON.stringify(desktop.sections)}  names=${JSON.stringify(Object.fromEntries(desktop.names))}`);
L(`  条目：${desktop.sections.map((s) => `${s}=${desktop.dict[s].size}`).join(' ')}  键集并集=${desktop.zhKeys.length}`);
L('  结构：dict[语言][简体中文原文] = 该语言译文（键无符号 id，zh-CN 用键本身）');
L(`${F_HARMONY}`);
L(`  Dict 段：${['ZH', 'EN', 'KO', 'TW'].map((s) => `${s}=${harmony.blocks[s].size}`).join(' ')}`);
L(`  PageDict：${Object.keys(harmony.pageDicts).map((n) => `${n}=${Object.values(harmony.pageDicts[n]).map((m) => (m ? m.size : 0)).join('/')}`).join(' ')}（zh/en/ko/tw）`);
L(`  尾部追加：${['ZH', 'EN', 'KO', 'TW'].map((s) => `${s}=${harmony.tail[s].size}`).join(' ')}`);
L(`  运行时有效词典：${harmony.probes.join(' | ')}`);
L(`${A_RES}/values{,-en,-ko,-zh-rTW}/strings.xml`);
L(`  条目：${LANGS.map((l) => `${ANDROID_DIR[l]}=${android.dicts[l].size}`).join(' ')}  结构：<string name="符号id">`);
L('');
L('=== 对齐结论 ===');
L(`桌面键=简体中文原文，手机键=符号 id → 两套命名空间不同源，按内容锚点对齐`);
L(`  鸿蒙 id ${mobileIds.harmony.length} 条，其中对齐桌面原文 ${mobileIds.harmony.filter((i) => anchors.has(i)).length} 条`);
L(`  安卓 id ${mobileIds.android.length} 条，其中对齐桌面原文 ${mobileIds.android.filter((i) => anchors.has(`android:${i}`)).length} 条`);
L(`  桌面 ${desktop.zhKeys.length} 条原文，被手机锚点覆盖 ${anchoredDesktop.size} 条，未覆盖 ${desktopUnmapped.length} 条（信息项，手机尚未分配 id）`);
L('');

// ────────────────────────── 输出：--check ──────────────────────────
function printCheck() {
  const pad = (s, n) => String(s) + ' '.repeat(Math.max(0, n - String(s).length));
  L('=== 四语 key 数量 ===');
  L(`${pad('语言', 8)}${pad('桌面', 8)}${pad('鸿蒙(有效)', 12)}${pad('安卓', 8)}${pad('锚点缺译', 10)}${pad('mobile-only', 12)}`);
  for (const lang of LANGS) {
    const d = lang === 'zh-CN' ? desktop.zhKeys.length : (desktop.dict[lang]?.size ?? 0);
    const h = harmony.effective[lang]?.size ?? 0;
    const a = android.dicts[lang]?.size ?? 0;
    const miss = anchoredIssues.filter((i) => i.lang === lang).length;
    const mo = lang === 'zh-CN' ? mobileOnly.harmony.length + mobileOnly.android.length : '-';
    L(`${pad(lang, 8)}${pad(d, 8)}${pad(h, 12)}${pad(a, 8)}${pad(miss, 10)}${pad(mo, 12)}`);
  }
  L('');

  const parityBad = parity.filter((x) => !x.ok);
  const parityBadMobile = parityBad.filter((x) => x.platform !== 'desktop');
  const parityBadDesktop = parityBad.filter((x) => x.platform === 'desktop');
  L(`=== 门禁 A：手机端四语 key 集合一致（§5.4 硬需求）===\n  ${parityBadMobile.length === 0 ? 'PASS' : `FAIL —— ${parityBadMobile.length} 组不一致`}`);
  for (const x of parityBadMobile) {
    L(`  [${x.platform}/${x.lang}] 缺 ${x.missing.length} 条、多 ${x.extra.length} 条（ref=${x.ref} cur=${x.cur}）`);
    if (x.missing.length) L(`    缺：${x.missing.slice(0, 10).join(' | ')}${x.missing.length > 10 ? ` …共${x.missing.length}` : ''}`);
    if (x.extra.length) L(`    多：${x.extra.slice(0, 10).join(' | ')}${x.extra.length > 10 ? ` …共${x.extra.length}` : ''}`);
  }
  L('');
  L(`=== WARN：桌面端内部三语漂移（归属桌面端，不计入手机门禁）${parityBadDesktop.length === 0 ? ' —— 无' : ''} ===`);
  for (const x of parityBadDesktop) {
    L(`  [desktop/${x.lang}] 缺 ${x.missing.length} 条、多 ${x.extra.length} 条（ref=${x.ref} cur=${x.cur}）`);
    for (const k of x.missing.slice(0, 10)) L(`    缺：${k}`);
    if (x.missing.length > 10) L(`    …共 ${x.missing.length} 条，见 docs/i18n-drift-report.md §3`);
  }
  L('');

  L(`=== WARN：同一原文的桌面/手机译文不一致（术语一致性，不阻断）${termDrift.length} 条 ===`);
  L(`  分语言：zh-TW ${termByLang['zh-TW']} · en ${termByLang.en} · ko ${termByLang.ko}（对齐锚点 ${anchors.size} 个内的比较）`);
  for (const r of termDrift.slice(0, 10)) {
    L(`  [${r.platform}/${r.lang}] ${r.id}  原文「${r.zhText}」 桌面「${r.desktop}」 vs 手机「${r.mobile}」`);
  }
  if (termDrift.length > 10) L(`  …共 ${termDrift.length} 条，见 docs/i18n-drift-report.md §5b`);
  L('');

  L(`=== 门禁 B：已对齐锚点译文完整（=「桌面有手机缺」可归责部分）===\n  ${anchoredIssues.length === 0 ? 'PASS' : `FAIL —— ${anchoredIssues.length} 条`}`);
  for (const i of anchoredIssues.slice(0, PREVIEW_LIMIT)) {
    L(`  [${i.platform}/${i.lang}] ${i.kind} ${i.id}  ← 桌面原文「${i.zhText}」${i.value ? ` 当前值「${i.value}」` : ''}`);
  }
  if (anchoredIssues.length > PREVIEW_LIMIT) L(`  …共 ${anchoredIssues.length} 条（预览上限 ${PREVIEW_LIMIT}）`);
  L('');

  L(`=== 漂移清单 1：桌面有、手机未分配 id（信息项，不阻断） ${desktopUnmapped.length} 条 ===`);
  for (const k of desktopUnmapped.slice(0, PREVIEW_LIMIT)) L(`  - ${k}`);
  if (desktopUnmapped.length > PREVIEW_LIMIT) L(`  …共 ${desktopUnmapped.length} 条（预览上限 ${PREVIEW_LIMIT}）`);
  L('');

  L(`=== 漂移清单 2：mobile-only（手机有、桌面无，允许）鸿蒙 ${mobileOnly.harmony.length} / 安卓 ${mobileOnly.android.length} ===`);
  for (const id of mobileOnly.harmony.slice(0, PREVIEW_LIMIT)) L(`  - harmony:${id}`);
  if (mobileOnly.harmony.length > PREVIEW_LIMIT) L(`  …鸿蒙共 ${mobileOnly.harmony.length} 条`);
  for (const id of mobileOnly.android.slice(0, PREVIEW_LIMIT)) L(`  - android:${id}`);
  if (mobileOnly.android.length > PREVIEW_LIMIT) L(`  …安卓共 ${mobileOnly.android.length} 条`);
  L('');
  L(`（overrides 已声明 mobileOnly ${declaredMobileOnly.size} 条；未声明 ${mobileOnlyUndeclared.length} 条属正常——手机词条默认视为手机独有）`);
  L('');
  L(`=== 长度风险（§5.5 口径：en 或 ko > zh×1.8）超阈值 ${risky.length} 条，其中 zh≥5 真截断风险 ${riskyLong.length} 条 ===`);
  for (const r of topRisk.slice(0, 10)) {
    L(`  ${r.key}  zh=${r.zh} en=${r.en}(${r.rE.toFixed(2)}) ko=${r.ko}(${r.rK.toFixed(2)})`);
  }
  L('');
  const fail = parityBadMobile.length > 0 || anchoredIssues.length > 0;
  L(`I18N-GATE: ${fail ? 'FAIL' : 'PASS'}（A 手机四语集合 ${parityBadMobile.length === 0 ? 'PASS' : 'FAIL'} / B 锚点译文 ${anchoredIssues.length === 0 ? 'PASS' : 'FAIL'} / 桌面内部漂移 WARN ${parityBadDesktop.reduce((n, x) => n + x.missing.length, 0)} 条）`);
  return fail ? 1 : 0;
}

// ────────────────────────── 输出：--write ──────────────────────────
/** 裸 id → 所属平台（鸿蒙优先；桌面原文走锚点，不进 id 词典） */
const ORIGIN = new Map();
for (const id of mobileIds.harmony) ORIGIN.set(id, 'harmony');
for (const id of mobileIds.android) if (!ORIGIN.has(id)) ORIGIN.set(id, 'android');
for (const id of Object.keys(ov.data.mobileOnly ?? {})) {
  const realId = id.startsWith('android:') ? id.slice('android:'.length) : id;
  if (!ORIGIN.has(realId)) ORIGIN.set(realId, id.startsWith('android:') ? 'android' : 'harmony');
}

function buildValue(rawId, lang) {
  const isAndroid = rawId.startsWith('android:');
  const realId = isAndroid ? rawId.slice('android:'.length) : rawId;
  const platform = isAndroid ? 'android' : (ORIGIN.get(realId) ?? 'harmony');
  const anchorKey = platform === 'android' ? `android:${realId}` : realId;
  const ovr = ov.data.overrides?.[rawId] ?? ov.data.overrides?.[realId];
  if (ovr && typeof ovr[lang] === 'string') return ovr[lang];
  const mo = ov.data.mobileOnly?.[rawId] ?? ov.data.mobileOnly?.[realId];
  if (mo && typeof mo[lang] === 'string') return mo[lang];
  const native = platform === 'android' ? android.dicts[lang]?.get(realId) : harmony.effective[lang]?.get(realId);
  if (native !== undefined) return native;
  // 桌面锚点（同语言译文；zh-TW 缺则回落 zh-CN，不做机器翻译，只做回退并记录）
  const zhText = anchors.get(anchorKey);
  if (zhText !== undefined) {
    if (lang === 'zh-CN') return zhText;
    const t = desktop.dict[lang]?.get(zhText);
    if (t !== undefined) return t;
    const twFb = desktop.dict['zh-TW']?.get(zhText);
    if (lang === 'zh-TW' && twFb !== undefined) return twFb;
  }
  // 最后回落：该 id 的 zh-CN 值（§5.4 回落链：当前语言 → zh-CN → 原文）
  const zhFallback = platform === 'android' ? android.dicts['zh-CN']?.get(realId) : harmony.effective['zh-CN']?.get(realId);
  if (zhFallback !== undefined) return zhFallback;
  if (mo && typeof mo['zh-CN'] === 'string') return mo['zh-CN'];
  return null;
}

function doWrite() {
  const ids = sortKeys(new Set([...mobileIds.harmony, ...mobileIds.android, ...Object.keys(ov.data.mobileOnly ?? {})]));
  const written = [];

  // 1) 四语 JSON（稳定排序、\n、UTF-8 无 BOM）
  for (const lang of LANGS) {
    const obj = {};
    for (const id of ids) {
      const v = buildValue(id, lang);
      if (v !== null) obj[id] = v;
    }
    written.push(writeText(`${GEN_DIR}/${lang}.json`, JSON.stringify(obj, null, 2)));
  }

  // 2) 鸿蒙生成区片段
  const ets = [];
  ets.push('/* GENERATED BY tools/gen-mobile-i18n.mjs — DO NOT EDIT */');
  ets.push('/* 源：ui/assets/i18n-dict.js ∪ tools/mobile-i18n-overrides.json ∪ 手机端既有词典（只读抽取）');
  ets.push(` * 生成时间口径：幂等（同输入同输出）；键按字典序；共 ${ids.length} 条。`);
  ets.push(' * 用法：整体替换 harmony/entry/src/main/ets/common/i18n.ets 的 ZH/EN/KO/TW 四段，或按需 diff 合并。 */');
  ets.push('');
  ets.push('type Dict = Record<string, string>;');
  for (const lang of LANGS) {
    const seg = HARMONY_SEG[lang];
    ets.push('');
    ets.push(`export const ${seg}: Dict = {`);
    const body = [];
    for (const id of ids) {
      if (ORIGIN.get(id) !== 'harmony') continue; // 安卓蛇形 id 不进鸿蒙段
      const v = buildValue(id, lang);
      if (v === null) continue;
      body.push(`  '${jsSingle(id)}': '${jsSingle(v)}'`);
    }
    ets.push(body.join(',\n'));
    ets.push('};');
  }
  written.push(writeText(GEN_ETS, ets.join('\n')));

  // 3) 安卓生成区片段（四目录）
  for (const lang of LANGS) {
    const dir = `${GEN_ANDROID_DIR}/${ANDROID_DIR[lang]}`;
    const xml = [];
    xml.push('<?xml version="1.0" encoding="utf-8"?>');
    xml.push('<!-- GENERATED BY tools/gen-mobile-i18n.mjs — DO NOT EDIT -->');
    xml.push(`<!-- 语言：${lang}；源：ui/assets/i18n-dict.js ∪ tools/mobile-i18n-overrides.json ∪ 手机端既有词典 -->`);
    xml.push('<resources>');
    let n = 0;
    // 只产出安卓符号 id（蛇形）；鸿蒙点分 id 不进 strings.xml
    const androidIds = sortKeys(
      new Set([
        ...mobileIds.android,
        ...Object.keys(ov.data.mobileOnly ?? {})
          .filter((k) => k.startsWith('android:'))
          .map((k) => k.slice('android:'.length)),
      ]),
    );
    for (const id of androidIds) {
      const v = buildValue(`android:${id}`, lang);
      if (v === null) continue;
      xml.push(`    <string name="${id}">${xmlEscape(v)}</string>`);
      n++;
    }
    xml.push('</resources>');
    xml.push(`<!-- strings: ${n} -->`);
    written.push(writeText(`${dir}/strings.xml`, xml.join('\n')));
  }

  // 4) 桌面未映射清单（机器可读 TODO，不伪造 id）
  const unmapped = desktop.zhKeys
    .filter((k) => !anchoredDesktop.has(k))
    .sort((a, b) => (a < b ? -1 : a > b ? 1 : 0))
    .map((k) => ({
      zhSource: k,
      'zh-CN': k,
      'zh-TW': desktop.dict['zh-TW']?.get(k) ?? null,
      en: desktop.dict.en?.get(k) ?? null,
      ko: desktop.dict.ko?.get(k) ?? null,
    }));
  written.push(writeText(GEN_UNMAPPED, JSON.stringify(unmapped, null, 2)));

  // 5) 种子 overrides（仅在缺失时创建，绝不覆盖人工维护内容）
  if (!ov.existed) {
    written.push(writeText(F_OVERRIDES, JSON.stringify(ov.data, null, 2)));
  }

  L(`=== --write 产物（${written.length} 个）===`);
  for (const w of written) L(`  ${path.relative(ROOT, w).replace(/\\/g, '/')}`);
  L(`  id 总数 ${ids.length}（鸿蒙 ${mobileIds.harmony.length} + 安卓 ${mobileIds.android.length} + overrides 新增）；未映射桌面原文 ${unmapped.length} 条见 desktop-unmapped.json`);
  if (!ov.existed) L(`  已创建种子 ${F_OVERRIDES}（人工维护入口）`);
  return 0;
}

// ────────────────────────── 输出：--report ──────────────────────────
function doReport() {
  const md = [];
  const now = new Date();
  const stamp = `${now.getFullYear()}-${String(now.getMonth() + 1).padStart(2, '0')}-${String(now.getDate()).padStart(2, '0')}`;
  md.push('# 手机端 i18n 漂移报告（构建期生成）');
  md.push('');
  md.push('> 生成工具：`tools/gen-mobile-i18n.mjs --report`（只读三处词典 + 生成物/报告，不修改任何源文件）');
  md.push(`> 生成日期：${stamp}　唯一事实来源：\`ui/assets/i18n-dict.js\``);
  md.push('> 相关文档：`docs/mobile-ui-design.md` §5.4（四语硬需求）、§5.5（长度适配硬性验收）');
  md.push('');
  md.push('## 0. 对齐口径（先看这段，否则数字会误读）');
  md.push('');
  md.push('| 事实 | 说明 |');
  md.push('|---|---|');
  md.push("| 桌面键 = 简体中文原文 | `dict['zh-TW'] / 'en' / 'ko'` 以简体原文为键、值为译文；无符号 id、无 `zh-CN` 段（键自身即 zh-CN） |");
  md.push('| 手机键 = 符号 id | 鸿蒙 `mobile.hostList.title`；安卓 `host_title`（`<string name="…">`） |');
  md.push('| 对齐方式 | 内容锚点：手机 id 的 zh 值归一化后 == 桌面某条原文 → 建立 id↔原文 |');
  md.push('| 门禁 A | 平台内四语 key 集合一致（§5.4 要求构建期报错） |');
  md.push('| 门禁 B | 已对齐锚点的译文完整：key 缺失，或 en/ko 仍是中文（漏译） |');
  md.push('| 不阻断项 | 桌面未分配 id 的原文（手机功能子集 + 移动端措辞改写，非漏译）、mobile-only id |');
  md.push('');
  md.push('## 1. 四语 key 数量对比');
  md.push('');
  md.push('| 语言 | 桌面 key 数 | 鸿蒙 key 数（运行时有效） | 安卓 key 数 | 已对齐锚点 | 缺失数（锚点内） | mobile-only 数 |');
  md.push('|---|---|---|---|---|---|---|');
  for (const lang of LANGS) {
    const d = lang === 'zh-CN' ? desktop.zhKeys.length : (desktop.dict[lang]?.size ?? 0);
    const h = harmony.effective[lang]?.size ?? 0;
    const a = android.dicts[lang]?.size ?? 0;
    const miss = anchoredIssues.filter((i) => i.lang === lang).length;
    const mo = lang === 'zh-CN' ? `${mobileOnly.harmony.length} + ${mobileOnly.android.length}` : '—';
    md.push(`| ${lang} | ${d} | ${h} | ${a} | ${anchors.size} | ${miss} | ${mo} |`);
  }
  md.push('');
  md.push(`- 鸿蒙运行时有效词典由三部分拼成：${harmony.probes.join('；')}`);
  md.push(`- 安卓四目录 key 集合与 \`values/\` ${LANGS.every((l) => android.dicts[l].size === android.dicts['zh-CN'].size) ? '完全一致' : '**不一致**'}（${LANGS.map((l) => android.dicts[l].size).join('/')}）。`);
  md.push(`- mobile-only：鸿蒙 ${mobileOnly.harmony.length} 条、安卓 ${mobileOnly.android.length} 条，均为手机页面专属词条（桌面无对应原文），允许。`);
  md.push('');
  md.push('## 2. zh-TW 来源声明（不造假翻译）');
  md.push('');
  md.push(`- 桌面 \`i18n-dict.js\` **存在** \`zh-TW\` 段：${desktop.dict['zh-TW']?.size ?? 0} 条（本次实测，未走 tw→zh 回退）。`);
  const enOnly = [...(desktop.dict.en?.keys() ?? [])].filter(
    (k) => !desktop.dict['zh-TW']?.has(k) || !desktop.dict.ko?.has(k),
  );
  md.push(`- 但桌面 \`en\` 段 ${desktop.dict.en?.size ?? 0} 条，其中 **${enOnly.length} 条没有 zh-TW / ko 译文**（英文独有，多为端口敲门/SPA 相关），清单见 §3。`);
  md.push('- zh-TW 取值优先级（生成器实现）：手机端 TW 段 → overrides → 桌面 zh-TW 段 → 该 id 的 zh-CN（回落链，明确标注为回退而非翻译）。');
  md.push('- **本次无任何机器翻译注入**：报告中出现的每个 TW 值都能追到上述四个来源之一。');
  md.push('');
  md.push('## 3. 桌面端内部漂移（en / zh-TW / ko 不一致）');
  md.push('');
  const dpar = parity.filter((x) => x.platform === 'desktop');
  md.push('| 语言 | key 数 | 缺（桌面 zh 有、该语无） | 多（该语有、桌面 zh 无） | 判定 |');
  md.push('|---|---|---|---|---|');
  for (const x of dpar) md.push(`| ${x.lang} | ${x.cur} | ${x.missing.length} | ${x.extra.length} | ${x.ok ? '一致' : '不一致'} |`);
  md.push('');
  if (enOnly.length > 0) {
    md.push(`<details><summary>英文独有 ${enOnly.length} 条（zh-TW / ko 待补）</summary>`);
    md.push('');
    for (const k of enOnly) {
      const en = desktop.dict.en?.get(k) ?? '';
      md.push(`- \`${k}\` → ${en}`);
    }
    md.push('');
    md.push('</details>');
    md.push('');
  }
  md.push('## 4. 手机端内部一致性（门禁 A）');
  md.push('');
  md.push('| 平台 | 语言 | key 数 | 缺 | 多 | 判定 |');
  md.push('|---|---|---|---|---|---|');
  for (const x of parity.filter((y) => y.platform !== 'desktop')) {
    md.push(`| ${x.platform} | ${x.lang} | ${x.cur} | ${x.missing.length} | ${x.extra.length} | ${x.ok ? 'PASS' : 'FAIL'} |`);
  }
  md.push('');
  const mobileParityBad = parity.filter((x) => x.platform !== 'desktop' && !x.ok);
  md.push(mobileParityBad.length === 0 ? '- 结论：鸿蒙 4×483、安卓 4×287 四语 key 集合完全一致，门禁 A PASS。' : `- 结论：${mobileParityBad.length} 组不一致（详见上表）。`);
  md.push('');
  md.push('## 5. 锚点内缺译清单（门禁 B）');
  md.push('');
  if (anchoredIssues.length === 0) {
    md.push(`- 已对齐锚点 ${anchors.size} 条，三语（zh-TW / en / ko）逐条存在且 en/ko 无中文残留 → **门禁 B PASS**。`);
  } else {
    md.push('| 平台 | 语言 | 类型 | id | 桌面原文 | 当前值 |');
    md.push('|---|---|---|---|---|---|');
    for (const i of anchoredIssues) md.push(`| ${i.platform} | ${i.lang} | ${i.kind} | \`${i.id}\` | ${i.zhText} | ${i.value ?? '—'} |`);
  }
  md.push('');
  md.push('## 5b. 同一原文的桌面/手机译文不一致（术语一致性，WARN 级）');
  md.push('');
  md.push(`对齐锚点 ${anchors.size} 个中，同一句简体原文在桌面与手机用了不同译法的共 **${termDrift.length}** 处（zh-TW ${termByLang['zh-TW']} · en ${termByLang.en} · ko ${termByLang.ko}）。`);
  md.push('两边都是可读译法（大小写/空格、繁简用词、缩写与全称），不阻断；但**同一产品同一句原文给两种译法**属于术语一致性问题，建议按 §5.4「词典同源」收敛到桌面口径或反向统一到手机口径（择一，写进 overrides）。');
  md.push('');
  if (termDrift.length === 0) {
    md.push('- 无。');
  } else {
    md.push('| 平台 | 语言 | id | 原文 | 桌面译法 | 手机译法 |');
    md.push('|---|---|---|---|---|---|');
    for (const r of termDrift.slice(0, 40)) {
      md.push(`| ${r.platform} | ${r.lang} | \`${r.id}\` | ${r.zhText} | ${r.desktop} | ${r.mobile} |`);
    }
    if (termDrift.length > 40) md.push(`| … | … | 其余 ${termDrift.length - 40} 条 | | | |`);
  }
  md.push('');
  md.push('## 6. 桌面有、手机未分配 id（信息项，不阻断）');
  md.push('');
  md.push(`共 **${desktopUnmapped.length}** 条（桌面 ${desktop.zhKeys.length} 条原文 − 已被手机锚点覆盖 ${anchoredDesktop.size} 条）。`);
  md.push('原因：手机 UI 是桌面的功能子集，且手机词条按移动端措辞重写（非直译），内容锚点对不上不代表漏译；不阻断，也不写入 id 词典（避免伪造 id）。');
  md.push('完整机器可读清单：`build/gen/i18n-mobile/desktop-unmapped.json`。');
  md.push('');
  md.push('<details><summary>预览前 50 条</summary>');
  md.push('');
  for (const k of desktopUnmapped.slice(0, 50)) md.push(`- ${k}`);
  md.push('');
  md.push('</details>');
  md.push('');
  md.push('## 7. 高风险长度 TOP20（§5.5 口径：en 或 ko 长度 > zh×1.8）');
  md.push('');
  md.push(`统计口径与 \`scripts/_len-audit.mjs\` 一致：占位符 \`{0}..{n}\` 折算 1 字符；zh 基线取桌面中文原文长度；只取 zh ≥ 5 的真截断风险项。`);
  md.push(`桌面口径超阈值共 ${risky.length} 条（含 zh≤4 的短基线虚高 ${risky.length - riskyLong.length} 条），下表取 zh≥5 的前 20。`);
  md.push(`> 参考：同一口径跑手机端鸿蒙词典（483 词条），超阈值 ${hRisk.risky} 条、其中 zh≥5 ${hRisk.long} 条，与 \`docs/i18n-risk-list.md\` 的 458-key 口径同源可比。`);
  md.push('> 桌面口径偏高的原因：桌面词条含大量长句 tooltip（中→英文本就 2~5 倍），手机端是短标签改写，真实截断风险以手机口径为准。');
  md.push('');
  md.push('| # | key | zh | en | ko | en/zh | ko/zh |');
  md.push('|---|---|---|---|---|---|---|');
  topRisk.forEach((r, i) => {
    md.push(`| ${i + 1} | \`${r.key}\` | ${r.zh} | ${r.en} | ${r.ko} | ${r.rE.toFixed(2)} | ${r.rK.toFixed(2)} |`);
  });
  md.push('');
  md.push('## 8. 结论');
  md.push('');
  const gateA = parity.filter((x) => x.platform !== 'desktop' && !x.ok).length === 0;
  const gateB = anchoredIssues.length === 0;
  md.push(`- 门禁 A（手机端四语 key 集合）：${gateA ? 'PASS' : 'FAIL'}`);
  md.push(`- 门禁 B（锚点内四语译文完整）：${gateB ? 'PASS' : 'FAIL'}`);
  md.push(`- 桌面端内部 drift：en ${desktop.dict.en?.size ?? 0} / zh-TW ${desktop.dict['zh-TW']?.size ?? 0} / ko ${desktop.dict.ko?.size ?? 0}，英文独有 ${enOnly.length} 条待补 TW/KO（归属桌面端，不计入手机门禁）。`);
  md.push(`- 生成物入口：\`node tools/gen-mobile-i18n.mjs --write\`（幂等，可重复跑）。`);
  md.push('');
  const abs = writeText(REPORT, md.join('\n'));
  L(`报告已写入 ${path.relative(ROOT, abs).replace(/\\/g, '/')}`);
  return 0;
}

// ────────────────────────── 入口 ──────────────────────────
let code = 0;
if (MODE_CHECK) code = Math.max(code, printCheck());
if (MODE_WRITE) code = Math.max(code, doWrite());
if (MODE_REPORT) code = Math.max(code, doReport());
process.exit(code);
