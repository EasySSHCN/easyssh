# -*- coding: utf-8 -*-
"""F-23 续：上传成功文案同样处理（bytes==0 表示已入队，不看字节）。"""
import io, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\TerminalPage.ets")
src = io.open(p, encoding="utf-8").read()

pairs = [
    ("        this.sftpStatus = `\u2714 ${t('sftp.uploadDone')} ${parts[2]}B \u2192 ${parts[1]}`;",
     "        this.sftpStatus = parts[2] === '0'\n"
     "          ? `\u2714 ${t('sftp.uploadDone')} \u2192 ${parts[1]}\uff08\u8fdb\u5ea6\u89c1\u300c\u4f20\u8f93\u300d\u9875\uff09`\n"
     "          : `\u2714 ${t('sftp.uploadDone')} ${parts[2]}B \u2192 ${parts[1]}`;"),
]

hits = 0
for old, new in pairs:
    c = src.count(old)
    hits += c
    if c:
        src = src.replace(old, new)

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("patched:", hits)
