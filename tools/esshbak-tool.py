#!/usr/bin/env python3
"""esshbak-tool: 离线读写 EasySSH `.esshbak` 信封（仅用于本地测试/取证）。

格式（src-tauri/src/backup_sync.rs）：
  magic "ESSHBAK1" | u32le commentLen | comment | u32le wrapLen | wrap:v3 string | u32le encLen | enc:v1 string
  wrap:v3 = <salt_b64>:<iv_b64>:<tag_b64>:<ct_b64>  Argon2id(m=64MiB,t=3,p=1) → KEK → AES-256-GCM 包裹的 32B DEK
  enc:v1  = <iv_b64>:<tag_b64>:<ct_b64>            同一 DEK 的 AES-256-GCM(payload JSON)

用法：
  python esshbak-tool.py info  <in.esshbak>
  python esshbak-tool.py open  <in.esshbak> <passphrase> [out.json]
  python esshbak-tool.py seal  <payload.json> <passphrase> <out.esshbak> [comment_file]
  python esshbak-tool.py touch <in.esshbak> <passphrase> <out.esshbak> <session_key> [name]
"""
import base64
import struct
import sys
import json

from argon2.low_level import hash_secret_raw, Type
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

MAGIC = b"ESSHBAK1"
DEFAULT_COMMENT = (
    "EasySSH config package v1\n"
    "layout: magic(8) | u32le commentLen | comment | u32le wrapLen | wrap:v3 string | u32le encLen | enc:v1 string\n"
    "wrap:v3 = Argon2id(m=64MiB,t=3,p=1) passphrase -> KEK, AES-256-GCM wrapped random 32B package DEK (salt 16B random, in-package)\n"
    "enc:v1  = AES-256-GCM(payload JSON) with that DEK (nonce 12B random)\n"
    "NOTE: keys/ directory is intentionally NOT packaged (DPAPI machine-bound, not migratable)."
)
U32 = "<I"


def read_u32(b, off):
    return struct.unpack(U32, b[off:off + 4])[0], off + 4


def parse(b):
    if b[:8] != MAGIC:
        raise SystemExit("bad magic")
    n, off = read_u32(b, 8)
    comment = b[off:off + n]
    off += n
    w, off = read_u32(b, off)
    wrap = b[off:off + w].decode()
    off += w
    e, off = read_u32(b, off)
    enc = b[off:off + e].decode()
    off += e
    return comment, wrap, enc


def kek_from(passphrase, salt):
    return hash_secret_raw(
        secret=passphrase.encode(), salt=salt,
        time_cost=3, memory_cost=64 * 1024, parallelism=1,
        hash_len=32, type=Type.ID,
    )


def unwrap_dek(wrap, passphrase):
    parts = wrap.split(":")
    if len(parts) != 6 or parts[0] != "wrap" or parts[1] != "v3":
        raise SystemExit("unsupported wrap: " + wrap[:20])
    salt = base64.b64decode(parts[2])
    iv = base64.b64decode(parts[3])
    tag = base64.b64decode(parts[4])
    ct = base64.b64decode(parts[5])
    kek = kek_from(passphrase, salt)
    return AESGCM(kek).decrypt(iv, ct + tag, None)


def wrap_dek(dek, passphrase):
    import os
    salt = os.urandom(16)
    iv = os.urandom(12)
    kek = kek_from(passphrase, salt)
    out = AESGCM(kek).encrypt(iv, dek, None)
    ct, tag = out[:-16], out[-16:]
    return "wrap:v3:%s:%s:%s:%s" % (
        base64.b64encode(salt).decode(),
        base64.b64encode(iv).decode(),
        base64.b64encode(tag).decode(),
        base64.b64encode(ct).decode(),
    )


def decrypt_payload(enc, dek):
    parts = enc.split(":")
    if len(parts) != 5 or parts[0] != "enc" or parts[1] != "v1":
        raise SystemExit("unsupported enc: " + enc[:20])
    iv = base64.b64decode(parts[2])
    tag = base64.b64decode(parts[3])
    ct = base64.b64decode(parts[4])
    return AESGCM(dek).decrypt(iv, ct + tag, None).decode()


def encrypt_payload(payload_json, dek):
    import os
    iv = os.urandom(12)
    out = AESGCM(dek).encrypt(iv, payload_json.encode(), None)
    ct, tag = out[:-16], out[-16:]
    return "enc:v1:%s:%s:%s" % (
        base64.b64encode(iv).decode(),
        base64.b64encode(tag).decode(),
        base64.b64encode(ct).decode(),
    )


def build(comment, wrap, enc):
    out = bytearray()
    out += MAGIC
    out += struct.pack(U32, len(comment))
    out += comment
    out += struct.pack(U32, len(wrap))
    out += wrap.encode()
    out += struct.pack(U32, len(enc))
    out += enc.encode()
    return bytes(out)


def cmd_info(path):
    b = open(path, "rb").read()
    comment, wrap, enc = parse(b)
    print("bytes=%d" % len(b))
    print("comment=%d bytes" % len(comment))
    print("wrap=%s..." % wrap[:24])
    print("enc=%s..." % enc[:24])


def cmd_open(path, passphrase, out=None):
    b = open(path, "rb").read()
    _, wrap, enc = parse(b)
    dek = unwrap_dek(wrap, passphrase)
    payload = decrypt_payload(enc, dek)
    if out:
        open(out, "w", encoding="utf-8", newline="\n").write(payload)
        print("wrote", out, len(payload), "bytes")
    else:
        print(payload)


def cmd_seal(payload_path, passphrase, out_path, comment_path=None):
    import os
    payload = open(payload_path, "r", encoding="utf-8").read()
    comment = open(comment_path, "r", encoding="utf-8").read().encode() if comment_path else DEFAULT_COMMENT.encode()
    dek = os.urandom(32)
    wrap = wrap_dek(dek, passphrase)
    enc = encrypt_payload(payload, dek)
    data = build(comment, wrap, enc)
    open(out_path, "wb").write(data)
    print("wrote", out_path, len(data), "bytes")


def cmd_touch(path, passphrase, out_path, session_key, new_name=None):
    """把某个 session 的 updatedAt 提到「现在」（远端变更），可选改名，然后重新封装。"""
    import os
    import time
    b = open(path, "rb").read()
    comment, wrap, enc = parse(b)
    dek = unwrap_dek(wrap, passphrase)
    payload = json.loads(decrypt_payload(enc, dek))

    def walk(obj, hits):
        if isinstance(obj, dict):
            key = None
            if "host" in obj:
                host = obj.get("host")
                port = obj.get("port") or 22
                user = obj.get("username") or obj.get("user") or ""
                if host:
                    key = "%s:%s:%s" % (host, port, user)
            if key == session_key:
                obj["updatedAt"] = int(time.time())
                if new_name:
                    obj["name"] = new_name
                hits.append(key)
            for v in obj.values():
                walk(v, hits)
        elif isinstance(obj, list):
            for v in obj:
                walk(v, hits)

    hits = []
    walk(payload, hits)
    if not hits:
        print("WARN: session key not found:", session_key)
    else:
        print("touched", len(hits), "record(s) for", session_key)

    new_enc = encrypt_payload(json.dumps(payload, ensure_ascii=False), dek)
    open(out_path, "wb").write(build(comment, wrap, new_enc))
    print("wrote", out_path, os.path.getsize(out_path), "bytes")


def main(argv):
    if len(argv) < 2:
        print(__doc__)
        return 2
    cmd = argv[1]
    if cmd == "info":
        cmd_info(argv[2])
    elif cmd == "open":
        cmd_open(argv[2], argv[3], argv[4] if len(argv) > 4 else None)
    elif cmd == "seal":
        cmd_seal(argv[2], argv[3], argv[4], argv[5] if len(argv) > 5 else None)
    elif cmd == "touch":
        cmd_touch(argv[2], argv[3], argv[4], argv[5], argv[6] if len(argv) > 6 else None)
    else:
        print("unknown cmd", cmd)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
