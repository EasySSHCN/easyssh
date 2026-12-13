# -*- coding: utf-8 -*-
"""F-23 修复：TransferHub 入队后返回 bytes=0，界面不该显示「0B」。
把下载/上传成功文案改为：bytes==0 时显示「进度见传输页」。
"""
import io, sys, os

p = os.path.join(r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH",
                 r"harmony\entry\src\main\ets\pages\TerminalPage.ets")
src = io.open(p, encoding="utf-8").read()

old_dl = "        this.sftpStatus = `\u2714 ${t('sftp.done')} ${parts[2]}B \u00b7 ${t('sftp.savedTo')} ${parts[1]}`;"
new_dl = ("        this.sftpStatus = parts[2] === '0'\n"
          "          ? `\u2714 ${t('sftp.done')} \u00b7 ${t('sftp.savedTo')} ${parts[1]}\uff08\u8fdb\u5ea6\u89c1\u300c\u4f20\u8f93\u300d\u9875\uff09`\n"
          "          : `\u2714 ${t('sftp.done')} ${parts[2]}B \u00b7 ${t('sftp.savedTo')} ${parts[1]}`;")

n1 = src.count(old_dl)
src = src.replace(old_dl, new_dl)

# 上传成功文案（结构相同，parts[2] 同为字节数）
old_ul_guess = src.count("${parts[2]}B")
print("download-pattern hits:", n1)
print("remaining '${parts[2]}B' occurrences:", old_ul_guess)

io.open(p, "w", encoding="utf-8", newline="").write(src)
print("written:", p)
