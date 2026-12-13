# -*- coding: utf-8 -*-
"""扫描 harmony/entry/src/main/ets 下所有 @Builder：
1) 列出每个 @Builder 的签名（参数名: 类型）；
2) 对每个调用点 this.builder(...) 取平衡括号实参，按顶层逗号切分；
3) 标记「实参表达式里读了 this.<成员>」的位置（= 可能是按值传状态），
   并区分是否命中本文件已声明的状态装饰器成员（@State/@Prop/@Link/@Provide/@ObjectLink）。
仅静态文本分析，不编译、不执行。
"""
import os
import re
import sys

ROOT = os.path.join('harmony', 'entry', 'src', 'main', 'ets')

STATE_RE = re.compile(r'@(State|Prop|Link|Provide|Consume|ObjectLink|StorageLink|StorageProp|Local|Param|Once)\b')
BUILDER_RE = re.compile(r'^\s*@Builder\s*$')


def strip_comments(text):
    out = []
    i = 0
    n = len(text)
    mode = None  # None | 'line' | 'block' | 'str' | 'tpl'
    while i < n:
        c = text[i]
        nx = text[i + 1] if i + 1 < n else ''
        if mode is None:
            if c == '/' and nx == '/':
                mode = 'line'
                out.append('  ')
                i += 2
                continue
            if c == '/' and nx == '*':
                mode = 'block'
                out.append('  ')
                i += 2
                continue
            if c in '"\'':
                mode = c
                out.append(c)
                i += 1
                continue
            out.append(c)
            i += 1
            continue
        if mode == 'line':
            if c == '\n':
                mode = None
                out.append('\n')
            else:
                out.append(' ')
            i += 1
            continue
        if mode == 'block':
            if c == '*' and nx == '/':
                mode = None
                out.append('  ')
                i += 2
                continue
            out.append('\n' if c == '\n' else ' ')
            i += 1
            continue
        # 字符串内：原样保留，允许转义
        if c == '\\':
            out.append(text[i:i + 2])
            i += 2
            continue
        if c == mode:
            mode = None
        out.append(c)
        i += 1
    return ''.join(out)


def find_balance(text, start):
    """从 start（指向 '(' 之后）找到与之配对的 ')'，返回其下标。"""
    depth = 1
    i = start
    n = len(text)
    while i < n:
        c = text[i]
        if c in '"\'`':
            q = c
            i += 1
            while i < n:
                if text[i] == '\\':
                    i += 2
                    continue
                if text[i] == q:
                    break
                i += 1
            i += 1
            continue
        if c == '(':
            depth += 1
        elif c == ')':
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def split_args(s):
    args = []
    depth = 0
    cur = []
    i = 0
    n = len(s)
    while i < n:
        c = s[i]
        if c in '"\'`':
            q = c
            cur.append(c)
            i += 1
            while i < n:
                cur.append(s[i])
                if s[i] == '\\':
                    if i + 1 < n:
                        cur.append(s[i + 1])
                        i += 2
                        continue
                if s[i] == q:
                    i += 1
                    break
                i += 1
            continue
        if c in '([{':
            depth += 1
        elif c in ')]}':
            depth -= 1
        if c == ',' and depth == 0:
            args.append(''.join(cur).strip())
            cur = []
            i += 1
            continue
        cur.append(c)
        i += 1
    tail = ''.join(cur).strip()
    if tail:
        args.append(tail)
    return args


def line_of(text, idx):
    return text.count('\n', 0, idx) + 1


def state_members(clean):
    names = set()
    for m in STATE_RE.finditer(clean):
        rest = clean[m.end():m.end() + 200]
        mm = re.match(r'\s*(?:[\w\[\]<>|, ]*?\s+)?(\w+)\s*[:=]', rest, re.S)
        if mm:
            names.add(mm.group(1))
    return names


def main():
    findings = []
    sig_table = []
    for dirpath, _dirs, files in os.walk(ROOT):
        for fn in sorted(files):
            if not fn.endswith('.ets'):
                continue
            path = os.path.join(dirpath, fn)
            with open(path, encoding='utf-8') as fh:
                raw = fh.read()
            clean = strip_comments(raw)
            states = state_members(clean)
            builders = {}
            lines = clean.split('\n')
            for i, ln in enumerate(lines):
                if BUILDER_RE.match(ln):
                    for j in range(i + 1, min(i + 6, len(lines))):
                        # 支持函数型参数（cb: (v: string) => void）——按括号平衡取参数表
                        m = re.match(r'\s*(\w+)\s*\(', lines[j])
                        if not m:
                            continue
                        open_idx = clean_line_open = None
                        # 在 clean 全文里定位该行 '(' 的位置
                        line_start = sum(len(x) + 1 for x in lines[:j])
                        open_idx = clean.find('(', line_start + m.start(1))
                        if open_idx < 0:
                            continue
                        close_idx = find_balance(clean, open_idx + 1)
                        if close_idx < 0:
                            continue
                        after = clean[close_idx + 1:close_idx + 4]
                        if not after.lstrip().startswith('{'):
                            continue
                        params = []
                        pc = clean[open_idx + 1:close_idx].strip()
                        if pc:
                            for p in split_args(pc):
                                pm = re.match(r'\s*(\w+)\s*:\s*(.+)$', p, re.S)
                                if pm:
                                    params.append((pm.group(1), pm.group(2).strip()))
                                else:
                                    params.append((p.strip(), ''))
                        builders[m.group(1)] = (params, line_of(clean, line_start))
                        sig_table.append((fn, builders[m.group(1)][1], m.group(1), ' '.join(pc.split())))
                        break
            for name, (params, defline) in builders.items():
                for m in re.finditer(r'this\.' + re.escape(name) + r'\s*\(', clean):
                    open_idx = clean.index('(', m.start())
                    close_idx = find_balance(clean, open_idx + 1)
                    if close_idx < 0:
                        continue
                    args = split_args(clean[open_idx + 1:close_idx])
                    for ai, arg in enumerate(args):
                        if 'this.' not in arg:
                            continue
                        pname, ptype = params[ai] if ai < len(params) else ('?', '?')
                        if '=>' in ptype:
                            continue  # 回调形参按规则允许传状态读写闭包
                        hits = sorted(set(re.findall(r'this\.(\w+)', arg)))
                        st = [h for h in hits if h in states]
                        findings.append({
                            'file': fn,
                            'builder': name,
                            'call_line': line_of(clean, m.start()),
                            'def_line': defline,
                            'idx': ai,
                            'param': (pname, ptype),
                            'arg': ' '.join(arg.split())[:120],
                            'state_members': st,
                            'members': hits,
                        })
    print('== @Builder 签名表（%d 个）==' % len(sig_table))
    for fn, ln, name, pc in sorted(sig_table):
        print('  %s:%d  %s(%s)' % (fn, ln, name, pc))
    print()
    print('== 调用实参里读了 this.<成员> 的位置（%d 处；回调形参已排除）==' % len(findings))
    for f in findings:
        flag = 'STATE' if f['state_members'] else 'const/other'
        print('  [%s] %s:%d  -> %s()  param#%d %s:%s  arg=%s  members=%s'
              % (flag, f['file'], f['call_line'], f['builder'], f['idx'], f['param'][0], f['param'][1],
                 f['arg'], ','.join(f['members'])))
    state_findings = [f for f in findings if f['state_members']]
    print()
    print('== 按值传状态（命中本文件状态装饰器成员）判定：%d 处 ==' % len(state_findings))
    for f in state_findings:
        print('  !! %s:%d  %s(param#%d %s:%s) arg=%s'
              % (f['file'], f['call_line'], f['builder'], f['idx'], f['param'][0], f['param'][1], f['arg']))
    return 0


if __name__ == '__main__':
    sys.exit(main())
