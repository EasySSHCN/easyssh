# -*- coding: utf-8 -*-
"""F-27：onSftpLocalList 里 mkdirSync 未捕获 → 目录已存在时抛 'File exists' → 列本地永远失败。
改为 try/catch 包裹，不阻断 listFileSync。"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\TerminalPage.ets")
src = io.open(p, encoding="utf-8").read()
orig = src

# 定位 onSftpLocalList 函数体
i = src.find("private onSftpLocalList(): void {")
if i < 0:
    raise SystemExit("onSftpLocalList not found")
j = src.find("const names: string[] = fileIo.listFileSync(dir);", i)
if j < 0:
    raise SystemExit("listFileSync not found")
# 在函数体内、listFileSync 之前，替换第一个未包裹的 mkdirSync
seg_start = i
seg = src[seg_start:j]
old_line = "fileIo.mkdirSync(dir, true);"
k = seg.rfind(old_line)
if k < 0:
    raise SystemExit("mkdirSync not found in segment")

prefix = seg[:k]
# 检查是否已被 try 包裹（上一行是 try {）
before = prefix.rstrip()
already = before.endswith("try {")
if already:
    print("already wrapped; no change")
else:
    indent = "      "
    new_block = ("try {\n" + indent + "  fileIo.mkdirSync(dir, true);\n" + indent +
                 "} catch (e) {\n" + indent + "  // F-27：目录已存在时 mkdirSync 会抛 File exists，不能让它打断列目录\n" +
                 indent + "  hilog.warn(0, TAG, 'mkdir sftp dir: %{public}s', (e as Error).message);\n" + indent + "}\n" + indent)
    seg_new = prefix + new_block
    src = src[:seg_start] + seg_new + src[j:]
    io.open(p, "w", encoding="utf-8", newline="").write(src)
    print("patched")

print("changed:", src != orig)
