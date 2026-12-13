//! W2 私钥认证：PuTTY .ppk 直读（v2/v3，未加密 + 口令加密 aes256-cbc）→ russh KeyPair。
//! 逻辑复用桌面版 v5.2.0/F-R10-14（src-tauri/src/ppk.rs），HarmonyOS 侧裁剪：
//! 去掉文件导入/写出层，保留 文本解析 + MAC 校验 + 加密解密 + v2 容器重组 + decode_secret_key。
//!
//! 格式规格（PuTTY 0.76 手册 AppendixC + sshpubk.c）：
//! - v3 未加密：Private-Lines base64 拼接后即 openssh-key-v1 容器原始字节
//! - v2 未加密：私有块是 PuTTY 自有 wire 编码（无 checkint/comment），
//!   按算法逐字段解析后重新拼装标准 openssh-key-v1 容器
//! - v2 加密（Encryption: aes256-cbc，PuTTY 0.52-0.74 口径）：
//!   cipherkey[0..20) = SHA1(u32be(0) || passphrase)
//!   cipherkey[20..32) = SHA1(u32be(1) || passphrase)[0..12]
//!   iv = 16 字节全零
//!   mackey = SHA1("putty-private-key-file-mac-key" || passphrase)（20B）
//!   MAC = HMAC-SHA1(mackey, 5 段拼接)
//! - v3 加密（Key-Derivation: Argon2id/Argon2i/Argon2d，PuTTY 0.75+）：
//!   Argon2(flavour, mem_KiB, passes, parallelism, taglen=80, pw, salt, secret="", ad="")
//!   key = out[0..32]，iv = out[32..48]，mackey = out[48..80]（32B）
//!   MAC = HMAC-SHA256(mackey, 5 段拼接)
//! - 5 段 MAC 输入 = string(算法名) || string(Encryption 值) || string(Comment) ||
//!   string(公钥 blob) || string(解密后私有块全量，含随机填充——解密端不剥 pad)
//! - 加密私有块按 16B 块对齐，PuTTYgen 以 SHA1(明文) 前缀作填充；解密后按 wire
//!   结构自然结束，填充忽略
//! - 未加密 MAC 双校验：官方算法优先（真实 PuTTYgen 文件），旧实现（固定字符串
//!   key + 三段输入，v2/v3 历史自构造向量）兜底

use base64::Engine as _;
use hmac::{Hmac, Mac};
use russh_keys::key::KeyPair;
use sha2::{Digest, Sha256};
type HmacSha256 = Hmac<Sha256>;
type HmacSha1 = Hmac<sha1::Sha1>;

const MAC_KEY_PREFIX_V2: &[u8] = b"putty-private-key-file-mac-key";

/// 输入文本是否为 PuTTY PPK（供 ssh_connect 密钥认证入口自动分派）
pub fn looks_like_ppk(text: &str) -> bool {
    text.contains("PuTTY-User-Key-File-2:") || text.contains("PuTTY-User-Key-File-3:")
}

#[derive(Debug)]
struct PpkFile {
    version: u32,           // 2 或 3
    algo: String,           // 头部声明的算法名（如 ssh-ed25519）
    #[allow(dead_code)]
    comment: String,
    encryption: String,     // "none" | "aes256-cbc"
    kdf: String,            // v3: "none" | "Argon2id" | "Argon2i" | "Argon2d"
    argon2_mem: Option<u32>,
    argon2_passes: Option<u32>,
    argon2_parallelism: Option<u32>,
    argon2_salt: Option<Vec<u8>>,
    public_blob: Vec<u8>,   // SSH wire 公钥 blob（含算法名长度前缀）
    private_bytes: Vec<u8>, // v2 未加密=PuTTY 私有块明文；v3 未加密=openssh-key-v1 容器原始字节；
                            // 加密时为密文（解密后语义同上）
    mac: Vec<u8>,
}

/// 解析 PPK 头/公钥块/私钥块/MAC（不校验 MAC、不解密）
fn parse_ppk_text(text: &str) -> Result<PpkFile, String> {
    let mut version = 0u32;
    let mut algo = String::new();
    let mut comment = String::new();
    let mut encryption = String::from("none");
    let mut kdf = String::from("none");
    let mut argon2_mem: Option<u32> = None;
    let mut argon2_passes: Option<u32> = None;
    let mut argon2_parallelism: Option<u32> = None;
    let mut argon2_salt: Option<Vec<u8>> = None;
    let mut mac = String::new();
    let mut public_b64 = String::new();
    let mut private_b64 = String::new();

    let mut lines = text.lines().map(|l| l.trim_end()).peekable();
    // 第一段：头字段（Key: Value），遇到 Public-Lines 结束
    while let Some(line) = lines.next() {
        if line.is_empty() {
            continue;
        }
        let (k, v) = line
            .split_once(':')
            .ok_or_else(|| "KEY_DECODE|不是有效的 PuTTY .ppk 文件(缺少 Key: Value 头字段)".to_string())?;
        let k = k.trim();
        let v = v.trim();
        match k {
            "PuTTY-User-Key-File-2" => {
                version = 2;
                algo = v.to_string();
            }
            "PuTTY-User-Key-File-3" => {
                version = 3;
                algo = v.to_string();
            }
            "Encryption" => encryption = v.to_string(),
            "Comment" => comment = v.to_string(),
            "Key-Derivation" => kdf = v.to_string(),
            "Argon2-Memory" => {
                argon2_mem = Some(v.parse().map_err(|_| {
                    format!("KEY_DECODE|Argon2-Memory 不是合法十进制整数: {v}")
                })?);
            }
            "Argon2-Passes" => {
                argon2_passes = Some(v.parse().map_err(|_| {
                    format!("KEY_DECODE|Argon2-Passes 不是合法十进制整数: {v}")
                })?);
            }
            "Argon2-Parallelism" => {
                argon2_parallelism = Some(v.parse().map_err(|_| {
                    format!("KEY_DECODE|Argon2-Parallelism 不是合法十进制整数: {v}")
                })?);
            }
            "Argon2-Salt" => {
                argon2_salt = Some(hex_decode(v).ok_or_else(|| {
                    format!("KEY_DECODE|Argon2-Salt 不是合法 hex: {v}")
                })?);
            }
            "Public-Lines" => {
                collect_b64_lines(&mut lines, v, &mut public_b64)?;
                break; // 公钥块之后进入第二段
            }
            _ => {} // 未知头字段(如 v3 的 Source/Generation)忽略
        }
    }
    // 第二段：Private-Lines + Private-MAC
    let mut saw_private = false;
    while let Some(line) = lines.next() {
        if line.is_empty() {
            continue;
        }
        if let Some((k, v)) = line.split_once(':') {
            match k.trim() {
                "Private-Lines" => {
                    collect_b64_lines(&mut lines, v, &mut private_b64)?;
                    saw_private = true;
                }
                "Private-MAC" => mac = v.trim().replace(' ', "").to_string(),
                _ => {}
            }
        }
    }
    if version == 0 || algo.is_empty() {
        return Err("KEY_DECODE|不是有效的 PuTTY .ppk 文件(缺少 PuTTY-User-Key-File-2/-3 头)".to_string());
    }
    if !saw_private || public_b64.is_empty() {
        return Err("KEY_DECODE|.ppk 文件不完整(缺少 Public-Lines/Private-Lines 数据块)".to_string());
    }
    if version == 3 && encryption != "none" && kdf == "none" {
        return Err("KEY_DECODE|.ppk v3 加密文件缺少 Key-Derivation 头字段".to_string());
    }
    let b64e = base64::engine::general_purpose::STANDARD;
    let public_blob = b64e
        .decode(public_b64.trim())
        .map_err(|e| format!("KEY_DECODE|.ppk 公钥块 base64 解码失败: {e}"))?;
    let private_bytes = b64e
        .decode(private_b64.trim())
        .map_err(|e| format!("KEY_DECODE|.ppk 私钥块 base64 解码失败: {e}"))?;
    let mac = hex_decode(&mac).ok_or("KEY_DECODE|.ppk Private-MAC 不是合法 hex")?;
    Ok(PpkFile {
        version,
        algo,
        comment,
        encryption,
        kdf,
        argon2_mem,
        argon2_passes,
        argon2_parallelism,
        argon2_salt,
        public_blob,
        private_bytes,
        mac,
    })
}

/// 按 "Public-Lines: N" 的 N 收集接下来 N 行 base64
fn collect_b64_lines<I, S>(lines: &mut std::iter::Peekable<I>, n_str: &str, out: &mut String) -> Result<(), String>
where
    I: Iterator<Item = S>,
    S: AsRef<str>,
{
    let n: usize = n_str
        .trim()
        .parse()
        .map_err(|_| format!("KEY_DECODE|PPK 块行数不是数字: {n_str}"))?;
    for _ in 0..n {
        let l = lines.next().ok_or("KEY_DECODE|PPK 文件在数据块中途结束")?;
        out.push_str(l.as_ref().trim());
    }
    Ok(())
}

fn hex_decode(s: &str) -> Option<Vec<u8>> {
    let s = s.trim();
    if s.len() % 2 != 0 || !s.chars().all(|c| c.is_ascii_hexdigit()) {
        return None;
    }
    (0..s.len() / 2)
        .map(|i| u8::from_str_radix(&s[i * 2..i * 2 + 2], 16).ok())
        .collect()
}

/* ---------- 口令派生（PuTTY sshpubk.c ssh2_ppk_derive_keys 官方口径） ---------- */

fn sha1_of(prefix: &[u8], passphrase: &[u8]) -> [u8; 20] {
    let mut h = sha1::Sha1::new();
    h.update(prefix);
    h.update(passphrase);
    h.finalize().into()
}

/// PPK v2（PuTTY 0.52-0.74）：SHA1 计数器链派生 cipherkey；IV 全零；
/// MAC key = SHA1(prefix || passphrase)。
fn derive_v2_keys(passphrase: &str) -> ([u8; 32], [u8; 16], [u8; 20]) {
    let mut key = [0u8; 32];
    key[..20].copy_from_slice(&sha1_of(&0u32.to_be_bytes(), passphrase.as_bytes()));
    let h1 = sha1_of(&1u32.to_be_bytes(), passphrase.as_bytes());
    key[20..].copy_from_slice(&h1[..12]);
    let iv = [0u8; 16];
    let mackey = sha1_of(MAC_KEY_PREFIX_V2, passphrase.as_bytes());
    (key, iv, mackey)
}

/// PPK v3（PuTTY 0.75+）：Argon2 派生 80 字节 = key32 || iv16 || mackey32。
fn derive_v3_keys(ppk: &PpkFile, passphrase: &str) -> Result<([u8; 32], [u8; 16], [u8; 32]), String> {
    use argon2::{Algorithm, Argon2, Params, Version};
    let flavour = match ppk.kdf.as_str() {
        "Argon2id" => Algorithm::Argon2id,
        "Argon2i" => Algorithm::Argon2i,
        "Argon2d" => Algorithm::Argon2d,
        other => {
            return Err(format!(
                "KEY_DECODE|不支持的 .ppk v3 KDF: {other}(仅支持 Argon2id/Argon2i/Argon2d)"
            ))
        }
    };
    let mem = ppk.argon2_mem.ok_or("KEY_DECODE|加密 v3 .ppk 缺少 Argon2-Memory")?;
    let passes = ppk.argon2_passes.ok_or("KEY_DECODE|加密 v3 .ppk 缺少 Argon2-Passes")?;
    let par = ppk.argon2_parallelism.ok_or("KEY_DECODE|加密 v3 .ppk 缺少 Argon2-Parallelism")?;
    let salt = ppk.argon2_salt.clone().ok_or("KEY_DECODE|加密 v3 .ppk 缺少 Argon2-Salt")?;
    if salt.is_empty() {
        return Err("KEY_DECODE|加密 v3 .ppk Argon2-Salt 为空".to_string());
    }
    // 官方规格：taglen = cipher key 32 + iv 16 + mac key 32 = 80 字节
    let params = Params::new(mem, passes, par, Some(80))
        .map_err(|e| format!("KEY_DECODE|Argon2 参数非法(mem={mem} passes={passes} par={par}): {e}"))?;
    let a2 = Argon2::new(flavour, Version::V0x13, params);
    let mut out = [0u8; 80];
    a2.hash_password_into(passphrase.as_bytes(), &salt, &mut out)
        .map_err(|e| format!("KEY_DECODE|Argon2 派生失败: {e}"))?;
    let mut key = [0u8; 32];
    let mut iv = [0u8; 16];
    let mut mackey = [0u8; 32];
    key.copy_from_slice(&out[0..32]);
    iv.copy_from_slice(&out[32..48]);
    mackey.copy_from_slice(&out[48..80]);
    Ok((key, iv, mackey))
}

/// AES-256-CBC 解密（aes crate 单块 ECB + 手动 CBC 链；数据须为 16B 整数倍）
fn aes256_cbc_decrypt(key: &[u8; 32], iv: &[u8; 16], data: &[u8]) -> Result<Vec<u8>, String> {
    use aes::cipher::{generic_array::GenericArray, BlockDecrypt, KeyInit};
    if data.is_empty() || data.len() % 16 != 0 {
        return Err(format!(
            "KEY_DECODE|.ppk 加密私有块长度({}B)不是 AES 块长(16B)整数倍",
            data.len()
        ));
    }
    let cipher = aes::Aes256::new(GenericArray::from_slice(key));
    let mut out = data.to_vec();
    let mut prev = *iv;
    for chunk in out.chunks_mut(16) {
        let mut block = GenericArray::clone_from_slice(chunk);
        let cipher_block = block;
        cipher.decrypt_block(&mut block);
        for i in 0..16 {
            block[i] ^= prev[i];
        }
        prev.copy_from_slice(&cipher_block);
        chunk.copy_from_slice(&block);
    }
    Ok(out)
}

/* ---------- MAC 校验 ---------- */

fn ppk_string(b: &[u8]) -> Vec<u8> {
    let mut v = (b.len() as u32).to_be_bytes().to_vec();
    v.extend_from_slice(b);
    v
}

/// 官方 5 段 MAC 输入（加密/未加密 v2/v3 通用；PuTTY put_stringz 语义 = 不带 NUL 的 string）
fn mac_concat_official(ppk: &PpkFile, plaintext_full: &[u8]) -> Vec<u8> {
    let mut d = ppk_string(ppk.algo.as_bytes());
    d.extend_from_slice(&ppk_string(ppk.encryption.as_bytes()));
    d.extend_from_slice(&ppk_string(ppk.comment.as_bytes()));
    d.extend_from_slice(&ppk_string(&ppk.public_blob));
    d.extend_from_slice(&ppk_string(plaintext_full));
    d
}

/// 旧版三段 MAC 输入（本工程历史自构造向量口径；仅未加密兜底路径使用）
fn mac_concat_legacy(ppk: &PpkFile) -> Vec<u8> {
    let mut d = ppk_string(ppk.algo.as_bytes());
    d.extend_from_slice(&ppk_string(&ppk.public_blob));
    d.extend_from_slice(&ppk_string(&ppk.private_bytes));
    d
}

/// 未加密 v2/v3 MAC 校验：官方算法优先，旧实现兜底。
fn verify_mac_unencrypted(ppk: &PpkFile) -> Result<(), String> {
    // 官方口径（PuTTY sshpubk.c ppk_load_s）：未加密时 passphrase 取空串；
    // v2 mackey = SHA1(prefix)；v3 mackey = 零长度（HMAC 空 key）。
    let official = match ppk.version {
        2 => {
            let mackey = sha1_of(MAC_KEY_PREFIX_V2, b"");
            let mut m = HmacSha1::new_from_slice(&mackey)
                .map_err(|e| format!("KEY_DECODE|MAC 初始化失败: {e}"))?;
            m.update(&mac_concat_official(ppk, &ppk.private_bytes));
            m.finalize().into_bytes().to_vec()
        }
        3 => {
            let mut m = HmacSha256::new_from_slice(b"")
                .map_err(|e| format!("KEY_DECODE|MAC 初始化失败: {e}"))?;
            m.update(&mac_concat_official(ppk, &ppk.private_bytes));
            m.finalize().into_bytes().to_vec()
        }
        v => return Err(format!("KEY_DECODE|不支持的 .ppk 版本: {v}(仅支持 v2/v3)")),
    };
    if official == ppk.mac {
        return Ok(());
    }
    // 旧实现兜底：固定字符串 key + 三段输入（历史自构造测试向量）
    let legacy = match ppk.version {
        2 => {
            let mut m = HmacSha1::new_from_slice(b"putty-private-key-file-mac-v2")
                .map_err(|e| format!("KEY_DECODE|MAC 初始化失败: {e}"))?;
            m.update(&mac_concat_legacy(ppk));
            m.finalize().into_bytes().to_vec()
        }
        3 => {
            let mut m = HmacSha256::new_from_slice(b"putty-private-key-file-mac-v3")
                .map_err(|e| format!("KEY_DECODE|MAC 初始化失败: {e}"))?;
            m.update(&mac_concat_legacy(ppk));
            m.finalize().into_bytes().to_vec()
        }
        _ => return Err(format!("KEY_DECODE|不支持的 .ppk 版本: {}", ppk.version)),
    };
    if legacy == ppk.mac {
        return Ok(());
    }
    Err("KEY_DECODE|.ppk Private-MAC 校验失败(文件可能损坏或被篡改)".to_string())
}

/// 加密 v2/v3：口令派生 → AES-256-CBC 解密 → 官方 MAC 校验。
/// MAC 失败语义 = 口令短语错误或文件损坏（PuTTY "wrong passphrase" 同义）。
fn decrypt_and_verify_encrypted(ppk: &PpkFile, passphrase: &str) -> Result<Vec<u8>, String> {
    if ppk.encryption != "aes256-cbc" {
        return Err(format!(
            "KEY_DECODE|不支持的 .ppk 加密类型: {}(仅支持 aes256-cbc)",
            ppk.encryption
        ));
    }
    let (key, iv, plaintext) = match ppk.version {
        2 => {
            let (key, iv, _mackey) = derive_v2_keys(passphrase);
            let pt = aes256_cbc_decrypt(&key, &iv, &ppk.private_bytes)?;
            (key, iv, pt)
        }
        3 => {
            let (key, iv, mackey) = derive_v3_keys(ppk, passphrase)?;
            let pt = aes256_cbc_decrypt(&key, &iv, &ppk.private_bytes)?;
            (key, iv, {
                // mackey 一并返回给 MAC 校验（避免二次派生），此处仅占位校验长度
                debug_assert_eq!(mackey.len(), 32);
                pt
            })
        }
        v => return Err(format!("KEY_DECODE|不支持的 .ppk 版本: {v}(仅支持 v2/v3)")),
    };
    let _ = key;
    let _ = iv;
    // 官方 MAC（v2=HMAC-SHA1 / v3=HMAC-SHA256，密钥见 derive_*）
    let expect = match ppk.version {
        2 => {
            let mackey = derive_v2_keys(passphrase).2;
            let mut m = HmacSha1::new_from_slice(&mackey)
                .map_err(|e| format!("KEY_DECODE|MAC 初始化失败: {e}"))?;
            m.update(&mac_concat_official(ppk, &plaintext));
            m.finalize().into_bytes().to_vec()
        }
        3 => {
            let mackey = derive_v3_keys(ppk, passphrase)?.2;
            let mut m = HmacSha256::new_from_slice(&mackey)
                .map_err(|e| format!("KEY_DECODE|MAC 初始化失败: {e}"))?;
            m.update(&mac_concat_official(ppk, &plaintext));
            m.finalize().into_bytes().to_vec()
        }
        _ => unreachable!(),
    };
    if expect != ppk.mac {
        #[cfg(test)]
        {
            eprintln!(
                "[dbg] expect={}\n[dbg] actual={}\n[dbg] pt_len={} pub_len={} algo={} enc={} comment={} first16={:02x?}",
                expect.iter().map(|x| format!("{x:02x}")).collect::<String>(),
                ppk.mac.iter().map(|x| format!("{x:02x}")).collect::<String>(),
                plaintext.len(),
                ppk.public_blob.len(),
                ppk.algo,
                ppk.encryption,
                ppk.comment,
                &plaintext[..16.min(plaintext.len())],
            );
        }
        return Err("KEY_DECODE|口令短语错误或 .ppk 已损坏(解密后 MAC 校验失败)".to_string());
    }
    Ok(plaintext)
}

/* ---------- SSH wire 编解码工具 ---------- */

fn read_ssh_string(buf: &[u8], pos: &mut usize) -> Result<Vec<u8>, String> {
    if *pos + 4 > buf.len() {
        return Err("KEY_DECODE|.ppk 私有块格式错误(长度字段越界)".to_string());
    }
    let len = u32::from_be_bytes([buf[*pos], buf[*pos + 1], buf[*pos + 2], buf[*pos + 3]]) as usize;
    *pos += 4;
    if *pos + len > buf.len() {
        return Err("KEY_DECODE|.ppk 私有块格式错误(数据越界)".to_string());
    }
    let s = buf[*pos..*pos + len].to_vec();
    *pos += len;
    Ok(s)
}

fn mpint(bytes: &[u8]) -> Vec<u8> {
    // 去前导零，最高位为 1 时补 0x00 符号位（OpenSSH mpint 规范）
    let mut i = 0;
    while i < bytes.len() && bytes[i] == 0 {
        i += 1;
    }
    let m = &bytes[i..];
    let mut v = if m.first().map(|b| b & 0x80 != 0).unwrap_or(false) {
        vec![0u8]
    } else {
        Vec::new()
    };
    v.extend_from_slice(m);
    ppk_string(&v)
}

/* ---------- openssh-key-v1 容器拼装 ---------- */

fn openssh_container(public_blob: &[u8], body: &[u8]) -> Vec<u8> {
    let mut c = b"openssh-key-v1\x00".to_vec();
    c.extend_from_slice(&ppk_string(b"none")); // ciphername
    c.extend_from_slice(&ppk_string(b"none")); // kdfname
    c.extend_from_slice(&ppk_string(b"")); // kdfoptions
    c.extend_from_slice(&1u32.to_be_bytes()); // 1 key
    c.extend_from_slice(&ppk_string(public_blob));
    c.extend_from_slice(&ppk_string(body));
    c
}

fn openssh_body(checkint: u32, algo: &[u8], mut fields: Vec<Vec<u8>>, comment: &str) -> Vec<u8> {
    let mut b = Vec::new();
    // checkint 为裸 u32（非 string 编码），两个值相同用于解密一致性校验
    b.extend_from_slice(&checkint.to_be_bytes());
    b.extend_from_slice(&checkint.to_be_bytes());
    b.extend_from_slice(&ppk_string(algo));
    for f in fields.drain(..) {
        b.extend_from_slice(&f);
    }
    b.extend_from_slice(&ppk_string(comment.as_bytes()));
    // 填充到 8 字节块，填充值为 1..n（openssh-key-v1 规范）
    let pad = 8 - (b.len() % 8);
    for i in 1..=pad as u8 {
        b.push(i);
    }
    b
}

/// 从 PPK 公钥 blob 提取字段（跳过算法名字符串，返回其余 string 字段）
fn blob_fields(public_blob: &[u8]) -> Result<Vec<Vec<u8>>, String> {
    let mut pos = 0usize;
    let name = read_ssh_string(public_blob, &mut pos)?;
    let mut fields = vec![name];
    while pos < public_blob.len() {
        fields.push(read_ssh_string(public_blob, &mut pos)?);
    }
    Ok(fields)
}

/// v2 私有块 PuTTY wire 编码 → 标准 openssh-key-v1 容器字节
fn v2_private_to_container(ppk: &PpkFile) -> Result<Vec<u8>, String> {
    let mut checkint = [0u8; 4];
    rand::Rng::fill(&mut rand::thread_rng(), &mut checkint);
    let ci = u32::from_be_bytes(checkint);
    let pubf = blob_fields(&ppk.public_blob)?;
    match ppk.algo.as_str() {
        "ssh-ed25519" => {
            // v2 私有块：[len][32B seed]
            let mut pos = 0usize;
            let seed = read_ssh_string(&ppk.private_bytes, &mut pos)?;
            if pos != ppk.private_bytes.len() {
                return Err("KEY_DECODE|.ppk ed25519 私有块含多余数据".to_string());
            }
            if seed.len() != 32 {
                return Err(format!("KEY_DECODE|.ppk ed25519 seed 长度异常: {}", seed.len()));
            }
            // 公钥 blob: [name][pk 32B]
            let pk = pubf.get(1).ok_or("KEY_DECODE|.ppk ed25519 公钥 blob 缺字段")?.clone();
            let mut sk = seed.clone();
            sk.extend_from_slice(&pk);
            let fields = vec![ppk_string(&pk), ppk_string(&sk)];
            Ok(openssh_container(&ppk.public_blob, &openssh_body(ci, b"ssh-ed25519", fields, "")))
        }
        "ssh-rsa" => {
            // v2 私有块：[len][e][len][d][len][p][len][q][len][iqmp]
            let mut pos = 0usize;
            let e = read_ssh_string(&ppk.private_bytes, &mut pos)?;
            let d = read_ssh_string(&ppk.private_bytes, &mut pos)?;
            let p = read_ssh_string(&ppk.private_bytes, &mut pos)?;
            let q = read_ssh_string(&ppk.private_bytes, &mut pos)?;
            let iqmp = read_ssh_string(&ppk.private_bytes, &mut pos)?;
            if pos != ppk.private_bytes.len() {
                return Err("KEY_DECODE|.ppk rsa 私有块含多余数据".to_string());
            }
            // 公钥 blob: [name][e][n]
            if pubf.len() != 3 {
                return Err("KEY_DECODE|.ppk rsa 公钥 blob 字段数异常".to_string());
            }
            let fields = vec![
                mpint(&pubf[2]), // n
                mpint(&e),
                mpint(&d),
                mpint(&iqmp),
                mpint(&p),
                mpint(&q),
            ];
            Ok(openssh_container(&ppk.public_blob, &openssh_body(ci, b"ssh-rsa", fields, "")))
        }
        "ecdsa-sha2-nistp256" => {
            // v2 私有块：[len][32B scalar]
            let mut pos = 0usize;
            let scalar = read_ssh_string(&ppk.private_bytes, &mut pos)?;
            if pos != ppk.private_bytes.len() {
                return Err("KEY_DECODE|.ppk ecdsa 私有块含多余数据".to_string());
            }
            // 公钥 blob: [name][curve][Q]
            if pubf.len() != 3 {
                return Err("KEY_DECODE|.ppk ecdsa 公钥 blob 字段数异常".to_string());
            }
            let fields = vec![
                ppk_string(&pubf[1]), // curve 名
                ppk_string(&pubf[2]), // Q
                mpint(&scalar),
            ];
            Ok(openssh_container(
                &ppk.public_blob,
                &openssh_body(ci, b"ecdsa-sha2-nistp256", fields, ""),
            ))
        }
        other => Err(format!("KEY_DECODE|不支持的 .ppk 算法: {other}(仅支持 ed25519/rsa/ecdsa-nistp256)")),
    }
}

fn wrap_openssh_pem(container: &[u8]) -> String {
    let b64 = base64::engine::general_purpose::STANDARD.encode(container);
    let mut pem = String::from("-----BEGIN OPENSSH PRIVATE KEY-----\n");
    for chunk in b64.as_bytes().chunks(64) {
        pem.push_str(std::str::from_utf8(chunk).unwrap_or(""));
        pem.push('\n');
    }
    pem.push_str("-----END OPENSSH PRIVATE KEY-----\n");
    pem
}

/// 解密后明文含随机填充（官方 AppendixC：解码端按 wire 结构读满有效字段即止，
/// 尾部填充忽略）。返回有效数据长度（后续重组容器只取该长度）。
fn plaintext_effective_len(data: &[u8], version: u32, algo: &str) -> Result<usize, String> {
    // v3：openssh-key-v1 容器（magic + 3×string + u32 + string(pub) + string(body)）
    if version == 3 && data.starts_with(b"openssh-key-v1\x00") {
        let mut pos = 15usize;
        let _ = read_ssh_string(data, &mut pos)?; // ciphername
        let _ = read_ssh_string(data, &mut pos)?; // kdfname
        let _ = read_ssh_string(data, &mut pos)?; // kdfoptions
        if pos + 4 > data.len() {
            return Err("KEY_DECODE|.ppk v3 容器格式错误(密钥数越界)".to_string());
        }
        pos += 4; // 1 key
        let _ = read_ssh_string(data, &mut pos)?; // public key
        let _ = read_ssh_string(data, &mut pos)?; // private body
        return Ok(pos);
    }
    // v2 PuTTY wire：按算法字段数求有效长度
    let mut pos = 0usize;
    match algo {
        "ssh-ed25519" | "ecdsa-sha2-nistp256" => {
            let _ = read_ssh_string(data, &mut pos)?;
        }
        "ssh-rsa" => {
            for _ in 0..5 {
                let _ = read_ssh_string(data, &mut pos)?;
            }
        }
        other => return Err(format!("KEY_DECODE|不支持的 .ppk 算法: {other}(仅支持 ed25519/rsa/ecdsa-nistp256)")),
    }
    Ok(pos)
}

/// PPK 文本 → russh KeyPair（内部完成解密（若加密）、MAC 校验与结构一致性校验）。
/// passphrase：加密 .ppk 必传；未加密 .ppk 忽略。
pub fn parse_to_keypair(ppk_text: &str, passphrase: Option<&str>) -> Result<KeyPair, String> {
    let ppk = parse_ppk_text(ppk_text)?;
    let encrypted = ppk.encryption != "none";
    let mut private_bytes = if encrypted {
        let pass = passphrase
            .filter(|p| !p.is_empty())
            .ok_or_else(|| {
                "KEY_DECODE|该 .ppk 带口令加密，请在口令短语框输入密钥口令后重试".to_string()
            })?;
        let mut pt = decrypt_and_verify_encrypted(&ppk, pass)?;
        // 官方口径：解密端按 wire 结构取有效数据，尾部随机填充忽略
        let effective = plaintext_effective_len(&pt, ppk.version, &ppk.algo)?;
        if effective == 0 || effective > pt.len() {
            return Err("KEY_DECODE|.ppk 解密后私有块结构非法".to_string());
        }
        pt.truncate(effective);
        pt
    } else {
        verify_mac_unencrypted(&ppk)?;
        ppk.private_bytes.clone()
    };
    // 统一装回结构供容器重组（解密后的私有块替换密文）
    let mut ppk_plain = PpkFile {
        version: ppk.version,
        algo: ppk.algo.clone(),
        comment: ppk.comment.clone(),
        encryption: String::from("none"),
        kdf: String::from("none"),
        argon2_mem: None,
        argon2_passes: None,
        argon2_parallelism: None,
        argon2_salt: None,
        public_blob: ppk.public_blob.clone(),
        private_bytes,
        mac: ppk.mac.clone(),
    };
    // v3：私有块应为完整 openssh-key-v1 容器；若不是(保守兜底)，按 v2 风格 body 重组
    let container = if ppk_plain.version == 3 && ppk_plain.private_bytes.starts_with(b"openssh-key-v1\x00") {
        ppk_plain.private_bytes.clone()
    } else {
        v2_private_to_container(&ppk_plain)?
    };
    let pem = wrap_openssh_pem(&container);
    let kp = russh_keys::decode_secret_key(&pem, None)
        .map_err(|e| format!("KEY_DECODE|.ppk 私钥块解析失败: {e}"))?;
    // 公钥一致性：头部声明的算法与解析出的私钥算法必须一致
    let name = kp.name().to_string();
    if !ppk.algo.starts_with(&name) && !name.starts_with(ppk.algo.as_str()) {
        return Err(format!(
            "KEY_DECODE|.ppk 头部算法({})与私钥实际算法({})不一致",
            ppk.algo, name
        ));
    }
    Ok(kp)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 构造 ed25519 测试向量：给定 seed/pk/口令 → 按官方规格加密生成 PPK v2/v3 文本。
    /// 供本 crate 解密路径与真实 PuTTYgen 输出交叉验证。
    fn ed25519_blobs(seed: &[u8; 32], pk: &[u8; 32]) -> (Vec<u8>, Vec<u8>) {
        let mut pub_blob = ppk_string(b"ssh-ed25519");
        pub_blob.extend_from_slice(&ppk_string(pk));
        let plain = ppk_string(seed); // v2 私有块明文 = string(seed)
        (pub_blob, plain)
    }

    /// 官方 v2 加密（保存端对偶实现）：SHA1 计数器链 key + 全零 IV + SHA1(明文) 填充。
    /// 返回（密文, 含 pad 明文——MAC 输入需要全量明文含 pad，PuTTY ppk_save_sb 口径）。
    fn encrypt_v2_official(plain: &[u8], passphrase: &str) -> (Vec<u8>, Vec<u8>) {
        use aes::cipher::{generic_array::GenericArray, BlockEncrypt, KeyInit};
        let (key, iv, mackey) = derive_v2_keys(passphrase);
        // pad = SHA1(明文) 前缀（PuTTY ppk_save_sb 口径，防末块已知明文）
        let mut padded = plain.to_vec();
        let pad_len = 16 - (padded.len() % 16);
        let digest = sha1::Sha1::digest(plain);
        padded.extend_from_slice(&digest[..pad_len]);
        let cipher = aes::Aes256::new(GenericArray::from_slice(&key));
        let mut out = padded.clone();
        let mut prev = iv;
        for chunk in out.chunks_mut(16) {
            let mut block = GenericArray::clone_from_slice(chunk);
            for i in 0..16 {
                block[i] ^= prev[i];
            }
            cipher.encrypt_block(&mut block);
            chunk.copy_from_slice(&block);
            prev.copy_from_slice(&block); // CBC 链：下一块 prev = 本块密文
        }
        let _ = mackey;
        (out, padded)
    }

    fn mac_v2_official(
        algo: &str,
        encryption: &str,
        comment: &str,
        pub_blob: &[u8],
        plain_full: &[u8],
        passphrase: &str,
    ) -> String {
        let (_, _, mackey) = derive_v2_keys(passphrase);
        let mut d = ppk_string(algo.as_bytes());
        d.extend_from_slice(&ppk_string(encryption.as_bytes()));
        d.extend_from_slice(&ppk_string(comment.as_bytes()));
        d.extend_from_slice(&ppk_string(pub_blob));
        d.extend_from_slice(&ppk_string(plain_full));
        let mut m = HmacSha1::new_from_slice(&mackey).unwrap();
        m.update(&d);
        hex_encode(&m.finalize().into_bytes())
    }

    fn b64_wrap(data: &[u8]) -> (usize, String) {
        let b64 = base64::engine::general_purpose::STANDARD.encode(data);
        let lines = (data.len() + 47) / 48;
        let mut s = String::new();
        for chunk in b64.as_bytes().chunks(64) {
            s.push_str(std::str::from_utf8(chunk).unwrap());
            s.push('\n');
        }
        (lines, s)
    }

    fn hex_encode(b: &[u8]) -> String {
        b.iter().map(|x| format!("{x:02x}")).collect()
    }

    fn build_ppk_v2_encrypted(seed: &[u8; 32], pk: &[u8; 32], pass: &str, comment: &str) -> String {
        let (pub_blob, plain) = ed25519_blobs(seed, pk);
        let (enc, padded) = encrypt_v2_official(&plain, pass);
        // MAC 输入 private 段 = 含 pad 的全量明文（官方规格）
        let mac = mac_v2_official("ssh-ed25519", "aes256-cbc", comment, &pub_blob, &padded, pass);
        let (pub_lines, pub_b64) = b64_wrap(&pub_blob);
        let (priv_lines, priv_b64) = b64_wrap(&enc);
        format!(
            "PuTTY-User-Key-File-2: ssh-ed25519\r\nEncryption: aes256-cbc\r\nComment: {comment}\r\nPublic-Lines: {pub_lines}\r\n{pub_b64}Private-Lines: {priv_lines}\r\n{priv_b64}Private-MAC: {mac}\r\n"
        )
    }

    // 测试专用 ed25519 密钥对（Python cryptography 生成，seed→pk 派生经 PyNaCl 交叉验证；
    // 必须真实配对：russh_keys decode_secret_key 会校验 sk 尾 32B 公钥与 seed 派生一致）
    const TEST_SEED: [u8; 32] = [
        0xe0, 0xe6, 0x93, 0x10, 0x32, 0x7f, 0xe8, 0x32, 0x5d, 0x02, 0x3c, 0x53, 0xbc, 0x21, 0x60, 0xd1,
        0xd7, 0xc5, 0xc8, 0xe3, 0x2e, 0x0e, 0x4d, 0x1c, 0x61, 0x39, 0x4b, 0xe2, 0x93, 0xb1, 0xe7, 0x92,
    ];
    const TEST_PK: [u8; 32] = [
        0x2b, 0x7e, 0xb9, 0xe7, 0x24, 0x89, 0xb7, 0x48, 0x60, 0x2f, 0x3d, 0xe7, 0x70, 0x66, 0x23, 0xd9,
        0xee, 0xda, 0x4f, 0xf4, 0x9a, 0xc0, 0x8e, 0x74, 0x85, 0xb5, 0xbb, 0x66, 0x1d, 0x05, 0x93, 0x33,
    ];

    #[test]
    fn ppk_v2_encrypted_roundtrip() {
        let text = build_ppk_v2_encrypted(&TEST_SEED, &TEST_PK, "secret123", "enc-test");
        let kp = parse_to_keypair(&text, Some("secret123")).expect("正确口令应解密成功");
        assert_eq!(kp.name(), "ssh-ed25519");
    }

    #[test]
    fn ppk_v2_encrypted_wrong_passphrase() {
        let text = build_ppk_v2_encrypted(&TEST_SEED, &TEST_PK, "secret123", "enc-test");
        let err = parse_to_keypair(&text, Some("wrong")).expect_err("错误口令必须失败");
        assert!(err.contains("口令短语错误"), "实际错误: {err}");
    }

    #[test]
    fn ppk_v2_encrypted_requires_passphrase() {
        let text = build_ppk_v2_encrypted(&TEST_SEED, &TEST_PK, "secret123", "enc-test");
        let err = parse_to_keypair(&text, None).expect_err("缺口令必须失败");
        assert!(err.contains("带口令加密"), "实际错误: {err}");
    }

    /// v3 Argon2id roundtrip（PuTTY 0.75+ 口径：Argon2id mem=8MiB passes=1 par=1）
    #[test]
    fn ppk_v3_encrypted_roundtrip_argon2id() {
        use aes::cipher::{generic_array::GenericArray, BlockEncrypt, KeyInit};
        use argon2::{Algorithm, Argon2, Params, Version};
        let (pub_blob, plain) = ed25519_blobs(&TEST_SEED, &TEST_PK);
        let pass = "v3pass";
        let salt = [0x5au8; 16];
        let params = Params::new(8192, 1, 1, Some(80)).unwrap();
        let a2 = Argon2::new(Algorithm::Argon2id, Version::V0x13, params);
        let mut out = [0u8; 80];
        a2.hash_password_into(pass.as_bytes(), &salt, &mut out).unwrap();
        let key: [u8; 32] = out[0..32].try_into().unwrap();
        let iv: [u8; 16] = out[32..48].try_into().unwrap();
        let mackey: [u8; 32] = out[48..80].try_into().unwrap();
        // pad = SHA1(plain) 前缀；MAC 覆盖含 pad 全量明文（官方规格）
        let mut padded = plain.clone();
        let pad_len = 16 - (padded.len() % 16);
        let digest = sha1::Sha1::digest(&plain);
        padded.extend_from_slice(&digest[..pad_len]);
        let cipher = aes::Aes256::new(GenericArray::from_slice(&key));
        let mut enc = padded.clone();
        let mut prev = iv;
        for chunk in enc.chunks_mut(16) {
            let mut block = GenericArray::clone_from_slice(chunk);
            for i in 0..16 {
                block[i] ^= prev[i];
            }
            cipher.encrypt_block(&mut block);
            chunk.copy_from_slice(&block);
            prev.copy_from_slice(&block); // CBC 链：下一块 prev = 本块密文
        }
        // MAC = HMAC-SHA256(mackey, 5 段)
        let mut d = ppk_string(b"ssh-ed25519");
        d.extend_from_slice(&ppk_string(b"aes256-cbc"));
        d.extend_from_slice(&ppk_string(b"v3-enc-test"));
        d.extend_from_slice(&ppk_string(&pub_blob));
        d.extend_from_slice(&ppk_string(&padded));
        let mut m = <HmacSha256 as Mac>::new_from_slice(&mackey).unwrap();
        m.update(&d);
        let mac = hex_encode(&m.finalize().into_bytes());
        let (pub_lines, pub_b64) = b64_wrap(&pub_blob);
        let (priv_lines, priv_b64) = b64_wrap(&enc);
        let text = format!(
            "PuTTY-User-Key-File-3: ssh-ed25519\r\nEncryption: aes256-cbc\r\nComment: v3-enc-test\r\nKey-Derivation: Argon2id\r\nArgon2-Memory: 8192\r\nArgon2-Passes: 1\r\nArgon2-Parallelism: 1\r\nArgon2-Salt: {}\r\nPublic-Lines: {pub_lines}\r\n{pub_b64}Private-Lines: {priv_lines}\r\n{priv_b64}Private-MAC: {mac}\r\n",
            hex_encode(&salt)
        );
        let kp = parse_to_keypair(&text, Some(pass)).expect("v3 Argon2id 加密解密应成功");
        assert_eq!(kp.name(), "ssh-ed25519");
    }

    /// 未加密官方口径（真实 PuTTYgen 0.75+ 输出）与旧口径双兼容
    #[test]
    fn ppk_v2_unencrypted_official_mac_accepted() {
        let (pub_blob, plain) = ed25519_blobs(&TEST_SEED, &TEST_PK);
        let mac = mac_v2_official("ssh-ed25519", "none", "plain-test", &pub_blob, &plain, "");
        let (pub_lines, pub_b64) = b64_wrap(&pub_blob);
        let (priv_lines, priv_b64) = b64_wrap(&plain);
        let text = format!(
            "PuTTY-User-Key-File-2: ssh-ed25519\r\nEncryption: none\r\nComment: plain-test\r\nPublic-Lines: {pub_lines}\r\n{pub_b64}Private-Lines: {priv_lines}\r\n{priv_b64}Private-MAC: {mac}\r\n"
        );
        let kp = parse_to_keypair(&text, None).expect("官方未加密 v2 MAC 应通过");
        assert_eq!(kp.name(), "ssh-ed25519");
    }

    /// 历史自构造口径（固定字符串 key + 三段输入）仍被兜底接受
    #[test]
    fn ppk_v2_unencrypted_legacy_mac_accepted() {
        let (pub_blob, plain) = ed25519_blobs(&TEST_SEED, &TEST_PK);
        let mut d = ppk_string(b"ssh-ed25519");
        d.extend_from_slice(&ppk_string(&pub_blob));
        d.extend_from_slice(&ppk_string(&plain));
        let mut m = HmacSha1::new_from_slice(b"putty-private-key-file-mac-v2").unwrap();
        m.update(&d);
        let mac = hex_encode(&m.finalize().into_bytes());
        let (pub_lines, pub_b64) = b64_wrap(&pub_blob);
        let (priv_lines, priv_b64) = b64_wrap(&plain);
        let text = format!(
            "PuTTY-User-Key-File-2: ssh-ed25519\r\nEncryption: none\r\nComment: legacy\r\nPublic-Lines: {pub_lines}\r\n{pub_b64}Private-Lines: {priv_lines}\r\n{priv_b64}Private-MAC: {mac}\r\n"
        );
        let kp = parse_to_keypair(&text, None).expect("历史口径未加密 v2 MAC 应通过兜底");
        assert_eq!(kp.name(), "ssh-ed25519");
    }

    /// 篡改检测：MAC 不符必须失败
    #[test]
    fn ppk_v2_encrypted_tampered_mac_rejected() {
        let text = build_ppk_v2_encrypted(&TEST_SEED, &TEST_PK, "secret123", "enc-test");
        let tampered = text.replace("Private-MAC: ", "Private-MAC: ff");
        let err = parse_to_keypair(&tampered, Some("secret123")).expect_err("篡改 MAC 必须失败");
        assert!(err.contains("MAC"), "实际错误: {err}");
    }

    /// 交叉验证：Python 独立实现（官方规格第二实现方，gen_ppk.py）构造的真实部署密钥 PPK。
    #[test]
    fn ppk_cross_v2_encrypted_accepted() {
        let text = r#"PuTTY-User-Key-File-2: ssh-ed25519
Encryption: aes256-cbc
Comment: enc-v2-py
Public-Lines: 2
AAAAC3NzaC1lZDI1NTE5AAAAIG0QHSv8RDt+vPHyRMKT+Dcq8RXAEnbu1HnFwssO
A++f
Private-Lines: 1
HdUrLlKIgdtUEckzzvec/lsTGYmPiFW5yd1I5p7OWQdk0sqJcMoY9lJS6IZKmw03
Private-MAC: d59fd6bf2ab23b0cfbcfc01ba58beba38ee77ed6
"#;
        let kp = parse_to_keypair(text, Some("HmPpk2026Test")).expect("Python 交叉向量应解密通过");
        assert_eq!(kp.name(), "ssh-ed25519");
    }

    /// 交叉验证：Python 独立实现（官方规格第二实现方，gen_ppk.py）构造的真实部署密钥 PPK。
    #[test]
    fn ppk_cross_v3_encrypted_accepted() {
        let text = r#"PuTTY-User-Key-File-3: ssh-ed25519
Encryption: aes256-cbc
Comment: enc-v3-py
Key-Derivation: Argon2id
Argon2-Memory: 8192
Argon2-Passes: 3
Argon2-Parallelism: 1
Argon2-Salt: 101112131415161718191a1b1c1d1e1f
Public-Lines: 2
AAAAC3NzaC1lZDI1NTE5AAAAIG0QHSv8RDt+vPHyRMKT+Dcq8RXAEnbu1HnFwssO
A++f
Private-Lines: 1
jBS7odYO5eTvogNIkoLrRdEl4d8R9gE6h0cU50OmtOUiQa7FjcqJYn5TU69k8ntT
Private-MAC: 5ec4d026fcb789bdd72df5d5e906b18e4e14239a9b398c524e2c274ec6456a3b
"#;
        let kp = parse_to_keypair(text, Some("HmPpk2026Test")).expect("Python 交叉向量应解密通过");
        assert_eq!(kp.name(), "ssh-ed25519");
    }

    /// 交叉验证：Python 独立实现（官方规格第二实现方，gen_ppk.py）构造的真实部署密钥 PPK。
    #[test]
    fn ppk_cross_v2_plain_accepted() {
        let text = r#"PuTTY-User-Key-File-2: ssh-ed25519
Encryption: none
Comment: plain-v2-py
Public-Lines: 2
AAAAC3NzaC1lZDI1NTE5AAAAIG0QHSv8RDt+vPHyRMKT+Dcq8RXAEnbu1HnFwssO
A++f
Private-Lines: 1
AAAAIPkWbJ6x7Ry80XlmCRb7qu9R04Z7rN389bw8Pi8Q0giy
Private-MAC: c46496491ce5df358dab8142b4ba53adb1fe6905
"#;
        let kp = parse_to_keypair(text, None).expect("Python 交叉未加密向量应通过");
        assert_eq!(kp.name(), "ssh-ed25519");
    }
}
