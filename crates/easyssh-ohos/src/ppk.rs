//! W2 私钥认证：PuTTY .ppk 直读（v2/v3，未加密）→ russh KeyPair。
//! 逻辑复用桌面版 v5.2.0/F-R10-14（src-tauri/src/ppk.rs），HarmonyOS 侧裁剪：
//! 去掉文件导入/写出层，保留 文本解析 + MAC 校验 + v2 容器重组 + decode_secret_key。
//!
//! - v3 未加密：Private-Lines base64 拼接后即 openssh-key-v1 容器原始字节
//! - v2 未加密：私有块是 PuTTY 自有 wire 编码（无 checkint/comment），
//!   按算法逐字段解析后重新拼装标准 openssh-key-v1 容器
//! - 带口令加密（v3 Key-Derivation 非 none / v2 Encryption 非 none）不解密，明确报错
//! - v2 MAC = HMAC-SHA1("putty-private-key-file-mac-v2", 拼接串)
//!   v3 MAC = HMAC-SHA256("putty-private-key-file-mac-v3", 拼接串)
//!   拼接串 = string(算法名) || string(公钥 blob) || string(私有块)

use base64::Engine as _;
use hmac::{Hmac, Mac};
use russh_keys::key::KeyPair;
use sha2::Sha256;
type HmacSha256 = Hmac<Sha256>;
type HmacSha1 = Hmac<sha1::Sha1>;

const ERR_ENCRYPTED: &str =
    "该 .ppk 带口令加密，HarmonyOS 端暂不支持解密（请先转存为 OpenSSH 格式或去掉密钥口令）";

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
    public_blob: Vec<u8>,   // SSH wire 公钥 blob（含算法名长度前缀）
    private_bytes: Vec<u8>, // v2=PuTTY 私有块明文；v3=openssh-key-v1 容器原始字节
    mac: Vec<u8>,
}

/// 解析 PPK 头/公钥块/私钥块/MAC（不校验 MAC）
fn parse_ppk_text(text: &str) -> Result<PpkFile, String> {
    let mut version = 0u32;
    let mut algo = String::new();
    let mut comment = String::new();
    let mut encryption = String::new();
    let mut kdf = String::new();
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
    if version == 2 && !encryption.eq_ignore_ascii_case("none") {
        return Err(format!("KEY_DECODE|{ERR_ENCRYPTED}"));
    }
    if version == 3 && (!kdf.eq_ignore_ascii_case("none") || !encryption.eq_ignore_ascii_case("none")) {
        return Err(format!("KEY_DECODE|{ERR_ENCRYPTED}"));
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

/* ---------- MAC 校验 ---------- */

fn ppk_string(b: &[u8]) -> Vec<u8> {
    let mut v = (b.len() as u32).to_be_bytes().to_vec();
    v.extend_from_slice(b);
    v
}

fn mac_concat(ppk: &PpkFile) -> Vec<u8> {
    let mut d = ppk_string(ppk.algo.as_bytes());
    d.extend_from_slice(&ppk_string(&ppk.public_blob));
    d.extend_from_slice(&ppk_string(&ppk.private_bytes));
    d
}

fn verify_mac(ppk: &PpkFile) -> Result<(), String> {
    let expected = match ppk.version {
        2 => {
            let mut m = HmacSha1::new_from_slice(b"putty-private-key-file-mac-v2")
                .map_err(|e| format!("KEY_DECODE|MAC 初始化失败: {e}"))?;
            m.update(&mac_concat(ppk));
            m.finalize().into_bytes().to_vec()
        }
        3 => {
            let mut m = HmacSha256::new_from_slice(b"putty-private-key-file-mac-v3")
                .map_err(|e| format!("KEY_DECODE|MAC 初始化失败: {e}"))?;
            m.update(&mac_concat(ppk));
            m.finalize().into_bytes().to_vec()
        }
        v => return Err(format!("KEY_DECODE|不支持的 .ppk 版本: {v}(仅支持 v2/v3)")),
    };
    if expected != ppk.mac {
        return Err("KEY_DECODE|.ppk Private-MAC 校验失败(文件可能损坏或被篡改)".to_string());
    }
    Ok(())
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

/// PPK 文本 → russh KeyPair（内部校验 MAC 与结构一致性）
pub fn parse_to_keypair(ppk_text: &str) -> Result<KeyPair, String> {
    let ppk = parse_ppk_text(ppk_text)?;
    verify_mac(&ppk)?;
    // v3：私有块应为完整 openssh-key-v1 容器；若不是(保守兜底)，按 v2 风格 body 重组
    let container = if ppk.version == 3 && ppk.private_bytes.starts_with(b"openssh-key-v1\x00") {
        ppk.private_bytes.clone()
    } else {
        v2_private_to_container(&ppk)?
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
