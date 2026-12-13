// 语言路由冒烟测试：从 i18n.ets 源码提取 normalizeLang 真身（去类型注解后执行），
// 断言四语路由：zh-CN→zh、zh-TW/HK/MO/Hant→tw、en/ko 直达、未知→en、大小写宽容。
import fs from 'node:fs';

const src = fs.readFileSync('harmony/entry/src/main/ets/common/i18n.ets', 'utf8');
const m = /function normalizeLang\(code: string\): Lang \{([\s\S]*?)\n\}/.exec(src);
if (!m) throw new Error('normalizeLang not found');
const body = m[0]
  .replace(/function normalizeLang\(code: string\): Lang \{/, 'function normalizeLang(code) {')
  .replace(/\bLang\b/g, 'string');
const normalizeLang = new Function(`${body}; return normalizeLang;`)();

const cases = [
  ['zh-CN', 'zh'], ['zh', 'zh'], ['zh-Hans-CN', 'zh'], ['zh_SG', 'zh'],
  ['zh-TW', 'tw'], ['zh-HK', 'tw'], ['zh-MO', 'tw'], ['zh-Hant-TW', 'tw'], ['zh_Hant', 'tw'],
  ['en', 'en'], ['en-US', 'en'], ['ko', 'ko'], ['ko-KR', 'ko'],
  ['ja', 'en'], ['fr', 'en'], ['ZH-TW', 'tw'],
];
let fail = 0;
for (const [input, want] of cases) {
  const got = normalizeLang(input);
  const ok = got === want;
  if (!ok) fail++;
  console.log(`${ok ? 'PASS' : 'FAIL'} normalizeLang('${input}') = '${got}' (want '${want}')`);
}
// TW 段语义抽查：Me 页 zh-TW 选中后 t() 真出繁体（TW['mobile.tab.hosts'] === '主機'）
const tw = /const TW: Dict = \{([\s\S]*?)\n\};/.exec(src)[1];
const grab = (k) => { const r = new RegExp(`'${k.replace(/\./g, '\\.')}': '([^']*)'`).exec(tw); return r ? r[1] : null; };
const sem = [
  ['mobile.tab.hosts', '主機'], ['common.connect', '連線'], ['cfg.saveBtn', '儲存並進入終端'],
  ['mobile.sftp.actMkdir', '新增資料夾'], ['mobile.me.appLock', '啟動鎖（生物辨識/PIN）'],
];
for (const [k, want] of sem) {
  const got = grab(k);
  const ok = got === want;
  if (!ok) fail++;
  console.log(`${ok ? 'PASS' : 'FAIL'} TW['${k}'] = '${got}'`);
}
console.log(fail === 0 ? 'RESULT: ALL GREEN' : `RESULT: FAIL (${fail})`);
process.exit(fail === 0 ? 0 : 1);
