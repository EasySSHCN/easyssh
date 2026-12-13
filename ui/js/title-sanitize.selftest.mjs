/* ============================================================
 * title-sanitize.selftest.mjs — §3.3⑤ OSC 标题注入防护 自测
 *
 * 运行：node ui/js/title-sanitize.selftest.mjs
 * 期望：SELFTEST=PASS n=<断言条数>   且 exit=0
 *
 * 说明：ui/package.json 声明 "type":"module"，故可直接 import 同目录的
 * title-sanitize.js（纯函数、无 DOM 依赖），无需打包器、不启动被测 exe。
 * ============================================================ */
import { sanitizeTitle, TITLE_MAX_CODEPOINTS, TITLE_FALLBACK } from './title-sanitize.js';

let n = 0;
const fails = [];

/** 断言相等（逐字符比较，失败时打印可读差异） */
function eq(name, actual, expected) {
  n += 1;
  if (actual !== expected) {
    fails.push(`${name}: 期望 ${JSON.stringify(expected)} 实得 ${JSON.stringify(actual)}`);
  }
}

/** 断言为真 */
function ok(name, cond, detail) {
  n += 1;
  if (!cond) fails.push(`${name}: ${detail || '断言为假'}`);
}

/** 是否存在孤立代理项（U+D800–U+DFFF 且未成对） */
function hasLoneSurrogate(s) {
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    if (c >= 0xd800 && c <= 0xdbff) {
      const next = s.charCodeAt(i + 1);
      if (!(next >= 0xdc00 && next <= 0xdfff)) return true; // 高代理后无低代理
      i += 1; // 成对，跳过低代理
    } else if (c >= 0xdc00 && c <= 0xdfff) {
      return true; // 孤立低代理
    }
  }
  return false;
}

/** 码点计数（按 Unicode 码点，不是 UTF-16 code unit） */
function cpCount(s) {
  let c = 0;
  for (const _ of s) c += 1;
  return c;
}

const EMOJI = '\u{1F600}'; // 😀 单个码点 = 2 个 UTF-16 code unit

/* ---------- ① 换行/回车不得进入标题 ---------- */
eq('①a \\r\\n 被剔除', sanitizeTitle('root@host\r\n:~#'), 'root@host:~#');
eq('①b 单独 \\r 被剔除', sanitizeTitle('a\rb'), 'ab');
eq('①c 单独 \\n 被剔除', sanitizeTitle('a\nb'), 'ab');
eq('①d 换行伪造提示行被压平', sanitizeTitle('正常标题\nroot@prod:~# rm -rf /'), '正常标题root@prod:~# rm -rf /');
ok('①e 结果中不含 \\r/\\n', !/[\r\n]/.test(sanitizeTitle('x\r\ny\nz')), '仍含换行');

/* ---------- ② ESC / OSC 序列控制字符被剔除 ---------- */
eq('②a ESC(\\x1b) 被剔除', sanitizeTitle('a\x1bb'), 'ab');
eq('②b OSC 0 序列残留文本已无控制符', sanitizeTitle('\x1b]0;title\x07'), ']0;title');
eq('②c OSC 2 序列残留文本已无控制符', sanitizeTitle('\x1b]2;x\x07'), ']2;x');
eq('②d C1(\\u009b) CSI 被剔除', sanitizeTitle('\u009b31mred'), '31mred');
ok('②e 结果中不含 C0/C1/DEL',
  !/[\u0000-\u001f\u007f-\u009f]/.test(sanitizeTitle('\x00\x01\x07\x1b\u0085\u009b\x7fz')),
  '仍含 C0/C1 控制字符');

/* ---------- ③ 201 个 emoji 截断到 200 码点，且不切半个 ---------- */
const emoji201 = EMOJI.repeat(201);
const cut = sanitizeTitle(emoji201);
eq('③a 码点数截断到 200', cpCount(cut), TITLE_MAX_CODEPOINTS);
ok('③b 无孤立代理项（未切半个 emoji）', !hasLoneSurrogate(cut), '出现孤立代理项');
ok('③c 每个码点都是完整 emoji', Array.from(cut).every((c) => c === EMOJI), '含非 emoji 残片');
eq('③d UTF-16 长度 = 200×2', cut.length, TITLE_MAX_CODEPOINTS * 2);
ok('③e 200 码点边界不截断', cpCount(sanitizeTitle(EMOJI.repeat(200))) === 200, '200 码点被误截');
ok('③f 中英混排按码点截断', cpCount(sanitizeTitle(('中' + EMOJI).repeat(150))) === 200, '混排截断错误');

/* ---------- ④ 纯控制字符 → 兜底 ---------- */
eq('④a 纯 C0 → 默认兜底', sanitizeTitle('\x00\x01\x1b\r\n\x07'), TITLE_FALLBACK);
eq('④b 纯 C1 → 默认兜底', sanitizeTitle('\u0080\u009b\u009f'), TITLE_FALLBACK);
eq('④c 纯空白 → 默认兜底', sanitizeTitle('   \t\r\n  '), TITLE_FALLBACK);
eq('④d 空串 → 默认兜底', sanitizeTitle(''), TITLE_FALLBACK);
eq('④e null → 默认兜底', sanitizeTitle(null), TITLE_FALLBACK);
eq('④f undefined → 默认兜底', sanitizeTitle(undefined), TITLE_FALLBACK);
eq('④g 自定义兜底生效', sanitizeTitle('\x00\x1b', '兜底标题'), '兜底标题');
eq('④h 兜底自身也被净化', sanitizeTitle('', 'bad\x1btitle'), 'badtitle');
eq('④i 兜底也为空时回落 EasySSH', sanitizeTitle('', '\x00\r\n'), TITLE_FALLBACK);

/* ---------- ⑤ 正常中文标题原样保留 ---------- */
eq('⑤a 中文标题原样', sanitizeTitle('生产环境-数据库主库'), '生产环境-数据库主库');
eq('⑤b 中文+ASCII 原样', sanitizeTitle('root@db-01:~# 已连接'), 'root@db-01:~# 已连接');
eq('⑤c 首尾空白被 trim', sanitizeTitle('  管理节点  '), '管理节点');
eq('⑤d 中间空白保留', sanitizeTitle('a b\tc'.replace('\t', ' ')), 'a b c');

/* ---------- ⑥ 其余边界 ---------- */
eq('⑥a U+2028 行分隔符被剔除', sanitizeTitle('a\u2028b'), 'ab');
eq('⑥b U+2029 段分隔符被剔除', sanitizeTitle('a\u2029b'), 'ab');
eq('⑥c 孤立高代理项被剔除', sanitizeTitle('\ud800abc'), 'abc');
eq('⑥d 孤立低代理项被剔除', sanitizeTitle('abc\udfff'), 'abc');
ok('⑥e 成对代理项（emoji）完整保留', sanitizeTitle('hi' + EMOJI) === 'hi' + EMOJI, 'emoji 被破坏');
/* 净化 ≠ HTML 转义：这里原样保留，XSS 防线是「写入用 textContent / 属性赋值」而非 innerHTML */
eq('⑥f HTML 片段原样保留（由 textContent 承担转义）', sanitizeTitle('<img src=x onerror=alert(1)>'), '<img src=x onerror=alert(1)>');
ok('⑥g 纯函数：不修改入参', (() => { const s = ' a\x1b '; sanitizeTitle(s); return s === ' a\x1b '; })(), '入参被改写');
ok('⑥h 幂等：二次净化结果不变', (() => { const once = sanitizeTitle('\x1b]0; x \r\n' + EMOJI.repeat(210)); return sanitizeTitle(once) === once; })(), '非幂等');
eq('⑥i 数字入参被字符串化', sanitizeTitle(12345), '12345');

/* ---------- 汇总 ---------- */
if (fails.length === 0) {
  process.stdout.write(`SELFTEST=PASS n=${n}\n`);
  process.exit(0);
}
process.stdout.write(`SELFTEST=FAIL n=${n} fail=${fails.length}\n`);
for (const f of fails) process.stdout.write('  - ' + f + '\n');
process.exit(1);
