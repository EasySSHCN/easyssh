# -*- coding: utf-8 -*-
"""dev server shell(PTY) 路径自测：paramiko 客户端 invoke_shell。
区分因素：paramiko 客户端 OK 而 russh 挂 => russh/server 兼容；都挂 => server shell 实现 bug。"""
import sys
import time
import paramiko

c = paramiko.SSHClient()
c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
c.connect("127.0.0.1", port=2222, username="test", password="test123",
          timeout=10, allow_agent=False, look_for_keys=False)
print("AUTH OK")

ch = c.invoke_shell(term="xterm-256color", width=80, height=24)
time.sleep(1.5)
buf = b""
t0 = time.time()
while time.time() - t0 < 4:
    if ch.recv_ready():
        buf += ch.recv(4096)
    time.sleep(0.1)
print("SHELL BANNER:", buf.decode(errors="replace").replace("\r\n", "\\r\\n")[:120])

ch.send("whoami\n")
time.sleep(1.0)
buf2 = b""
t0 = time.time()
while time.time() - t0 < 3:
    if ch.recv_ready():
        buf2 += ch.recv(4096)
    time.sleep(0.1)
print("ECHO:", buf2.decode(errors="replace").replace("\r\n", "\\r\\n")[:120])
ch.close()
c.close()
print("SHELL-SELFTEST DONE")
