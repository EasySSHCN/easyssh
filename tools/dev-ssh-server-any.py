# -*- coding: utf-8 -*-
"""EasySSH 内测用 asyncssh 测试服务器（替代 paramiko 版）：shell 回显 + 真实 SFTP。
账号 test / test123；SFTP 根 = tools/ftproot。端口 2222。
"""
import asyncio
import os
import sys

import asyncssh

HOST = "0.0.0.0"
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 22222
USER, PASSWORD = "test", "test123"
BASE = os.path.dirname(os.path.abspath(__file__))
FTROOT = os.path.join(BASE, "ftproot")
os.makedirs(FTROOT, exist_ok=True)
for name, payload in (
    ("welcome.txt", "EasySSH mobile integration test\nline2\nline3\n"),
    ("big.bin", os.urandom(512 * 1024)),
):
    p = os.path.join(FTROOT, name)
    if not os.path.exists(p):
        with open(p, "wb") as f:
            f.write(payload if isinstance(payload, bytes) else payload.encode())

PROMPT = "root@test-host:~# "


class TestSSHServer(asyncssh.SSHServer):
    def begin_auth(self, username):
        return True

    def password_auth_supported(self):
        return True

    def validate_password(self, username, password):
        # AUTH-ATTEMPT: 记录尝试（本地测试用，便于判定"口令被多录/少录"）
        try:
            ok = (username == USER and password == PASSWORD)
            print(f"[AUTH-ATTEMPT] user={username!r} pass={password!r} len={len(password)} ok={ok}", flush=True)
            return ok
        except Exception as e:
            print(f"[AUTH-ATTEMPT] error {e}", flush=True)
            return False


async def handle_session(process):
    """交互 shell：回显输入行并回 prompt（dev server 行为）。"""
    process.stdout.write(b"EasySSH test server connected.\r\n")
    process.stdout.write(PROMPT.encode())
    try:
        while True:
            try:
                line = await process.stdin.readline()
            except (asyncssh.TerminalSizeChangedError, OSError):
                break
            if not line:
                # EOF（部分客户端重连后 stdin 会瞬时 EOF）：保持会话存活交给客户端关闭，
                # 不主动 exit（否则 "remote exited with code 0" → 客户端断→重连死循环）
                await asyncio.sleep(3600)
                break
            cmd = line.rstrip("\r\n")
            if cmd.strip() == "exit":
                process.stdout.write(b"bye\r\n")
                break
            process.stdout.write((cmd + "\r\n" + PROMPT).encode())
    except Exception:
        pass
    finally:
        try:
            process.exit(0)
        except Exception:
            pass


async def main():
    key_path = os.path.join(BASE, "dev-ssh-host-key")
    if not os.path.exists(key_path):
        key = asyncssh.generate_private_key("ssh-rsa", key_size=2048)
        with open(key_path, "wb") as f:
            f.write(key.export_private_key())
        print("[asyncssh] generated host key", flush=True)
    await asyncssh.create_server(
        TestSSHServer,
        HOST,
        PORT,
        server_host_keys=[key_path],
        process_factory=handle_session,
        sftp_factory=lambda chan: asyncssh.SFTPServer(chan, chroot=FTROOT),
        encoding=None,
    )
    print(f"[asyncssh] listening on {HOST}:{PORT} user={USER} sftproot={FTROOT}", flush=True)
    await asyncio.Event().wait()


if __name__ == "__main__":
    asyncio.run(main())
