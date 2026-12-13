# -*- coding: utf-8 -*-
"""鸿蒙可点性静态检查（G1 硬闸 + G2 风险清单）

缺陷背景（真机实证）：
- F-19：`Me.ets` 设置主密码按钮（Button）在带 bindContentCover 的弹层场景点不动；
- F-31：`TerminalPage.ets` 命令面板入口 `Text('⌘').onClick(...)` 点击后弹层不出现；
- 反例（已真机验证可点）：同为 `Text.onClick` 的 📁（SFTP）与 ⋮（溢出菜单）**工作正常**。
  → 结论：`Text.onClick` 不是一律失效，**高危场景是"控件自身绑定 bindContentCover"与"位于 @Builder 弹层内"**。

两道闸：
  G1（硬闸，阻断）：`Text(...)` 链式 `.onClick(...)`，且
        a) 该链上出现 `.bindContentCover(`；或
        b) 位于 `@Builder` 函数体内
      → 必须显式标注 `// click-ok`（同行或上一行）才放行，否则退出码 1。
  G2（风险清单，不阻断）：其余 `Text.onClick` 与所有 `Button.onClick`，仅列出供人工复核。

用法：
  python tools/lint-harmony-clickable.py            # 全量报告（G1 有违规则退出码 1）
  python tools/lint-harmony-clickable.py --list      # 同上报，但 G1 违规也不阻断（给人看）
  python tools/lint-harmony-clickable.py --strict    # CI：G1 违规退出码 1（默认已是此行为）

白名单：在目标行或上一行写 `// click-ok`（附一句真机验证说明更佳）。
"""
import io
import os
import re
import sys

# P1-11：Windows 控制台默认 GBK，输出里的箭头（U+2192）会抛 UnicodeEncodeError，
# 表现为「打印半份清单 + 退出码 1」，让上游门禁解析不到计数（旧 build 脚本因此 fail-open）。
# 这里强制 stdout/stderr 用 UTF-8；同时下方标记字符一律改 ASCII，双保险。
for _stream in (sys.stdout, sys.stderr):
    try:
        _stream.reconfigure(encoding="utf-8")
    except Exception:  # 非 TextIOWrapper（被管道/测试替身包装）时忽略
        pass

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
ETS_DIR = os.path.join(ROOT, "harmony", "entry", "src", "main", "ets")

TEXT_HEAD = re.compile(r"^\s*Text\(")
BUTTON_HEAD = re.compile(r"^\s*Button\(")
ONCLICK = re.compile(r"\.onClick\(")
COVER = re.compile(r"\.bindContentCover\(")
BUILDER = re.compile(r"^\s{0,6}@Builder\b")
SCOPE_BREAK = re.compile(r"^ {0,2}(export |interface |struct |class |function )")


def builder_context(lines, idx):
    for k in range(idx - 1, max(-1, idx - 400), -1):
        if BUILDER.search(lines[k]):
            return True
        if SCOPE_BREAK.match(lines[k]):
            break
    return False


def has_cover(lines, start, end):
    for k in range(start, min(end + 1, len(lines))):
        if COVER.search(lines[k]):
            return True
    return False


def scan_file(path):
    out = []
    lines = io.open(path, encoding="utf-8").read().split("\n")
    for i, line in enumerate(lines):
        is_text = bool(TEXT_HEAD.match(line))
        is_button = bool(BUTTON_HEAD.match(line))
        if not (is_text or is_button):
            continue
        click_at = None
        for j in range(i + 1, min(i + 9, len(lines))):
            if ONCLICK.search(lines[j]):
                click_at = j
                break
            s = lines[j].strip()
            if s and not s.startswith("."):
                break
        if click_at is None:
            continue

        prev = lines[i - 1] if i > 0 else ""
        whitelisted = ("click-ok" in line) or ("click-ok" in prev)
        in_builder = builder_context(lines, i)
        # 链上是否绑定了 bindContentCover（看 onClick 之后到链结束）
        chain_end = click_at
        for k in range(click_at + 1, min(click_at + 8, len(lines))):
            if lines[k].strip().startswith("."):
                chain_end = k
            else:
                break
        cover = has_cover(lines, i, chain_end)

        if is_text and (cover or in_builder):
            level = "G1"
        elif is_text:
            level = "G2-Text"
        else:
            level = "G2-Button"

        out.append({
            "line": i + 1,
            "click_line": click_at + 1,
            "kind": "Text" if is_text else "Button",
            "level": level,
            "builder": in_builder,
            "cover": cover,
            "whitelisted": whitelisted,
            "snippet": line.strip()[:80],
        })
    return out


def main():
    list_only = "--list" in sys.argv
    rows_by_file = {}
    g1_bad = 0
    g2 = 0
    for dirpath, _d, filenames in os.walk(ETS_DIR):
        for name in sorted(filenames):
            if not name.endswith(".ets"):
                continue
            path = os.path.join(dirpath, name)
            hits = scan_file(path)
            if hits:
                rows_by_file[os.path.relpath(path, ROOT)] = hits
            for h in hits:
                if h["level"] == "G1" and not h["whitelisted"]:
                    g1_bad += 1
                elif h["level"] != "G1":
                    g2 += 1

    for rel in sorted(rows_by_file):
        rows = rows_by_file[rel]
        flagged = [r for r in rows if (r["level"] == "G1" and not r["whitelisted"]) or r["level"] != "G1"]
        if not flagged:
            continue
        print("\n" + rel)
        for r in flagged:
            where = []
            if r["builder"]:
                where.append("@Builder")
            if r["cover"]:
                where.append("bindContentCover")
            print("  [%s] L%-5d %-6s %s  -> onClick@L%d%s" % (
                r["level"], r["line"], r["kind"], r["snippet"], r["click_line"],
                ("  (" + ",".join(where) + ")") if where else ""))

    print("\n=== G1 硬闸违规 %d 处（Text 且 @Builder/bindContentCover，未标 click-ok）===" % g1_bad)
    print("=== G2 风险清单 %d 处（Text 普通场景 + Button；不阻断）===" % g2)
    print("规则：G1 必须改 Row{Text}.width(x).height(y).onClick，或真机验证后标 // click-ok；G2 供人工复核。")

    if g1_bad and not list_only:
        print("\n[FAIL] G1 硬闸未通过 —— 编译前请先清零（这是 F-19/F-31 同源缺陷的静态防线）")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
