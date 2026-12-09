#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从生成的 PPK 向量产出 Rust 交叉验证测试片段（追加进 ppk.rs tests）。"""
import io

BASE = r"B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\test-ppk"
NAMES = [
    ("hmtest-enc-v2.ppk", "ppk_cross_v2_encrypted_accepted", True),
    ("hmtest-enc-v3.ppk", "ppk_cross_v3_encrypted_accepted", True),
    ("hmtest-plain-v2.ppk", "ppk_cross_v2_plain_accepted", False),
]

out = io.StringIO()
for fn, testname, encrypted in NAMES:
    text = io.open(BASE + "\\" + fn, encoding="utf-8", newline="").read()
    assert '"#' not in text
    out.write("\n")
    out.write("    /// 交叉验证：Python 独立实现（官方规格第二实现方，gen_ppk.py）构造的真实部署密钥 PPK。\n")
    out.write("    #[test]\n")
    out.write(f"    fn {testname}() {{\n")
    out.write(f"        let text = r#\"{text}\"#;\n")
    if encrypted:
        out.write('        let kp = parse_to_keypair(text, Some("HmPpk2026Test")).expect("Python 交叉向量应解密通过");\n')
    else:
        out.write('        let kp = parse_to_keypair(text, None).expect("Python 交叉未加密向量应通过");\n')
    out.write('        assert_eq!(kp.name(), "ssh-ed25519");\n')
    out.write("    }\n")

io.open(BASE + "\\cross_tests.rs.snippet", "w", encoding="utf-8", newline="\n").write(out.getvalue())
print("snippet written, tests:", len(NAMES))
