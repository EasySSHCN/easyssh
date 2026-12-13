# -*- coding: utf-8 -*-
"""把 harmony 页面中依赖 this.* 的动态 EText 改造为原生 Text 表达式绑定。

原因：EText 组件属性为普通成员（无 @Prop），父级状态更新不传播（F-06/F-07 根因）；
实测 @Prop 方案会触发 AAFWK-JS_ERROR，故用原生 Text（内置组件，参数为表达式随状态刷新），
并保留 §5.5 的 maxLines/ellipsis 约束。

用法：python convert-dynamic-etext.py [--dry]
"""
import io
import sys

FILES = [
    r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\src\main\ets\pages\Me.ets',
    r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\src\main\ets\pages\SftpBrowse.ets',
    r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\src\main\ets\pages\Tools.ets',
    r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\src\main\ets\pages\TransferQueue.ets',
    r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\src\main\ets\pages\Lock.ets',
    r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\src\main\ets\pages\HostList.ets',
    r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\src\main\ets\pages\HostEdit.ets',
    r'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\src\main\ets\pages\TerminalPage.ets',
]

DRY = '--dry' in sys.argv
TNUM = '.fontFeature("' + chr(39) + 'tnum' + chr(39) + ' on")'


def split_top(text):
    parts, depth, cur, in_str, prev = [], 0, '', False, ''
    for ch in text:
        if in_str:
            cur += ch
            if ch == chr(39) and prev != chr(92):
                in_str = False
        else:
            if ch == chr(39):
                in_str = True
                cur += ch
            elif ch in '([{':
                depth += 1
                cur += ch
            elif ch in ')]}':
                depth -= 1
                cur += ch
            elif ch == ',' and depth == 0:
                parts.append(cur)
                cur = ''
            else:
                cur += ch
        prev = ch
    if cur.strip():
        parts.append(cur)
    return parts


def convert(path):
    t = io.open(path, encoding='utf-8').read()
    out, i, changed = [], 0, 0
    while True:
        j = t.find('EText({', i)
        if j < 0:
            out.append(t[i:])
            break
        k = j + len('EText(')
        depth, m = 0, k
        while m < len(t):
            ch = t[m]
            if ch in '({':
                depth += 1
            elif ch in ')}':
                depth -= 1
                if depth == 0:
                    break
            m += 1
        body = t[k + 1:m]
        d = {}
        for a in split_top(body):
            if ':' in a:
                kk, vv = a.split(':', 1)
                d[kk.strip()] = vv.strip()
        expr = d.get('text') or d.get('content') or ''
        if 'this.' not in expr:
            out.append(t[i:m + 2])
            i = m + 2
            continue
        fsize = d.get('fsize', '14')
        color = d.get('color', '')
        lines = d.get('lines', '1')
        maxl = d.get('maxLines', '0')
        weight = d.get('weight', '')
        tab = d.get('tabular', 'false')
        falign = d.get('falign', '')
        rep = ['Text(%s)' % expr, '.fontSize(%s)' % fsize,
               '.fontColor(%s)' % (color if color else "AppTheme.c('text-primary')"),
               '.maxLines(%s)' % (maxl if maxl not in ('0', '') else lines),
               '.textOverflow({ overflow: TextOverflow.Ellipsis })']
        if weight and weight != 'FontWeight.Normal':
            rep.append('.fontWeight(%s)' % weight)
        if falign and falign != 'TextAlign.Start':
            rep.append('.textAlign(%s)' % falign)
        if tab == 'true':
            rep.append(TNUM)
        out.append(t[i:j])
        out.append(''.join(rep))
        i = m + 2
        changed += 1
    if changed and not DRY:
        io.open(path, 'w', encoding='utf-8').write(''.join(out))
    return changed


total = 0
for f in FILES:
    n = convert(f)
    total += n
    print('%s -> %d converted' % (f.split(chr(92))[-1], n))
print('TOTAL', total, '(dry=%s)' % DRY)
