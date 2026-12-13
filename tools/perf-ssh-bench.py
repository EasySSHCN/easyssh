#!/usr/bin/env python
"""perf-ssh-bench.py — loopback SSH 协议层基线（纯 Python 客户端，不涉及被测 Windows 端）

对 127.0.0.1:<port> 上的 mock sshd 测三条：
  connect_ms  : 建连+认证耗时
  list1000_ms : 列举含 1000 个条目的目录耗时
  upload_mbps : 上传 <mb> MB 的吞吐

输出一行 JSON，供 scripts/perf-baseline.ps1 解析。
用法： python tools/perf-ssh-bench.py [--port 2222] [--user test] [--pass test123] [--mb 64]
"""
import argparse, json, os, time, sys

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=2222)
    ap.add_argument("--user", default="test")
    ap.add_argument("--password", default="test123")
    ap.add_argument("--mb", type=int, default=64)
    ap.add_argument("--list-dir", default="perf1000")
    a = ap.parse_args()

    import paramiko
    out = {"connect_ms": None, "list1000_ms": None, "upload_mbps": None, "errors": []}

    t0 = time.perf_counter()
    c = paramiko.SSHClient()
    c.set_missing_host_key_policy(paramiko.AutoAddPolicy())
    try:
        c.connect(a.host, port=a.port, username=a.user, password=a.password,
                  look_for_keys=False, allow_agent=False, timeout=10, banner_timeout=10)
    except Exception as e:
        out["errors"].append("connect: %s" % e)
        print(json.dumps(out)); return 1
    out["connect_ms"] = round((time.perf_counter() - t0) * 1000, 1)

    # 列举 1000 项
    try:
        t0 = time.perf_counter()
        sftp = c.open_sftp()
        n = len(sftp.listdir(a.list_dir))
        out["list1000_ms"] = round((time.perf_counter() - t0) * 1000, 1)
        out["list_count"] = n
    except Exception as e:
        out["errors"].append("list: %s" % e)

    # 上传吞吐（本地生成随机块，流式写入）
    try:
        blob = os.urandom(1024 * 1024)
        t0 = time.perf_counter()
        with sftp.open("/perf-upload.bin", "wb") as f:
            for _ in range(a.mb):
                f.write(blob)
        dt = time.perf_counter() - t0
        out["upload_mbps"] = round(a.mb / dt, 2) if dt > 0 else None
    except Exception as e:
        out["errors"].append("upload: %s" % e)

    try:
        c.close()
    except Exception:
        pass
    print(json.dumps(out))
    return 0

if __name__ == "__main__":
    sys.exit(main())
