# -*- coding: utf-8 -*-
"""EasySSH 手机版内测用：本机 paramiko SSH server（免管理员，端口 2222）。
用途：双真机真连接链路测试（SSH 握手/口令认证/xterm 交互/SFTP 上传下载/断线重连）。
账号 test / test123。SFTP 根目录 = 本文件同目录 ftproot。
启动：python tools/dev-ssh-server.py [port]
"""
import os
import socket
import sys
import threading
import traceback

import paramiko
from paramiko import ServerInterface, SFTPServer
from paramiko.sftp_server import SFTPServer, SFTPServerInterface

HOST = "0.0.0.0"
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 2222
USER, PASS = "test", "test123"
FTROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "ftproot")
os.makedirs(FTROOT, exist_ok=True)
with open(os.path.join(FTROOT, "welcome.txt"), "w", encoding="utf-8") as f:
    f.write("EasySSH mobile integration test\nline2\nline3\n")
# 注意：本脚本每次启动都会重写 big.bin（os.urandom 随机块，测试夹具，非用户数据）。
# 因此 `git status` 里 tools/ftproot/big.bin 显示"已修改"属预期现象，还原用 git checkout -- 即可；
# 不要去查"谁改了它"（2026-12-13 夜里曾因此排查一轮，根因就是下面这两行）。
with open(os.path.join(FTROOT, "big.bin"), "wb") as f:
    f.write(os.urandom(512 * 1024))

PROMPT = b"root@test-host:~# "

print("[dev-ssh-server] generating host key (one-time)...", flush=True)
HOST_KEY = paramiko.RSAKey.generate(2048)
print("[dev-ssh-server] host key ready", flush=True)


class SshDemoServer(ServerInterface):
    def __init__(self):
        super().__init__()
        self.sftp_chanids = set()
        self.lock = threading.Lock()

    def get_allowed_auths(self, username):
        return "password"

    def check_auth_password(self, username, password):
        if username == USER and password == PASS:
            return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def check_channel_request(self, kind, chanid):
        return paramiko.OPEN_SUCCEEDED

    def check_channel_shell_request(self, channel):
        return True

    def check_channel_pty_request(self, channel, term, width, height,
                                  pixelwidth, pixelheight, modes):
        return True

    def check_channel_exec_request(self, channel, command):
        try:
            if command.startswith(b"echo "):
                out = command[5:] + b"\n"
            elif command.startswith(b"uname"):
                out = b"Linux test-host 5.15.0-generic #1 SMP x86_64 GNU/Linux\n"
            elif command == b"id":
                out = b"uid=0(root) gid=0(root) groups=0(root)\n"
            else:
                out = command + b"\n"
            channel.send(out)
            channel.send_exit_status(0)
            channel.close()
        except Exception:
            traceback.print_exc()
        return True

    def check_channel_subsystem_request(self, channel, name):
        if name == "sftp":
            with self.lock:
                self.sftp_chanids.add(channel.get_id())
            SFTPServer(channel, "sftp", FtpFace(channel))
            return True
        return False


class FtpFace(SFTPServerInterface):
    ROOT = FTROOT

    def _realpath(self, path):
        p = (path or "/").replace("\\", "/")
        if p.startswith("/"):
            p = p[1:]
        rp = os.path.abspath(os.path.join(self.ROOT, p))
        if not rp.startswith(os.path.abspath(self.ROOT)):
            rp = self.ROOT
        return rp

    def listdir(self, path):
        return os.listdir(self._realpath(path))

    def listdir_attr(self, path):
        rp = self._realpath(path)
        out = []
        try:
            for name in os.listdir(rp):
                st = os.stat(os.path.join(rp, name))
                out.append(SFTPAttributes.from_stat(st, name))
        except FileNotFoundError:
            pass
        return out

    def stat(self, path):
        return SFTPAttributes.from_stat(os.stat(self._realpath(path)))

    def lstat(self, path):
        return SFTPAttributes.from_stat(os.lstat(self._realpath(path)))

    def open(self, path, mode, pflags):
        rp = self._realpath(path)
        os.makedirs(os.path.dirname(rp), exist_ok=True)
        return open(rp, mode)

    def mkdir(self, path, attr):
        os.mkdir(self._realpath(path))
        return paramiko.SFTP_OK

    def rmdir(self, path):
        os.rmdir(self._realpath(path))
        return paramiko.SFTP_OK

    def remove(self, path):
        os.remove(self._realpath(path))
        return paramiko.SFTP_OK

    def rename(self, oldpath, newpath):
        os.rename(self._realpath(oldpath), self._realpath(newpath))
        return paramiko.SFTP_OK


def run_shell(chan):
    try:
        chan.send(b"EasySSH test server connected.\r\n")
        chan.send(PROMPT)
        buf = b""
        while True:
            data = chan.recv(4096)
            if not data:
                break
            buf += data
            while True:
                idx = -1
                for sep in (b"\r", b"\n"):
                    p = buf.find(sep)
                    if p >= 0 and (idx < 0 or p < idx):
                        idx = p
                if idx < 0:
                    break
                line, buf = buf[:idx], buf[idx + 1:]
                cmd = line.strip()
                if cmd == b"exit":
                    chan.send(b"bye\r\n")
                    chan.close()
                    return
                if cmd:
                    chan.send(cmd + b"\r\n")
                chan.send(PROMPT)
        chan.close()
    except Exception:
        traceback.print_exc()


def handle_client(sock, addr, server_ref):
    try:
        transport = paramiko.Transport(sock)
        transport.add_server_key(HOST_KEY)
        server = server_ref
        transport.start_server(server=server)
        while transport.is_active():
            chan = transport.accept(30)
            if chan is None:
                continue
            with server.lock:
                is_sftp = chan.get_id() in server.sftp_chanids
            if not is_sftp:
                threading.Thread(target=run_shell, args=(chan,), daemon=True).start()
    except Exception:
        traceback.print_exc()
    finally:
        try:
            sock.close()
        except Exception:
            pass


def main():
    lsock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    lsock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    lsock.bind((HOST, PORT))
    lsock.listen(64)
    server = SshDemoServer()
    print(f"[dev-ssh-server] listening on {HOST}:{PORT}  user={USER}  "
          f"sftproot={FTROOT}", flush=True)
    while True:
        sock, addr = lsock.accept()
        threading.Thread(target=handle_client, args=(sock, addr, server),
                         daemon=True).start()


if __name__ == "__main__":
    main()
