# -*- coding: utf-8 -*-
"""鸿蒙弹层「Stack 子节点绘制顺序」静态检查（G1 硬闸）

缺陷背景（真机实证，F-38 情形①）：
`HostList.ets` 的 `build()` 里 `Stack()` 第一个子节点是
    if (this.handoffOpen) { this.handoffDialog() }
其后才是主列表 `Column`（不透明 `bg-primary` + `width/height 100%`）。
Stack 内**后绘制者抢命中**：实测点弹层内「粘贴解析」hilog 无任何行、点「取消」弹层也不关闭。
→ 结论：`if (...Open) { this.*Dialog()/ *Sheet() }` 作为 Stack 的**非最后一个**子节点，
   且其后存在不透明全屏兄弟节点时，弹层会整层点不到（不是 onClick 写法问题，
   所以 lint-harmony-clickable.py 的 G1 拦不住）。

判定规则（G1，阻断）：
  在任意 `Stack() { ... }` 体内，按顺序取第一层子节点；
  若某个 `if (...) { this.<名字含 Dialog/Sheet/Overlay/Popup/Modal/Cover>() }` 子节点
  **之后**还存在兄弟节点同时含 `height('100%')`（或 `"100%"`）与 `backgroundColor(`，
  则报 G1（该不透明兄弟节点绘制更晚，会抢走弹层的点击命中）。

白名单（`// overlay-ok`）：
  写在 `if (` 行、`if (` 上一非空行、`Stack()` 行或 `Stack()` 上一非空行均可放行；
  规范要求附一句真机说明，例如：
      // overlay-ok: 该层是不透明底色但 pointerEvents 已关，真机验证弹层可点

用法：
  python tools/lint-harmony-overlay-order.py                 # 全量扫描（有违规退出码 1）
  python tools/lint-harmony-overlay-order.py --list          # 同上报，但不阻断（给人看）
  python tools/lint-harmony-overlay-order.py --verbose       # 额外打印每个 Stack 的子节点顺序
  python tools/lint-harmony-overlay-order.py --path a.ets    # 只扫指定文件（自测/回归用，可重复）
  python tools/lint-harmony-overlay-order.py --dir DIR       # 只扫指定目录（同 --ets-dir）

  规则自测（夹具见 tools/lint-fixtures/harmony-overlay-order-*/，与 android 侧同约定）：
    python tools/lint-harmony-overlay-order.py --dir tools/lint-fixtures/harmony-overlay-order-bug        # 期望 G1=1，退出码 1
    python tools/lint-harmony-overlay-order.py --dir tools/lint-fixtures/harmony-overlay-order-whitelist  # 期望 G1=0、放行 1，退出码 0
    python tools/lint-harmony-overlay-order.py --dir tools/lint-fixtures/harmony-overlay-order-ok         # 期望 G1=0，退出码 0

退出码：0=通过；1=G1 违规；2=解析/IO 失败（调用方须 fail-closed 中止构建）。
"""
import io
import os
import re
import sys

# P1-11 同源问题：Windows 控制台默认 GBK，中文/箭头输出会 UnicodeEncodeError，
# 表现为「打印半份清单 + 退出码 1」，让上游门禁解析不到计数。强制 UTF-8，标记字符用 ASCII。
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8")
    except Exception:  # 非 TextIOWrapper（管道/测试替身）时忽略
        pass

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
DEFAULT_ETS_DIR = os.path.join(ROOT, "harmony", "entry", "src", "main", "ets")

STACK_HEAD = re.compile(r"^\s*Stack\s*\(.*\)\s*\{\s*(//.*)?$")
IF_HEAD = re.compile(r"^if\s*\(")
# 弹层构造器命名：this.xxxDialog() / this.xxxSheet() / xxxOverlay / Popup / Modal / Cover
OVERLAY_CALL = re.compile(
    r"this\s*\.\s*([A-Za-z_]\w*)\s*\(", re.IGNORECASE)
OVERLAY_NAME = re.compile(r"(?i)(dialog|sheet|overlay|popup|modal|cover)")
HEIGHT_FULL = re.compile(r"""height\s*\(\s*['"]100%['"]\s*\)""")
BG_COLOR = re.compile(r"backgroundColor\s*\(")
WIDTH_FULL = re.compile(r"""width\s*\(\s*['"]100%['"]\s*\)""")
# hitTestBehavior(None/Transparent)：自身不独占命中或允许穿透给兄弟节点 → 不算"抢命中"的兄弟
HIT_PASS = re.compile(r"hitTestBehavior\s*\(\s*HitTestMode\s*\.\s*(None|Transparent)\s*\)")


def strip_line_comment(line):
    """去掉行尾 `// 注释`（引号外的 `//`），保留代码用于花括号计数。"""
    quote = None
    i = 0
    n = len(line)
    while i < n:
        ch = line[i]
        if quote is not None:
            if ch == "\\":
                i += 2
                continue
            if ch == quote:
                quote = None
        else:
            if ch in ("'", '"', "`"):
                quote = ch
            elif ch == "/" and i + 1 < n and line[i + 1] == "/":
                return line[:i]
        i += 1
    return line


def block_span(lines, start):
    """从 start 行（含 `{`）起，用花括号计数找配对 `}` 所在行。返回 (start, end)；不平衡返回 (start, -1)。"""
    depth = 0
    opened = False
    for i in range(start, len(lines)):
        code = strip_line_comment(lines[i])
        for ch in code:
            if ch == "{":
                depth += 1
                opened = True
            elif ch == "}":
                depth -= 1
        if opened and depth == 0:
            return start, i
        if depth < 0:
            return start, -1
    return start, -1


def prev_nonempty(lines, idx):
    for k in range(idx - 1, max(-1, idx - 6), -1):
        if lines[k].strip():
            return lines[k]
    return ""


def children_of(lines, body_start, body_end):
    """解析 Stack 体（body_start+1 .. body_end-1）的第一层子节点。"""
    kids = []
    depth = 0
    cur = None
    i = body_start + 1
    while i < body_end:
        code = strip_line_comment(lines[i])
        st = code.strip()
        if depth == 0 and cur is not None and st.startswith("."):
            cur["end"] = i
            cur["attrs"].append(i)
            i += 1
            continue
        if depth == 0 and st and not st.startswith("//") and not st.startswith("/*"):
            cur = {"kind": "node", "start": i, "end": i, "head": i, "attrs": [],
                   "cond": "", "overlays": []}
            kids.append(cur)
            if IF_HEAD.match(st):
                cur["kind"] = "if"
                cur["cond"] = st[:120]
                _s, b_end = block_span(lines, i)
                if b_end < 0:
                    cur["broken"] = True
                    cur["end"] = i
                    return kids, False
                cur["end"] = b_end
                head, htext = if_block_head(lines, i, b_end)
                if head >= 0:
                    m = OVERLAY_CALL.match(htext)
                    if m and OVERLAY_NAME.search(m.group(1)):
                        cur["overlays"].append((m.group(1), head + 1))
                i = b_end + 1
                continue
        depth += code.count("{") - code.count("}")
        if cur is not None:
            cur["end"] = i
        i += 1
    return kids, True


def if_block_head(lines, start, end):
    """取 if 块 `{` 之后的第一条代码（弹层的直接子表达式）。返回 (行下标, 文本)；不合适返回 (-1, "")。

    只认 `{` 后紧跟的直接子节点（如 `this.handoffDialog()`），
    不认块内部更深层的 `this.doXxxSheet()` / `this.sheetRow()` —— 那些是弹层内部的行，
    不是 Stack 的子节点，误判会产出假阳性。
    """
    for i in range(start, end + 1):
        code = strip_line_comment(lines[i])
        pos = code.find("{")
        if pos < 0:
            continue
        rest = code[pos + 1:].strip()
        if rest:
            if rest.startswith("}"):
                return -1, ""
            return (i, rest) if rest.startswith("this.") else (-1, "")
        for k in range(i + 1, end):
            st = strip_line_comment(lines[k]).strip()
            if not st or st.startswith("//") or st.startswith("/*") or st.startswith("*"):
                continue
            return k, st
        return -1, ""
    return -1, ""


def node_flags(lines, kid):
    """只看该节点**自己的**头部行与属性链（attrs），不看其内部子节点。

    F-38 排查中实测：若把 span 内的所有行一起扫，`if (this.toast...) { Column(){ Text().backgroundColor(...) } }`
    这类节点会因为**子节点**的 backgroundColor 被误判成"不透明全屏兄弟"（假阳性）。
    """
    hf = wf = bg = hit_pass = False
    for k in [kid.get("head", kid["start"])] + list(kid.get("attrs", [])):
        code = strip_line_comment(lines[k])
        if HEIGHT_FULL.search(code):
            hf = True
        if WIDTH_FULL.search(code):
            wf = True
        if BG_COLOR.search(code):
            bg = True
        if HIT_PASS.search(code):
            hit_pass = True
    return hf, wf, bg, hit_pass


def whitelisted(lines, stack_idx, kid):
    cands = [lines[kid["start"]], prev_nonempty(lines, kid["start"]),
             lines[stack_idx], prev_nonempty(lines, stack_idx)]
    return any("overlay-ok" in c for c in cands)


def scan_file(path, verbose=False):
    """返回 (hits, stacks_seen, errors)。hits 为违规记录列表。"""
    hits = []
    errors = []
    stacks = 0
    try:
        lines = io.open(path, encoding="utf-8").read().split("\n")
    except Exception as e:
        errors.append("%s: 读取失败 %s" % (path, e))
        return hits, stacks, errors

    for si, raw in enumerate(lines):
        if not STACK_HEAD.match(strip_line_comment(raw)):
            continue
        _s, body_end = block_span(lines, si)
        if body_end < 0:
            errors.append("%s:%d: Stack 花括号不平衡，无法判定子节点顺序" % (path, si + 1))
            continue
        stacks += 1
        kids, ok = children_of(lines, si, body_end)
        if not ok:
            errors.append("%s:%d: Stack 体内有无法配对的 if 块" % (path, si + 1))
            continue

        if verbose:
            order = []
            for k in kids:
                if k["kind"] == "if":
                    order.append("if:%s" % (",".join([o[0] for o in k["overlays"]]) or k["cond"][:30]))
                else:
                    hf, wf, bg, hp = node_flags(lines, k)
                    order.append("node[%s%s%s%s]" % ("H" if hf else "-", "W" if wf else "-",
                                                     "B" if bg else "-", "P" if hp else "-"))
            print("  [stack@L%d] %s" % (si + 1, " -> ".join(order)))

        for idx, kid in enumerate(kids):
            if kid["kind"] != "if" or not kid["overlays"]:
                continue
            later = []
            for nxt in kids[idx + 1:]:
                hf, wf, bg, hp = node_flags(lines, nxt)
                # 不透明 + 全屏 + 不声明 hitTestBehavior(None/Transparent) 才算抢命中
                if hf and bg and not hp:
                    later.append((nxt, wf))
            if not later:
                continue
            hits.append({
                "file": path,
                "stack_line": si + 1,
                "if_line": kid["start"] + 1,
                "cond": kid["cond"],
                "overlays": kid["overlays"],
                "siblings": [(n["start"] + 1, wf) for n, wf in later],
                "whitelisted": whitelisted(lines, si, kid),
            })
    return hits, stacks, errors


def collect_files(argv):
    paths = []
    ets_dir = DEFAULT_ETS_DIR
    roots = []
    for i, a in enumerate(argv):
        if a == "--path" and i + 1 < len(argv):
            roots.append((argv[i + 1], True))
        elif a.startswith("--path="):
            roots.append((a.split("=", 1)[1], True))
        elif a in ("--ets-dir", "--dir") and i + 1 < len(argv):
            roots.append((argv[i + 1], False))
        elif a.startswith("--ets-dir=") or a.startswith("--dir="):
            roots.append((a.split("=", 1)[1], False))
    if not roots:
        roots.append((ets_dir, False))
    for p, direct in roots:
        if direct:
            p = p if os.path.isabs(p) else os.path.join(os.getcwd(), p)
            if os.path.isfile(p):
                paths.append(p)
            else:
                paths.append(p)  # 交给 scan_file 报 IO 错误（fail-closed）
            continue
        if not os.path.isdir(p):
            paths.append(os.path.join(p, "__missing__"))
            continue
        for dirpath, _d, filenames in os.walk(p):
            for name in sorted(filenames):
                if name.endswith(".ets"):
                    paths.append(os.path.join(dirpath, name))
    return paths


def main():
    argv = sys.argv[1:]
    list_only = "--list" in argv
    verbose = "--verbose" in argv
    files = collect_files(argv)

    all_hits = []
    stacks_total = 0
    errors = []
    for path in files:
        hits, stacks, errs = scan_file(path, verbose=verbose)
        stacks_total += stacks
        all_hits.extend(hits)
        errors.extend(errs)

    bad = [h for h in all_hits if not h["whitelisted"]]
    waived = [h for h in all_hits if h["whitelisted"]]

    for h in all_hits:
        rel = h["file"]
        if os.path.isabs(rel):
            try:
                rel = os.path.relpath(rel, ROOT)
            except ValueError:
                # 跨盘符（如 --path C:\Temp\x.ets）时 relpath 会抛 ValueError，退回绝对路径
                rel = h["file"]
        print("\n%s" % rel)
        for name, line in h["overlays"]:
            print("  [%s] L%-5d 弹层 this.%s() 挂在 if 分支 L%d：%s" % (
                "G1" if not h["whitelisted"] else "OK", line, name, h["if_line"], h["cond"]))
        for sline, wf in h["siblings"]:
            print("        L%-5d 其后的不透明全屏兄弟节点（" % sline
                  + ("width('100%') + " if wf else "")
                  + "height('100%') + backgroundColor）——绘制更晚，抢走弹层点击命中")
        if h["whitelisted"]:
            print("        -> 已标 // overlay-ok，放行（请确认真机验证说明）")

    print("\n=== G1 overlay-order 违规 %d 处（Stack 内 if(...Open){...Dialog/Sheet} 排在"
          "不透明全屏兄弟节点之前，未标 overlay-ok）===" % len(bad))
    print("=== overlay-ok 白名单放行 %d 处；扫描 .ets 文件 %d 个 / Stack 块 %d 个 / 解析错误 %d 处 ===" % (
        len(waived), len(files), stacks_total, len(errors)))

    if errors:
        for e in errors:
            print("[PARSE] %s" % e)
        print("\n[FAIL] 解析失败 %d 处 —— 调用方必须 fail-closed 中止构建（不要当成 0 违规）" % len(errors))
        return 2

    print("规则：弹层用 bindContentCover（同 TerminalPage sftpSheet/paletteSheet）挂到入口控件，"
          "不要塞进 Stack 子节点；确需保留的加 // overlay-ok: <真机说明>。")

    if bad and not list_only:
        print("\n[FAIL] G1 overlay-order 违规 %d 处 —— 构建前请先清零"
              "（F-38 情形①：弹层整层点不到）" % len(bad))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
