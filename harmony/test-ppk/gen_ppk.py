#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""PuTTY PPK v2/v3 加密构造器（官方规格独立实现，与 Rust easyssh-ohos ppk.rs 交叉验证）。

规格来源：PuTTY 0.76 手册 AppendixC + sshpubk.c（ppk_save_sb / ssh2_ppk_derive_keys）。
- v2 KDF: key = SHA1(u32be(0)||pw)[:20] + SHA1(u32be(1)||pw)[:12]; IV = 16B 零;
  mackey = SHA1(b"putty-private-key-file-mac-key" + pw)
- v3 KDF: argon2(flavour, mem_KiB, passes, par, taglen=80, pw, salt, "", "")
  key=out[0:32], iv=out[32:48], mackey=out[48:80]
- MAC 输入 = string(algo)||string(encryption)||string(comment)||string(pub)||string(解密后全量明文含 pad)
  v2 MAC = HMAC-SHA1(mackey); v3 MAC = HMAC-SHA256(mackey)
- pad = SHA1(明文)[:pad_len]，补齐到 16B 倍数（PuTTY ppk_save_sb 口径）
"""
import base64
import hashlib
import hmac
import struct
import sys

from argon2.low_level import Type, hash_secret_raw

KEY_PATH = r"P:\Program Files (x86)\EasySSH\keys\id_ed25519_easyssh"
PASS = "HmPpk2026Test"
OUT_DIR = r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\test-ppk"


def parse_openssh_ed25519(pem_text):
    """解析 openssh-key-v1 容器（未加密）→ (seed32, pk32)。"""
    b64 = "".join(
        l for l in pem_text.splitlines()
        if l.strip() and not l.startswith("-----")
    )
    data = base64.b64decode(b64)
    assert data.startswith(b"openssh-key-v1\x00"), "not openssh-key-v1"
    pos = 15

    def rstr(d, p):
        n = struct.unpack(">I", d[p:p + 4])[0]
        return d[p + 4:p + 4 + n], p + 4 + n

    _, pos = rstr(data, pos)      # ciphername
    _, pos = rstr(data, pos)      # kdfname
    _, pos = rstr(data, pos)      # kdfoptions
    nkeys, = struct.unpack(">I", data[pos:pos + 4])
    assert nkeys == 1
    pos += 4
    _, pos = rstr(data, pos)      # public key blob
    body, pos = rstr(data, pos)   # private body
    # body = u32 checkint x2 + string(algo) + string(pk 32B) + string(seed||pk 64B)
    #        + string(comment) + pad（PuTTYgen 导出的 openssh-key-v1 ed25519 布局）
    p = 8
    _, p = rstr(body, p)          # algo name
    pk, p = rstr(body, p)         # 32B 公钥
    priv, p = rstr(body, p)       # 64B seed || pk
    assert len(pk) == 32 and len(priv) == 64, (len(pk), len(priv))
    seed = priv[:32]
    assert priv[32:64] == pk, "priv64 尾部与公钥不一致"
    return seed, pk


def put_str(b: bytes) -> bytes:
    return struct.pack(">I", len(b)) + b


def sha1(data: bytes) -> bytes:
    return hashlib.sha1(data).digest()


def derive_v2(pw: str):
    key = sha1(struct.pack(">I", 0) + pw.encode())[:20] + \
        sha1(struct.pack(">I", 1) + pw.encode())[:12]
    assert len(key) == 32
    iv = b"\x00" * 16
    mackey = sha1(b"putty-private-key-file-mac-key" + pw.encode())
    return key, iv, mackey


def derive_v3(pw: str, salt: bytes):
    out = hash_secret_raw(
        secret=pw.encode(), salt=salt, time_cost=3, memory_cost=8192,
        parallelism=1, hash_len=80, type=Type.ID)
    assert len(out) == 80
    return out[:32], out[32:48], out[48:80]


def aes256_cbc_encrypt(key: bytes, iv: bytes, data: bytes) -> bytes:
    from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
    enc = Cipher(algorithms.AES(key), modes.CBC(iv)).encryptor()
    return enc.update(data) + enc.finalize()


def pad_like_putty(plain: bytes) -> bytes:
    pad_len = 16 - (len(plain) % 16)
    return plain + sha1(plain)[:pad_len]


def b64_lines(data: bytes):
    b64 = base64.b64encode(data).decode()
    n = (len(data) + 47) // 48
    lines = [b64[i:i + 64] for i in range(0, len(b64), 64)]
    return n, "\n".join(lines) + "\n"


def build_ppk(version, algo, encryption, comment, pub_blob, padded_plain,
              cipher_bytes, mac_hex):
    pub_n, pub_b64 = b64_lines(pub_blob)
    priv_n, priv_b64 = b64_lines(cipher_bytes)
    head = f"PuTTY-User-Key-File-{version}: {algo}\nEncryption: {encryption}\nComment: {comment}\n"
    if version == 3 and encryption != "none":
        salt_hex = SALT.hex()
        head += (f"Key-Derivation: Argon2id\nArgon2-Memory: 8192\nArgon2-Passes: 3\n"
                 f"Argon2-Parallelism: 1\nArgon2-Salt: {salt_hex}\n")
    return (head + f"Public-Lines: {pub_n}\n{pub_b64}"
            f"Private-Lines: {priv_n}\n{priv_b64}Private-MAC: {mac_hex}\n")


def mac_v2(algo, encryption, comment, pub_blob, padded_plain, pw):
    mackey = derive_v2(pw)[2]
    d = put_str(algo.encode()) + put_str(encryption.encode()) + \
        put_str(comment.encode()) + put_str(pub_blob) + put_str(padded_plain)
    return hmac.new(mackey, d, hashlib.sha1).hexdigest()


def mac_v3(algo, encryption, comment, pub_blob, padded_plain, pw, salt):
    mackey = derive_v3(pw, salt)[2]
    d = put_str(algo.encode()) + put_str(encryption.encode()) + \
        put_str(comment.encode()) + put_str(pub_blob) + put_str(padded_plain)
    return hmac.new(mackey, d, hashlib.sha256).hexdigest()


SALT = bytes(range(0x10, 0x20))  # 测试固定 salt（真实文件为随机 16B）

def main():
    pem = open(KEY_PATH, "r", encoding="utf-8").read()
    seed, pk = parse_openssh_ed25519(pem)
    algo = "ssh-ed25519"
    pub_blob = put_str(b"ssh-ed25519") + put_str(pk)
    plain = put_str(seed)  # v2 私有块明文 = string(seed)
    print(f"seed={seed.hex()[:16]}.. pk={pk.hex()[:16]}.. plain_len={len(plain)}")

    # v2 加密
    padded = pad_like_putty(plain)
    key, iv, _ = derive_v2(PASS)
    enc = aes256_cbc_encrypt(key, iv, padded)
    mac = mac_v2(algo, "aes256-cbc", "enc-v2-py", pub_blob, padded, PASS)
    text = build_ppk(2, algo, "aes256-cbc", "enc-v2-py", pub_blob, padded, enc, mac)
    open(f"{OUT_DIR}\\hmtest-enc-v2.ppk", "w", encoding="utf-8", newline="\r\n").write(text)
    print("wrote hmtest-enc-v2.ppk", len(text), "chars")

    # v3 加密（Argon2id mem=8192KiB passes=3 par=1）
    padded3 = pad_like_putty(plain)
    key3, iv3, _ = derive_v3(PASS, SALT)
    enc3 = aes256_cbc_encrypt(key3, iv3, padded3)
    mac3 = mac_v3(algo, "aes256-cbc", "enc-v3-py", pub_blob, padded3, PASS, SALT)
    text3 = build_ppk(3, algo, "aes256-cbc", "enc-v3-py", pub_blob, padded3, enc3, mac3)
    open(f"{OUT_DIR}\\hmtest-enc-v3.ppk", "w", encoding="utf-8", newline="\r\n").write(text3)
    print("wrote hmtest-enc-v3.ppk", len(text3), "chars")

    # v2 未加密（官方 MAC 口径，passphrase=""）
    macp = mac_v2(algo, "none", "plain-v2-py", pub_blob, plain, "")
    textp = build_ppk(2, algo, "none", "plain-v2-py", pub_blob, plain, plain, macp)
    open(f"{OUT_DIR}\\hmtest-plain-v2.ppk", "w", encoding="utf-8", newline="\r\n").write(textp)
    print("wrote hmtest-plain-v2.ppk", len(textp), "chars")


if __name__ == "__main__":
    main()
