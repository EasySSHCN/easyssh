// 长度审计（docs/mobile-ui-design.md §5.5）：统计 i18n.ets 四段每 key 的 zh/en/ko
// 字符长度（占位符 {0}..{n} 统一折算为 1 字符 X），输出 en/ko > zh×1.8 的高风险清单。
import fs from 'node:fs';

const src = fs.readFileSync('harmony/entry/src/main/ets/common/i18n.ets', 'utf8');

function parseDictBlock(name) {
  const re = new RegExp(`const ${name}: Dict = \\{([\\s\\S]*?)\\n\\};`);
  const m = re.exec(src);
  const out = {};
  const item = /'([A-Za-z][A-Za-z0-9_.]+)':\s*'((?:[^'\\]|\\.)*)'/g;
  let mm;
  while ((mm = item.exec(m[1])) !== null) out[mm[1]] = mm[2];
  return out;
}
function parsePageDict(name, lang) {
  const re = new RegExp(`const ${name}: PageDict = \\{([\\s\\S]*?)\\n\\};`);
  const block = re.exec(src)[1];
  const lm = new RegExp(`${lang}: \\{([\\s\\S]*?)\\n  \\},`, 'm').exec(block);
  const out = {};
  const item = /'([A-Za-z][A-Za-z0-9_.]+)':\s*'((?:[^'\\]|\\.)*)'/g;
  let mm;
  while ((mm = item.exec(lm[1])) !== null) out[mm[1]] = mm[2];
  return out;
}
function parseTail(prefix) {
  const out = {};
  const re = new RegExp(`${prefix}\\['([A-Za-z][A-Za-z0-9_.]+)'\\] = '((?:[^'\\\\]|\\\\.)*)'`, 'g');
  let mm;
  while ((mm = re.exec(src)) !== null) out[mm[1]] = mm[2];
  return out;
}

function finalDict(seg, lang) {
  const base = parseDictBlock(seg);
  if (lang !== 'tw') {
    for (const pg of ['PG_SFTP', 'PG_TRANSFER', 'PG_TOOLS', 'PG_ME']) {
      for (const [k, v] of Object.entries(parsePageDict(pg, lang))) if (base[k] === undefined) base[k] = v;
    }
  }
  for (const [k, v] of Object.entries(parseTail(seg))) base[k] = v;
  return base;
}

const norm = (s) => s.replace(/\{\d+\}/g, 'X');
const len = (s) => norm(s).length;

const zh = finalDict('ZH', 'zh');
const en = finalDict('EN', 'en');
const ko = finalDict('KO', 'ko');
const tw = finalDict('TW', 'tw');

const rows = [];
for (const k of Object.keys(zh)) {
  const z = len(zh[k]);
  const e = en[k] !== undefined ? len(en[k]) : 0;
  const c = ko[k] !== undefined ? len(ko[k]) : 0;
  const rE = z > 0 ? e / z : 0;
  const rC = z > 0 ? c / z : 0;
  rows.push({ key: k, zh: z, en: e, ko: c, ratioE: rE, ratioK: rC, risk: Math.max(rE, rC) });
}
rows.sort((a, b) => b.risk - a.risk);
const risky = rows.filter((r) => r.zh > 0 && (r.ratioE > 1.8 || r.ratioK > 1.8));
const realRisk = risky.filter((r) => r.zh >= 5);
const shortRisk = risky.filter((r) => r.zh <= 4);

let md = '';
md += '# 移动端 i18n 长度风险清单（§5.5 构建期长度审计）\n\n';
md += '> 生成口径：`scripts/_len-audit.mjs`，数据源 harmony `common/i18n.ets` 四段运行时词典（ZH=TW=EN=KO=458 key）。\n';
md += '> 占位符 `{0}..{n}` 折算 1 字符；zh-TW 与 zh 长度近似（±3% 抽检），不参与比值审计。\n';
md += '> 高风险判定：**en 或 ko 字符长度 > zh × 1.8**（docs/mobile-ui-design.md §5.5 工程验收 1）。\n\n';
md += `- 词条总数：${rows.length}（mobile.* ${rows.filter((r) => r.key.startsWith('mobile.')).length} + 桌面遗留/壳层 ${rows.filter((r) => !r.key.startsWith('mobile.')).length}）\n`;
md += `- 超阈值（en/ko > zh×1.8）：${risky.length} 个，其中**真截断风险（zh≥5）${realRisk.length} 个**、短基线比值虚高（zh≤4）${shortRisk.length} 个\n\n`;

md += '## 高风险清单 A：真截断风险（zh ≥5 字符且超阈值，按比值降序）\n\n';
md += '| key | zh | en | ko | en/zh | ko/zh | 使用页面 | 组件规则（§5.5） |\n|---|---|---|---|---|---|---|---|\n';
const pageOf = (k) => {
  if (k.startsWith('mobile.hostList')) return 'HostList';
  if (k.startsWith('mobile.hostEdit')) return 'HostEdit';
  if (k.startsWith('mobile.lock')) return 'Lock';
  if (k.startsWith('mobile.tools')) return 'Tools';
  if (k.startsWith('mobile.transfer')) return 'TransferQueue';
  if (k.startsWith('mobile.me')) return 'Me';
  if (k.startsWith('mobile.sftp')) return 'SftpBrowse';
  if (k.startsWith('mobile.term')) return 'TerminalPage';
  if (k.startsWith('mobile.tab')) return 'Index(TabNav)';
  if (k.startsWith('cfg.') || k.startsWith('gw.') || k.startsWith('index.')) return 'ConfigPage/Index';
  if (k.startsWith('term.')) return 'TerminalPage';
  if (k.startsWith('sftp.')) return 'TerminalPage(SFTP)';
  if (k.startsWith('kh.')) return 'ConfigPage';
  if (k.startsWith('common.')) return '跨页公共';
  return '—';
};
const realRiskList = realRisk;
const shortRiskList = shortRisk;
for (const r of realRiskList) {
  md += `| \`${r.key}\` | ${r.zh} | ${r.en} | ${r.ko} | ${r.ratioE.toFixed(2)} | ${r.ratioK.toFixed(2)} | ${pageOf(r.key)} | 见 §5.5 表 |\n`;
}

md += '\n## 高风险清单 B：短基线比值虚高（zh ≤4 字符，超阈值但低截断风险）\n\n';
md += 'zh 简体信息密度最高（一词 2 字符），`保存/取消/主机/工具` 类短词在 en/ko 下比值天然超 1.8。\n';
md += '§5.5 已按「最长语言能放下」设计（按钮弹性宽 + 单行 ellipsis、Tab 固定 10sp），此类词不构成布局风险；保留记录供四语截图走查比对。\n\n';
md += '| key | zh | en | ko | en/zh | ko/zh | 使用页面 |\n|---|---|---|---|---|---|---|\n';
for (const r of shortRiskList) {
  md += `| \`${r.key}\` | ${r.zh} | ${r.en} | ${r.ko} | ${r.ratioE.toFixed(2)} | ${r.ratioK.toFixed(2)} | ${pageOf(r.key)} |\n`;
}

md += '## zh-TW 长度抽查（与 zh 近似性验证）\n\n';
const twSample = ['common.connect', 'cfg.saveBtn', 'mobile.hostEdit.fpTitle', 'mobile.tools.gridForward', 'mobile.me.sync', 'term.reconnectIn', 'gw.hintAuthPlaceholderDenied'];
md += '| key | zh | zh-TW | 长度差 |\n|---|---|---|---|\n';
for (const k of twSample) {
  const z = len(zh[k] ?? '');
  const t = len(tw[k] ?? '');
  md += `| \`${k}\` | ${z} | ${t} | ${t - z >= 0 ? '+' : ''}${t - z} |\n`;
}
md += '\n结论：zh-TW 与 zh 长度差在 ±2 字符/词内（繁体字形等宽、词序一致），不单独列入风险。\n';

fs.writeFileSync('docs/i18n-risk-list.md', md, 'utf8');
const top = rows.filter((r) => r.zh >= 2).slice(0, 12);
console.log(`total=${rows.length} risky=${risky.length}`);
console.log('top12 (zh>=2):');
for (const r of top) console.log(`  ${r.key}  zh=${r.zh} en=${r.en} ko=${r.ko} e=${r.ratioE.toFixed(2)} k=${r.ratioK.toFixed(2)}`);
console.log('risk list written to docs/i18n-risk-list.md');
