# -*- coding: utf-8 -*-
"""安卓底部安全区静态检查（G1 硬闸 + G2 清单）—— 缺陷 F-34

缺陷背景（真机实证）：
- F-34：安卓编辑页（HostEditScreen）底部「保存 / 测试连接」按钮行距屏底仅 129px
  （屏高 2376），触摸被系统手势区吞掉，点击无效。
- 同类先例：F-19 / F-31（鸿蒙弹层控件点不动，已由 tools/lint-harmony-clickable.py 兜住）。

成因（Compose Material3 Scaffold 语义，务必理解，否则会误判）：
  Scaffold 只把 contentWindowInsets 施加给 **content**；一旦存在 bottomBar，
  content 的 innerPadding.bottom 变成 bottomBar 高度，而 bottomBar 自身
  **不会被自动加上 navigationBars inset**（M3 ScaffoldLayout 用 looseConstraints
  量 bottomBar 并贴到布局底边）。因此：

    Scaffold { bottomBar = { Row { Button(保存) } } }      → 危险（F-34 原型）
    Scaffold { bottomBar = { Row(...navigationBarsPadding()) } } → 安全
    Scaffold { content -> Column(...padding(innerPadding)) }     → 安全（content 已 inset）
    SubPageScaffold { Column { ...末行按钮 } }             → 危险（本仓库 SubPageScaffold
                                                              只是 Column+标题行，不加 inset）

两道闸（与 lint-harmony-clickable.py 同构）：
  G1（硬闸，阻断）：**固定贴屏底**的按钮/按钮行，且自页面根 Composable 到该处的
      祖先链上既没有 navigationBarsPadding() / WindowInsets.navigationBars /
      systemBarsPadding() / safeDrawing，也没有显式 padding(bottom = …)
      （Scaffold 只对 content 算作保护，对 bottomBar 不算）。
      → 必须显式加固，或真机验证后标 `// inset-ok: <理由>`，否则退出码 1。
  G2（清单，不阻断）：可滚动 Column / LazyColumn 末尾按钮（滚到底时同样会贴到手势区，
      风险低于固定栏，交人工复核）。

用法：
  python tools/lint-android-bottom-insets.py           # 全量报告（G1 有违规则退出码 1）
  python tools/lint-android-bottom-insets.py --list     # 同上报，但 G1 违规也不阻断（给人看）
  python tools/lint-android-bottom-insets.py --no-md    # 只打印，不刷新 docs 清单

白名单：在**目标按钮行/按钮行容器行**或其**上一行**写 `// inset-ok: <理由>`。
  例：
      // inset-ok: 该栏由外层 MainTabsScreen 的 innerPadding 兜住（真机 2026-12-11 验过）
      Row(modifier = Modifier.fillMaxWidth()) { Button(onClick = save) { EText("保存") } }
"""
import io
import os
import re
import sys
from datetime import datetime

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
UI_DIR = os.path.join(ROOT, "android", "app", "src", "main", "java", "cn", "easyssh", "app", "ui")
INVENTORY = os.path.join(ROOT, "docs", "android-inset-risk-inventory.md")

BUTTONS = ("Button", "OutlinedButton", "TextButton", "FilledTonalButton", "ElevatedButton", "IconButton")
LAZY = ("LazyColumn", "LazyRow")
DIALOGS = ("AlertDialog", "Dialog", "ModalBottomSheet", "DropdownMenu", "Popup", "BasicAlertDialog")

# —— 保护（加入导航栏 inset / 手动底部留白）——
NAV_TOKENS = (
    r"navigationBarsPadding\s*\(",
    r"WindowInsets\.navigationBars",
    r"systemBarsPadding\s*\(",
    r"WindowInsets\.safeDrawing",
    r"safeDrawingPadding\s*\(",
    r"windowInsetsPadding\s*\(\s*WindowInsets\.navigationBars",
    r"windowInsetsPadding\s*\(\s*WindowInsets\.systemBars",
)
NAV_RE = re.compile("|".join(NAV_TOKENS))
# 显式底部留白：只有「引用 inset/安全间距」或 ≥16dp 才算真加固（8dp 装饰性留白不算）
EXPLICIT_BOTTOM_RE = re.compile(r"padding\s*\([^)]*bottom\s*=\s*([^,)\n]+)")
BOTTOM_STRONG_RE = re.compile(r"innerPadding|navigation|Navigation|[Ii]nset|GestureSafe|SafeGap|"
                              r"calculateBottomPadding|BottomBarHeight|BottomTabHeight")
BOTTOM_DP_RE = re.compile(r"(\d+(?:\.\d+)?)\s*\.dp")
BOTTOM_MIN_DP = 16.0
SCROLL_RE = re.compile(r"verticalScroll\s*\(|rememberScrollState\s*\(")

CALL_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_.]*)\s*\(")
FUN_RE = re.compile(r"\bfun\s+([A-Za-z_][A-Za-z0-9_]*)")
BOTTOMBAR_TAIL_RE = re.compile(r"bottomBar\s*=\s*$")
COMPOSABLE_RE = re.compile(r"@Composable")

BUTTON_RE = re.compile(r"^\s*(%s)\s*\(" % "|".join(BUTTONS))
WHITELIST_RE = re.compile(r"inset-ok")


# ---------------------------------------------------------------- 预处理
def strip_strings_and_comments(text):
    """把字符串字面量内容与 // 注释涂成空格，**总长度不变**（保行号/列号对齐）。"""
    out = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            j = text.find("\n", i)
            j = n if j < 0 else j
            out.append(" " * (j - i))
            i = j
        elif c == "/" and i + 1 < n and text[i + 1] == "*":
            # 块注释：保住换行，其余涂空（Kotlin 文件头的 KDoc 常含 { } 代码样例）
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            out.append("".join("\n" if ch == "\n" else " " for ch in text[i:j]))
            i = j
        elif c == '"':
            if text.startswith('"""', i):
                j = text.find('"""', i + 3)
                j = n if j < 0 else j + 3
            else:
                j = i + 1
                while j < n:
                    if text[j] == "\\":
                        j += 2
                        continue
                    if text[j] == '"':
                        j += 1
                        break
                    if text[j] == "\n":
                        break
                    j += 1
            span = j - i
            out.append('""' + " " * max(0, span - 2))
            i = j
        elif c == "'":
            j = i + 1
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if text[j] == "'":
                    j += 1
                    break
                if text[j] == "\n":
                    break
                j += 1
            span = j - i
            out.append("'" + " " * max(0, span - 1))
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out)


def bottom_padding_is_real(head):
    """padding(bottom = X) 是否算真加固：引用 inset/安全间距，或 ≥ BOTTOM_MIN_DP。"""
    for m in EXPLICIT_BOTTOM_RE.finditer(head):
        expr = m.group(1)
        if BOTTOM_STRONG_RE.search(expr):
            return True
        for dm in BOTTOM_DP_RE.finditer(expr):
            if float(dm.group(1)) >= BOTTOM_MIN_DP:
                return True
    return False


class Block(object):
    __slots__ = ("kind", "name", "head", "line", "name_line", "parent", "children", "composable",
                 "nav_inset", "explicit_bottom", "scrollable")

    def __init__(self, kind, name, head, line, name_line, parent):
        self.kind = kind
        self.name = name
        self.head = head
        self.line = line              # `{` 所在行（1-based）
        self.name_line = name_line    # 调用头（`Scaffold(` / `Row(`…）所在行
        self.parent = parent
        self.children = []
        self.composable = False
        self.nav_inset = bool(NAV_RE.search(head))
        self.explicit_bottom = bottom_padding_is_real(head)
        self.scrollable = bool(SCROLL_RE.search(head))


def classify(head):
    """按调用头判定块类型。head 是自上个语句边界累计到 `{` 的代码文本。"""
    tail = head.strip()[-700:]
    if BOTTOMBAR_TAIL_RE.search(tail):
        return "BOTTOMBAR", "bottomBar"
    if tail.endswith("="):
        # 命名参数/默认值里的匿名 lambda：`onCancel: () -> Unit = {`、`onClick = {`
        return "LAMBDA", ""
    m = FUN_RE.search(tail)
    if m and "(" in tail[m.end():]:
        return "FUN", m.group(1)
    m = CALL_RE.search(tail)
    if not m:
        return "OTHER", ""
    name = m.group(1).split(".")[-1]
    if name == "Scaffold":
        return "SCAFFOLD", name
    if name == "SubPageScaffold":
        return "SUBSCAFFOLD", name
    if name == "Column":
        return "COLUMN", name
    if name in LAZY:
        return "LAZY", name
    if name == "Row":
        return "ROW", name
    if name == "Box":
        return "BOX", name
    if name == "Surface":
        return "SURFACE", name
    if name in DIALOGS:
        return "DIALOG", name
    if name in BUTTONS:
        return "BUTTON", name
    return "OTHER", name


def build_blocks(code):
    """字符级扫括号，产出块树。

    关键难点：Kotlin 里 `{` 有两种身份——
      1) 真块：`fun F(...) {`、`Scaffold(...) {`、`if (x) {`、`Row(...) {`
      2) **括号内的 lambda 实参/默认值**：`bottomBar = {`、`onClick = {`、
         `onCancel: () -> Unit = {}`（本仓库函数签名里大量存在）
    第 2 类若不复原，会把"调用头"冲掉，`fun HostEditScreen(` 就会被误判成 OTHER，
    整页规则全部哑火。做法：进入第 2 类块时**保存并清空**调用头缓冲，出块时还原，
    外层调用头得以继续累积。
    """
    lines = code.split("\n")
    starts = [0]
    for ln in lines[:-1]:
        starts.append(starts[-1] + len(ln) + 1)

    def line_of(off):
        lo, hi = 0, len(starts) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if starts[mid] <= off:
                lo = mid
            else:
                hi = mid - 1
        return lo + 1

    blocks = []
    stack = []          # [(block, saved_cur, saved_paren, saved_cur_start)]
    cur = []            # 当前调用头缓冲
    cur_start = 0       # 当前调用头的字符起点（绝对偏移，用于精确行号）
    paren = 0
    i, n = 0, len(code)

    def head_line(start, brace):
        k = start
        while k < brace and code[k].isspace():
            k += 1
        return line_of(min(k, brace))

    while i < n:
        c = code[i]
        if c == "{":
            head = "".join(cur)
            kind, name = classify(head)
            b = Block(kind, name, head.strip()[-700:], line_of(i), head_line(cur_start, i), None)
            parent = None
            for ent in reversed(stack):
                if ent[0] is not None:
                    parent = ent[0]
                    break
            b.parent = parent
            blocks.append(b)
            if parent is not None:
                parent.children.append(b)
            if paren > 0:
                # 透明 lambda（实参/默认值）：出块时还原外层调用头
                stack.append((b, cur, paren, cur_start))
            else:
                stack.append((b, None, None, None))
            cur = []
            cur_start = i + 1
            paren = 0
        elif c == "}":
            if stack:
                _b, scur, sparen, sstart = stack.pop()
                if scur is not None:
                    cur, paren, cur_start = scur, sparen, sstart
                else:
                    cur, paren, cur_start = [], 0, i + 1
            else:
                cur, paren, cur_start = [], 0, i + 1
        elif c == "(":
            paren += 1
            cur.append(c)
        elif c == ")":
            paren = max(0, paren - 1)
            cur.append(c)
        elif c == "\n":
            if paren > 0:
                cur.append("\n")
            else:
                cur = []
                cur_start = i + 1
        else:
            cur.append(c)
        i += 1
    return blocks, lines


# ---------------------------------------------------------------- 判定
def chain(block):
    out = []
    b = block
    while b is not None:
        out.append(b)
        b = b.parent
    return out


def page_roots(blocks):
    """@Composable fun *Screen / 页面级 Composable。"""
    roots = []
    for b in blocks:
        if b.kind != "FUN":
            continue
        # 块前 3 行内有 @Composable 注解
        near = [x for x in blocks if x.line < b.line][-1:]
        is_comp = b.composable
        roots.append((b, is_comp))
    return [b for b, _ in roots]


def find_container(block, stop_kinds=("BOTTOMBAR", "SCAFFOLD", "SUBSCAFFOLD", "FUN")):
    """按钮 → 最近的 Row/Column/Box 容器（=按钮行）；停在上层脚手架处。"""
    b = block.parent
    while b is not None:
        if b.kind in ("ROW", "COLUMN", "BOX"):
            return b
        if b.kind in stop_kinds:
            return None
        b = b.parent
    return None


def enclosing(block, kinds):
    b = block
    while b is not None:
        if b.kind in kinds:
            return b
        b = b.parent
    return None


def page_column(root):
    """页面根 → 页面级 Column（Scaffold content / SubPageScaffold content / 根 Column）。"""
    for child in root.children:
        if child.kind == "SCAFFOLD":
            cand = [c for c in child.children if c.kind != "BOTTOMBAR"]
            return cand[-1] if cand else None
        if child.kind == "SUBSCAFFOLD":
            return child.children[-1] if child.children else None
        if child.kind in ("COLUMN", "BOX", "SURFACE"):
            return child
        # 嵌套的 fun / bottomBar / lambda 实参：跳过，继续找页面容器
    return None


def butt_row_last(column):
    """Column 末尾的按钮 / 含按钮的容器。

    页面级容器是 LazyColumn/LazyRow 时返回 None：列表项里的按钮不是"页面级底部操作"，
    滚到哪由列表内容决定，不构成固定贴屏底的入口（避免大面积误报）。
    """
    if column.kind == "LAZY":
        return None
    kids = [c for c in column.children]
    if not kids:
        return None
    last = kids[-1]
    if last.kind == "BUTTON":
        return last, last
    if last.kind in ("ROW", "COLUMN", "BOX", "SURFACE"):
        inner = last_buttons(last)
        if inner:
            return last, inner[0]
    return None


def last_buttons(container):
    out = []
    for b in container.children:
        if b.kind == "BUTTON":
            out.append(b)
        else:
            out.extend(last_buttons(b))
    return out


def protection(container, ancestors):
    """返回加固原因（str）或 None。ancestors 含容器自身与全部祖先块。"""
    for a in ancestors:
        if a.nav_inset:
            return "navigationBars inset 已加（%s）" % a.name
    for a in ancestors:
        if a.explicit_bottom:
            return "显式 padding(bottom = …) 留白（%s）" % a.name
    return None


def analyze(path, relpath):
    raw = io.open(path, encoding="utf-8", errors="replace").read()
    orig = raw.split("\n")
    code = strip_strings_and_comments(raw)
    blocks, _ = build_blocks(code)

    # 标记 @Composable 函数块（注解在上方，跳过空行与本文件里的其它注解行）
    for b in blocks:
        if b.kind != "FUN":
            continue
        for k in range(max(0, b.name_line - 6), b.name_line):
            if COMPOSABLE_RE.search(orig[k]):
                b.composable = True
                break

    hits = []
    seen = {}

    def emit(level, btn, container, why):
        line = container.name_line if container is not None else btn.name_line
        key = (level, line)
        if key in seen:
            # 同一按钮行里的第 2、3 个按钮：合并到同一条，不重复计数
            prev = seen[key]
            if btn.name not in prev["btns"]:
                prev["btns"].append(btn.name)
            return
        # 白名单：目标行 / 上一行（容器行与按钮行都认）
        wl = None
        for cand in (btn.name_line, container.name_line if container else None):
            if not cand:
                continue
            for k in (cand - 1, cand - 2):      # 1-based → 上一行、上两行
                if 0 <= k < len(orig) and WHITELIST_RE.search(orig[k]):
                    wl = k + 1
                    break
            if wl:
                break
        rec = {
            "level": level,
            "line": line,
            "btn_line": btn.name_line,
            "btn": btn.name,
            "btns": [btn.name],
            "container": container.name if container else "",
            "container_kind": container.kind if container else "",
            "why": why,
            "whitelist_line": wl,
            "snippet": (orig[line - 1].strip() if 0 < line <= len(orig) else "")[:80],
        }
        seen[key] = rec
        hits.append(rec)

    # 页面根 = @Composable 且函数名以 Screen/Page 结尾（卡片、对话框、@Builder 这类
    # 复用组件不是"页面级底部入口"，否则会出一堆假阳性）
    roots = [b for b in blocks
             if b.kind == "FUN" and b.composable
             and (b.name.endswith("Screen") or b.name.endswith("Page"))]
    stats = {"roots": len(roots), "sites": 0, "protected": 0, "skipped": 0}
    for root in roots:
        # —— A. bottomBar 内的按钮行（F-34 原型）——
        for bb in [x for x in blocks if x.kind == "BOTTOMBAR" and enclosing(x, ("FUN",)) is root]:
            for btn in [x for x in blocks if x.kind == "BUTTON" and enclosing(x, ("FUN",)) is root
                        and enclosing(x, ("BOTTOMBAR",)) is bb]:
                if enclosing(btn, ("DIALOG",)):
                    continue
                container = find_container(btn)
                anc = chain(container if container is not None else btn)
                stats["sites"] += 1
                if protection(container, anc):
                    stats["protected"] += 1
                    continue
                emit("G1", btn, container,
                     "Scaffold(bottomBar) 固定栏未加 navigationBarsPadding（F-34 同源）")

        # —— B. 页面级 Column 末尾按钮 ——
        col = page_column(root)
        if col is None:
            continue
        pair = butt_row_last(col)
        if pair is None:
            continue
        container, btn = pair
        if enclosing(btn, ("DIALOG",)):
            continue
        anc = chain(container if container is not None else btn)
        stats["sites"] += 1
        if protection(container, anc):
            stats["protected"] += 1
            continue
        if any(b.kind == "LAZY" for b in anc):
            stats["skipped"] += 1         # 列表项末尾按钮：非页面级入口，跳过
            continue
        scrollable = any(b.scrollable for b in anc)
        wrapper = enclosing(container if container is not None else btn, ("SCAFFOLD", "SUBSCAFFOLD"))
        if scrollable:
            emit("G2", btn, container,
                 "可滚动页面末尾按钮，滚到底会贴近手势区（%s content 未加 inset）"
                 % (wrapper.name if wrapper else "页面"))
        else:
            emit("G1", btn, container,
                 "页面级 Column 末尾固定按钮，页面无 navigationBarsPadding / Scaffold content inset")

    return hits, stats

def is_page_file(path, text):
    if path.endswith("Screen.kt"):
        return True
    return "@Composable" in text


def collect_files(scan_dir):
    files = []
    for dirpath, _d, names in os.walk(scan_dir):
        for name in sorted(names):
            if not name.endswith(".kt"):
                continue
            p = os.path.join(dirpath, name)
            try:
                t = io.open(p, encoding="utf-8", errors="replace").read()
            except OSError:
                continue
            if is_page_file(name, t):
                files.append(p)
    return sorted(files)


def opt_value(flag):
    """取 `--flag value` 形式的参数值。"""
    if flag in sys.argv:
        i = sys.argv.index(flag)
        if i + 1 < len(sys.argv):
            return sys.argv[i + 1]
    return None


def main():
    list_only = "--list" in sys.argv
    scan_dir = opt_value("--dir") or UI_DIR
    scan_dir = os.path.abspath(os.path.join(ROOT, scan_dir)) if not os.path.isabs(scan_dir) else scan_dir
    write_md = ("--no-md" not in sys.argv) and opt_value("--dir") is None

    rows_by_file = {}
    g1 = g2 = wl_skip = 0
    n_files = n_roots = n_sites = n_protected = n_skipped = 0
    for path in collect_files(scan_dir):
        rel = os.path.relpath(path, ROOT).replace("\\", "/")
        hits, stats = analyze(path, rel)
        n_files += 1
        n_roots += stats["roots"]
        n_sites += stats["sites"]
        n_protected += stats["protected"]
        n_skipped += stats["skipped"]
        keep = []
        for h in hits:
            if h["whitelist_line"]:
                wl_skip += 1
                continue
            keep.append(h)
            if h["level"] == "G1":
                g1 += 1
            else:
                g2 += 1
        if keep:
            rows_by_file[rel] = keep

    for rel in sorted(rows_by_file):
        print("\n" + rel)
        for r in rows_by_file[rel]:
            cname = ("%s(%s)" % (r["container_kind"], r["container"])) if r["container"] else "—"
            names = "/".join(r["btns"])
            print("  [%s] L%-5d %-16s 按钮 %-28s 行容器 %s" % (
                r["level"], r["line"], r["snippet"][:40], "%s @L%d" % (names, r["btn_line"]), cname))
            print("        原因：%s" % r["why"])

    print("\n扫描：%d 个文件 / %d 个页面根 / 判定底部入口 %d 处（已加固 %d、列表项跳过 %d）"
          % (n_files, n_roots, n_sites, n_protected, n_skipped))
    print("=== G1 硬闸违规 %d 处（固定贴屏底按钮/按钮行，缺 navigationBarsPadding）===" % g1)
    print("=== G2 清单 %d 处（可滚动末尾按钮，风险较低，人工复核）===" % g2)
    print("=== 白名单跳过 %d 处（// inset-ok）===" % wl_skip)
    print("规则：bottomBar 与页面末尾固定按钮必须加 Modifier.navigationBarsPadding()（"
          "Scaffold 不会替你加），或真机验证后标 // inset-ok: <理由>。这是 F-34 的静态防线。")

    if write_md:
        write_inventory(rows_by_file, g1, g2, wl_skip)

    if g1 and not list_only:
        print("\n[FAIL] G1 硬闸未通过 —— 真机前请先清零或逐处标注 // inset-ok")
        return 1
    return 0


def write_inventory(rows_by_file, g1, g2, wl_skip):
    now = datetime.now().strftime("%Y-%m-%d %H:%M:%S %z").strip()
    cmd = "python tools/lint-android-bottom-insets.py"
    out = []
    out.append("# 安卓底部安全区（navigation bar inset）风险清单（G2 文档）")
    out.append("")
    out.append("> 本文件由脚本自动生成，**请勿手改**；重跑即覆盖。")
    out.append("> - 生成时间：%s" % now)
    out.append("> - 生成命令：`%s`" % cmd)
    out.append("> - 规则脚本：`tools/lint-android-bottom-insets.py`（缺陷 **F-34**：编辑页底部「保存」"
               "距屏底 129px，触摸被手势区吞掉）")
    out.append("> - 扫描范围：`android/app/src/main/java/cn/easyssh/app/ui/**`（`*Screen.kt` + 含 "
               "`@Composable` 的 .kt）")
    out.append("")
    out.append("## 汇总")
    out.append("")
    out.append("| 级别 | 含义 | 处数 | 是否阻断 |")
    out.append("|---|---|---|---|")
    out.append("| G1 | 固定贴屏底的按钮/按钮行，缺导航栏安全区 | %d | 阻断（退出码 1） |" % g1)
    out.append("| G2 | 可滚动页面末尾按钮，滚到底贴近手势区 | %d | 不阻断 |" % g2)
    out.append("| WL | 已标 `// inset-ok` 白名单跳过 | %d | — |" % wl_skip)
    out.append("")
    out.append("## 判定规则")
    out.append("")
    out.append("1. 站点：`Button/OutlinedButton/TextButton/FilledTonalButton`，位于 `bottomBar = { … }` "
               "内，或位于页面级 `Column` 的最后一项（含包着按钮的 `Row`）；")
    out.append("2. 加固：自站点到页面根 Composable 的祖先链上存在 `navigationBarsPadding()` / "
               "`WindowInsets.navigationBars` / `systemBarsPadding()` / `safeDrawing` / "
               "`padding(bottom = …)`；")
    out.append("3. **`Scaffold(` 只对 content 算加固，对 `bottomBar` 不算**（M3 Scaffold 不会给 "
               "bottomBar 加 inset）——这正是 F-34 的成因；")
    out.append("4. 白名单：目标行或上一行写 `// inset-ok: <理由>`。")
    out.append("")
    out.append("## 明细")
    out.append("")
    if not rows_by_file:
        out.append("_本次扫描 0 处命中。_")
    else:
        out.append("| 级别 | 文件 | 行 | 控件 | 容器 | 命中原因 |")
        out.append("|---|---|---|---|---|---|")
        for rel in sorted(rows_by_file):
            for r in sorted(rows_by_file[rel], key=lambda x: x["line"]):
                out.append("| %s | `%s` | %d | %s @L%d | %s | %s |" % (
                    r["level"], rel, r["line"], r["btn"], r["btn_line"],
                    r["container"] or "—", r["why"]))
    out.append("")
    out.append("## 已知盲区（本规则不覆盖，需人工过一眼）")
    out.append("")
    out.append("- **非 Material3 Button 家族的可点区域**：`EText(...).clickable {}` / `Modifier.clickable` "
               "的底部整行（例：`TerminalScreen.kt` 底部「快捷命令 / 输入模式」行）不在扫描面内；")
    out.append("- **对话框 / 弹层内按钮**：`AlertDialog` / `ModalBottomSheet` 等有自己的窗口，已跳过；")
    out.append("- **复用卡片组件**（函数名不以 `Screen`/`Page` 结尾）：不是页面级底部入口，已跳过；")
    out.append("- **列表项内按钮**（位于 `LazyColumn`/`LazyRow` 内）：位置随列表内容浮动，已跳过；")
    out.append("- 纯 XML/View 布局页面不在本规则范围内（本项目为 Compose 全接管）。")
    out.append("")
    out.append("## 复核方式")
    out.append("")
    out.append("```bash")
    out.append("python tools/lint-android-bottom-insets.py --list   # 只看不阻断")
    out.append("python tools/lint-android-bottom-insets.py          # CI/真机前硬闸（G1>0 → 退出码 1）")
    out.append("python tools/lint-android-bottom-insets.py --dir tools/lint-fixtures/android-bottom-insets"
               "   # 规则自测：F-34 修复前源码必须报 G1")
    out.append("```")
    os.makedirs(os.path.dirname(INVENTORY), exist_ok=True)
    io.open(INVENTORY, "w", encoding="utf-8", newline="\n").write("\n".join(out) + "\n")


if __name__ == "__main__":
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass
    sys.exit(main())
