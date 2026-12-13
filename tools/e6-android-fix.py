# -*- coding: utf-8 -*-
"""修 E6 安卓接线：对话框误插到 NavHost builder，移入 tab Column 的 composable 作用域内。"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"android\app\src\main\java\cn\easyssh\app\ui\EasySSHNav.kt")
lines = io.open(p, encoding="utf-8").read().split("\n")

# 1) 找到误插块（以 'if (scanOpen) {' 开始，到其闭合 '        }' 结束）
start = None
for i, l in enumerate(lines):
    if l.strip() == "if (scanOpen) {" and i > 250:
        start = i
        break
if start is None:
    raise SystemExit("scanOpen block not found")

# 向上匹配缩进：块以 8 空格缩进开头？ 实际是 '        if (scanOpen) {'
depth = 0
end = None
for i in range(start, len(lines)):
    depth += lines[i].count("{") - lines[i].count("}")
    if depth == 0:
        end = i
        break
block = lines[start:end + 1]
del lines[start:end + 1]

# 2) 找到 when(tab) 的结束（缩进 12 的 '}'），在其后插入对话框
w = None
for i, l in enumerate(lines):
    if "when (tab) {" in l:
        w = i
        break
close = None
for i in range(w, min(w + 80, len(lines))):
    if lines[i].rstrip() == "            }":
        close = i
        break

block_txt = "\n".join(["    " + x for x in block])  # 增加一级缩进（12 → 16 空间内）
lines.insert(close + 1, block_txt)

io.open(p, "w", encoding="utf-8", newline="").write("\n".join(lines))
print("moved dialog into tab composable; block lines =", len(block))
