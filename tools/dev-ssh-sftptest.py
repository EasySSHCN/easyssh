# -*- coding: utf-8 -*-
"""对照测试 dev server 的 SFTP 子系统：paramiko sftp 客户端能否列出根目录。"""
import paramiko

c = paramiko.SSHClient()
c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
c.connect("127.0.0.1", port=2222, username="test", password="test123",
          timeout=8, allow_agent=False, look_for_keys=False)
print("AUTH OK")
try:
    s = c.open_sftp()
    print("SFTP CHANNEL OK")
    names = [f.filename for f in s.listdir_attr("/")]
    print("LISTDIR:", names)
    s.close()
except Exception as e:
    print("SFTP FAILED:", type(e).__name__, str(e)[:300])
finally:
    c.close()
print("DONE")
