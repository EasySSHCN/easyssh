/* ============================================================
 * qrrelay.rs — E6 扫码接力(Windows 端出码,docs/mobile-ui-design.md §7 E6)
 * 职责:把选中会话(主机/端口/用户名/备注/分组/颜色/认证类型)打包为
 *       {v:1,kind:"easyssh-session",sessions:[...]} 结构并渲染为 PNG 二维码。
 * 传输模式:
 *   1) 加密(默认):随机 8 组×4 字符配对码(Crockford Base32,160bit)口头传给手机端,
 *      PBKDF2-HMAC-SHA256(120000 轮)拉伸为 AES-256-GCM 密钥;二维码只含
 *      salt/nonce/密文/过期时间(exp),口令字段仅在勾选「包含密码」时进入密文。
 *   2) 明文(plain=true):JSON 明文+CRC32 完整性校验,无配对码;仅供受控环境调试,
 *      UI 默认走加密模式。
 * PNG 编码:qrcode crate 关闭默认特性只出模块矩阵,PNG(8bit 灰度+stored deflate)
 *       由本文件手写编码,避免引入 image/svg 重依赖。
 * ============================================================ */

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine as _;
use hmac::{Hmac, Mac};
use qrcode::types::{Color, EcLevel};
use qrcode::QrCode;
use sha2::Sha256;

/* ---------- 常量 ---------- */
const TTL_SECS: u32 = 120;                    // 二维码有效期(前端倒计时+payload.exp)
const PBKDF2_ITERS: u32 = 120_000;            // PBKDF2-HMAC-SHA256 拉伸轮数
const SALT_LEN: usize = 16;                   // PBKDF2 盐(随机)
const NONCE_LEN: usize = 12;                  // AES-GCM nonce(随机)
const KEY_LEN: usize = 32;                    // AES-256 密钥长度
const CODE_GROUPS: usize = 8;                 // 配对码组数
const CODE_GROUP_LEN: usize = 4;              // 每组字符数(8×4=32 字符≈160bit)
const MAX_SESSIONS: usize = 50;               // 单次导出会话数上限
const MAX_PAYLOAD_BYTES: usize = 2000;        // 二维码字节上限(Version 40/M 级仍有冗余)
const QR_SCALE: u32 = 8;                      // 每模块像素数
const QR_QUIET: u32 = 4;                      // 四周静区模块数(扫描规范建议)
const PNG_SIG: [u8; 8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
/* Crockford Base32:去除易混淆的 I/L/O/U,32 字符与 5bit 无偏映射 */
const CODE_ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/* ---------- 随机 ---------- */

fn random_bytes(n: usize) -> Vec<u8> {
    use rand::RngCore;
    let mut v = vec![0u8; n];
    rand::rngs::OsRng.fill_bytes(&mut v);
    v
}

/// 生成配对码:8 组×4 字符,32 字符字母表(每字符 5bit,共 160bit 熵)。
fn gen_pairing_code() -> String {
    let buf = random_bytes(CODE_GROUPS * CODE_GROUP_LEN);
    buf.iter().map(|b| CODE_ALPHABET[(b & 0x1F) as usize] as char).collect()
}

/* ---------- PBKDF2-HMAC-SHA256(hmac+sha2 手工组合,免新增依赖) ---------- */

fn pbkdf2_sha256(pass: &[u8], salt: &[u8], iters: u32) -> [u8; KEY_LEN] {
    type H = Hmac<Sha256>;
    // dkLen=32=hLen,单块输出;U1=PRF(P,S||INT(1)),之后 Ui=PRF(P,U(i-1)),T=U1⊕U2⊕…
    let mut block = Vec::with_capacity(salt.len() + 4);
    block.extend_from_slice(salt);
    block.extend_from_slice(&1u32.to_be_bytes());
    let mut mac = H::new_from_slice(pass).expect("HMAC 接受任意长度密钥");
    mac.update(&block);
    let mut u = mac.finalize().into_bytes();
    let mut t = u.clone();
    for _ in 1..iters {
        let mut m = H::new_from_slice(pass).expect("HMAC 接受任意长度密钥");
        m.update(&u);
        u = m.finalize().into_bytes();
        for (tb, ub) in t.iter_mut().zip(u.iter()) {
            *tb ^= ub;
        }
    }
    let mut out = [0u8; KEY_LEN];
    out.copy_from_slice(&t);
    out
}

/* ---------- AES-256-GCM(Cargo 已有 aes-gcm) ---------- */

fn seal_aes_gcm(key: &[u8; KEY_LEN], nonce12: &[u8], msg: &[u8]) -> Result<Vec<u8>, String> {
    use aes_gcm::aead::{Aead, KeyInit};
    use aes_gcm::{Aes256Gcm, Nonce};
    let cipher = Aes256Gcm::new_from_slice(key).map_err(|e| format!("密钥初始化失败: {e}"))?;
    cipher
        .encrypt(Nonce::from_slice(nonce12), msg)
        .map_err(|_| "AES-256-GCM 加密失败".to_string())
}

/* ---------- CRC32(IEEE 802.3,zlib/PNG 同多项式;明文模式与 PNG 块共用) ---------- */

fn crc32(data: &[u8]) -> u32 {
    static TABLE: std::sync::OnceLock<[u32; 256]> = std::sync::OnceLock::new();
    let tab = TABLE.get_or_init(|| {
        let mut t = [0u32; 256];
        for (n, e) in t.iter_mut().enumerate() {
            let mut c = n as u32;
            for _ in 0..8 {
                c = if c & 1 != 0 { 0xEDB8_8320 ^ (c >> 1) } else { c >> 1 };
            }
            *e = c;
        }
        t
    });
    let mut c = 0xFFFF_FFFFu32;
    for &b in data {
        c = tab[((c ^ b as u32) & 0xFF) as usize] ^ (c >> 8);
    }
    c ^ 0xFFFF_FFFF
}

/* ---------- 手写 PNG 编码(8bit 灰度;IDAT 用 zlib stored 块,免压缩库) ---------- */

fn adler32(data: &[u8]) -> u32 {
    let (mut a, mut b) = (1u32, 0u32);
    for &x in data {
        a = (a + x as u32) % 65521;
        b = (b + a) % 65521;
    }
    (b << 16) | a
}

/// zlib 流:0x78 0x01 头 + stored deflate 块(BTYPE=00,不压缩)+ adler32 尾。
fn zlib_store(raw: &[u8]) -> Vec<u8> {
    let mut out = vec![0x78u8, 0x01];
    if raw.is_empty() {
        out.extend_from_slice(&[0x01, 0x00, 0x00, 0xFF, 0xFF]);
    } else {
        let total = raw.chunks(65535).count();
        for (i, part) in raw.chunks(65535).enumerate() {
            out.push(if i + 1 == total { 0x01 } else { 0x00 }); // BFINAL/BTYPE=00
            let len = part.len() as u16;
            out.extend_from_slice(&len.to_le_bytes());
            out.extend_from_slice(&(!len).to_le_bytes());
            out.extend_from_slice(part);
        }
    }
    out.extend_from_slice(&adler32(raw).to_be_bytes());
    out
}

fn png_chunk(kind: &[u8; 4], data: &[u8]) -> Vec<u8> {
    let mut v = Vec::with_capacity(data.len() + 12);
    v.extend_from_slice(&(data.len() as u32).to_be_bytes());
    v.extend_from_slice(kind);
    v.extend_from_slice(data);
    let mut crc_in = Vec::with_capacity(data.len() + 4);
    crc_in.extend_from_slice(kind);
    crc_in.extend_from_slice(data);
    v.extend_from_slice(&crc32(&crc_in).to_be_bytes());
    v
}

/// width×height 灰度图(行主序,每像素 1 字节)→ PNG 字节。
fn png_gray(width: u32, height: u32, px: &[u8]) -> Vec<u8> {
    let mut raw = Vec::with_capacity((width as usize + 1) * height as usize);
    for y in 0..height as usize {
        raw.push(0); // 行滤波器:None
        raw.extend_from_slice(&px[y * width as usize..(y + 1) * width as usize]);
    }
    let mut ihdr = Vec::with_capacity(13);
    ihdr.extend_from_slice(&width.to_be_bytes());
    ihdr.extend_from_slice(&height.to_be_bytes());
    ihdr.extend_from_slice(&[8, 0, 0, 0, 0]); // bitdepth=8, 灰度, compression/filter/interlace=0
    let mut out = Vec::with_capacity(px.len() * 2 + 128);
    out.extend_from_slice(&PNG_SIG);
    out.extend_from_slice(&png_chunk(b"IHDR", &ihdr));
    out.extend_from_slice(&png_chunk(b"IDAT", &zlib_store(&raw)));
    out.extend_from_slice(&png_chunk(b"IEND", &[]));
    out
}

/// 文本 → 二维码 PNG(自动选最小版本,M 级纠错;含 4 模块静区)。
fn qr_png_bytes(payload: &str) -> Result<Vec<u8>, String> {
    let code = QrCode::new(payload.as_bytes()).map_err(|e| format!("二维码生成失败: {e}"))?;
    let w = code.width();
    let colors = code.to_colors();
    let h = colors.len() / w.max(1);
    let img_w = (w as u32 + QR_QUIET * 2) * QR_SCALE;
    let img_h = (h as u32 + QR_QUIET * 2) * QR_SCALE;
    let mut px = vec![255u8; (img_w * img_h) as usize];
    for (i, c) in colors.iter().enumerate() {
        if !matches!(c, Color::Dark) {
            continue;
        }
        let x0 = ((i % w) as u32 + QR_QUIET) * QR_SCALE;
        let y0 = ((i / w) as u32 + QR_QUIET) * QR_SCALE;
        for dy in 0..QR_SCALE {
            let row = ((y0 + dy) * img_w + x0) as usize;
            for dx in 0..QR_SCALE {
                px[row + dx as usize] = 0;
            }
        }
    }
    Ok(png_gray(img_w, img_h, &px))
}

/* ---------- 会话白名单脱敏 ---------- */

/// 只保留 连接必要+展示 字段:name/host/port/username/authtype/note/group/color;
/// password/passphrase 仅在 include_password=true 且非空时进入密文;
/// gateway 凭据与 knock 密钥等其余字段一律不进二维码(与 JSON 导出同一脱敏口径)。
fn sanitize_session(v: &serde_json::Value, include_password: bool) -> Option<serde_json::Value> {
    let obj = v.as_object()?;
    let host = obj.get("host").and_then(|x| x.as_str()).map(str::trim).filter(|s| !s.is_empty())?;
    let user = obj.get("username").and_then(|x| x.as_str()).map(str::trim).filter(|s| !s.is_empty())?;
    let mut o = serde_json::Map::new();
    if let Some(n) = obj.get("name").and_then(|x| x.as_str()) {
        if !n.trim().is_empty() {
            o.insert("name".into(), serde_json::Value::String(n.trim().to_string()));
        }
    }
    o.insert("host".into(), serde_json::Value::String(host.to_string()));
    let port = obj.get("port").and_then(|x| x.as_u64()).unwrap_or(22);
    let port = if (1..=65535).contains(&port) { port } else { 22 };
    o.insert("port".into(), serde_json::Value::from(port));
    o.insert("username".into(), serde_json::Value::String(user.to_string()));
    let at = obj.get("authtype").and_then(|x| x.as_str()).unwrap_or("password");
    o.insert(
        "authtype".into(),
        serde_json::Value::String(if at == "key" { "key".into() } else { "password".into() }),
    );
    for f in ["note", "group"] {
        if let Some(s) = obj.get(f).and_then(|x| x.as_str()) {
            if !s.trim().is_empty() {
                o.insert(f.into(), serde_json::Value::String(s.trim().to_string()));
            }
        }
    }
    if let Some(c) = obj.get("color").and_then(|x| x.as_str()) {
        let cc = c.trim();
        if cc.starts_with('#') && cc.len() <= 9 && cc[1..].chars().all(|ch| ch.is_ascii_hexdigit()) {
            o.insert("color".into(), serde_json::Value::String(cc.to_string()));
        }
    }
    if include_password {
        for f in ["password", "passphrase"] {
            if let Some(p) = obj.get(f).and_then(|x| x.as_str()) {
                if !p.is_empty() {
                    o.insert(f.into(), serde_json::Value::String(p.to_string()));
                }
            }
        }
    }
    Some(serde_json::Value::Object(o))
}

/* ---------- 命令入口 ---------- */

/// 会话导出二维码(E6 扫码接力)。
/// 入参:sessions=会话对象数组(后端按白名单脱敏);include_password=是否携带口令;
///       plain=true 走「明文 JSON+CRC32」调试模式(默认加密模式)。
/// 返回:{ dataUrl, encrypted, pairingCode, pairingGroups, ttlSeconds, expiresAt, sessionCount }。
#[tauri::command]
pub fn qr_export(
    sessions: Vec<serde_json::Value>,
    include_password: bool,
    plain: Option<bool>,
) -> Result<serde_json::Value, String> {
    if sessions.is_empty() {
        return Err("没有可导出的会话".into());
    }
    if sessions.len() > MAX_SESSIONS {
        return Err(format!("单次最多导出 {MAX_SESSIONS} 个会话"));
    }
    let list: Vec<serde_json::Value> = sessions
        .iter()
        .map(|s| sanitize_session(s, include_password))
        .collect::<Option<Vec<_>>>()
        .ok_or_else(|| "存在缺少 host/username 的会话,已中止导出".to_string())?;

    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let exp = now + TTL_SECS as u64;

    let mut pairing_raw = String::new();
    let encrypted;
    let payload = if plain.unwrap_or(false) {
        encrypted = false;
        // 明文模式:sessions 数组字节做 CRC32 完整性校验(无加密,有泄露风险,仅供调试)
        let body = serde_json::to_vec(&list).map_err(|e| format!("序列化失败: {e}"))?;
        serde_json::json!({
            "v": 1, "kind": "easyssh-session", "plain": true,
            "crc32": crc32(&body), "exp": exp, "sessions": list,
        })
    } else {
        encrypted = true;
        let salt = random_bytes(SALT_LEN);
        let nonce = random_bytes(NONCE_LEN);
        pairing_raw = gen_pairing_code();
        let key = pbkdf2_sha256(pairing_raw.as_bytes(), &salt, PBKDF2_ITERS);
        let inner = serde_json::json!({ "v": 1, "kind": "easyssh-session", "exp": exp, "sessions": list });
        let inner_bytes = serde_json::to_vec(&inner).map_err(|e| format!("序列化失败: {e}"))?;
        let ct = seal_aes_gcm(&key, &nonce, &inner_bytes)?;
        serde_json::json!({
            "v": 1, "kind": "easyssh-session",
            "enc": "PBKDF2-HMAC-SHA256/AES-256-GCM",
            "iter": PBKDF2_ITERS,
            "salt": B64.encode(salt),
            "nonce": B64.encode(nonce),
            "ct": B64.encode(ct),
            "exp": exp,
        })
    };

    let payload_str = serde_json::to_string(&payload).map_err(|e| format!("序列化失败: {e}"))?;
    if payload_str.len() > MAX_PAYLOAD_BYTES {
        return Err(format!(
            "二维码内容过大({} 字节,上限 {MAX_PAYLOAD_BYTES}),请减少勾选的会话或取消「包含密码」",
            payload_str.len()
        ));
    }
    let png = qr_png_bytes(&payload_str)?;
    let data_url = format!("data:image/png;base64,{}", B64.encode(png));
    let groups: Vec<String> = pairing_raw
        .as_bytes()
        .chunks(CODE_GROUP_LEN)
        .map(|c| String::from_utf8_lossy(c).to_string())
        .collect();
    Ok(serde_json::json!({
        "dataUrl": data_url,
        "encrypted": encrypted,
        "pairingCode": pairing_raw,
        "pairingGroups": groups,
        "ttlSeconds": TTL_SECS,
        "expiresAt": exp,
        "sessionCount": list.len(),
    }))
}
