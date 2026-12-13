# -*- coding: utf-8 -*-
"""dev-ssh-server 自测：paramiko 客户端 exec + sftp 各跑一轮。"""
import sys
import paramiko

host, port, user, pw = "127.0.0.1", 2222, "test", "test123"

c = paramiko.SSHClient()
c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
c.connect(host, port=port, username=user, password=pw, timeout=10,
          allow_agent=False, look_for_keys=False)
_, out, err = c.exec_command("echo exec-ok", timeout=10)
print("EXEC OUT:", out.read().decode(errors="replace").strip())
_, out2, _ = c.exec_command("uname", timeout=10)
print("EXEC OUT2:", out2.read().decode(errors="replace").strip())

s = c.open_sftp()
names = sorted(n.filename for n in s.listdir_attr("/"))
print("SFTP LS:", names)
data = s.open("/welcome.txt").read().decode(errors="replace")
print("SFTP READ head:", data.splitlines()[0])
with s.open("/upload-test.txt", "w") as f:
    f.write("uploaded-from-paramiko\n")
print("SFTP WRITE ok, size:", s.stat("/upload-test.txt").st_size)
s.close()
c.close()
print("ALL SELFTEST PASS")
