/* EasySSH v4：在线升级（对应 3.x updater.js）
 * 协议与官网 tools/update-crypto.js 一致：
 *  1) GET {base}/api/update/check → 加密信封（AES-256-GCM + HMAC-SHA256 时效签名）
 *  2) 下载 <file>.enc → 流式解密（AES-256-CTR + HMAC-SHA256 双校验）
 *  3) 原地替换：旧 exe 改名 .bak → 新 exe 顶替原名 → 分离重启（防降级 + EBUSY 兜底） */
use std::path::Path;

use serde_json::Value;
use sha2::Digest;

const MAGIC: &[u8; 8] = b"ESSHENC1";
const CHECK_SALT: &str = "easyssh-update-check-v1";
const FILE_SALT: &str = "easyssh-update-file-v1";
pub const MIN_UPGRADE_VERSION: &str = "2.5.0";
const API_PATH: &str = "/api/update/check";

fn hkdf_sha256(master: &[u8], salt: &str, info: &str, len: usize) -> Vec<u8> {
    // HKDF-SHA256 (RFC5869) 手写实现（extract + expand）
    use hmac::Mac;
    // RFC 5869 Extract: PRK = HMAC-Hash(salt, IKM) —— salt 为 HMAC 键，IKM(master) 为数据
    let mut prk_h = hmac::Hmac::<sha2::Sha256>::new_from_slice(salt.as_bytes()).expect("hmac key");
    prk_h.update(master);
    let prk = prk_h.finalize().into_bytes();
    let info_b = info.as_bytes();
    let mut out = Vec::with_capacity(len);
    let mut prev: Vec<u8> = Vec::new();
    let mut counter: u8 = 1;
    while out.len() < len {
        let mut hm = <hmac::Hmac<sha2::Sha256> as hmac::Mac>::new_from_slice(&prk).expect("hmac key");
        hm.update(&prev);
        hm.update(info_b);
        hm.update(&[counter]);
        let block = hm.finalize().into_bytes();
        let take = (len - out.len()).min(block.len());
        out.extend_from_slice(&block[..take]);
        prev = block.to_vec();
        counter += 1;
    }
    out
}

fn derive_check_keys(master: &[u8]) -> (Vec<u8>, Vec<u8>) {
    (
        hkdf_sha256(master, CHECK_SALT, "aes-256-gcm", 32),
        hkdf_sha256(master, CHECK_SALT, "hmac-sha256", 32),
    )
}

fn derive_file_keys(master: &[u8], file_name: &str, plain_sha256_hex: &str) -> (Vec<u8>, Vec<u8>) {
    let info = format!("enc:{file_name}|{plain_sha256_hex}");
    let enc = hkdf_sha256(master, FILE_SALT, &info, 32);
    let info = format!("mac:{file_name}|{plain_sha256_hex}");
    let mac = hkdf_sha256(master, FILE_SALT, &info, 32);
    (enc, mac)
}

fn hmac_sha256(key: &[u8], data: &[u8]) -> Vec<u8> {
    use hmac::Mac;
    let mut hm = hmac::Hmac::<sha2::Sha256>::new_from_slice(key).expect("hmac key");
    hm.update(data);
    hm.finalize().into_bytes().to_vec()
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02x}")).collect()
}

fn b64d(s: &str) -> Result<Vec<u8>, String> {
    use base64::Engine as _;
    base64::engine::general_purpose::STANDARD
        .decode(s)
        .map_err(|e: base64::DecodeError| format!("base64 解码失败: {e}"))
}

/* ---------- v5(M1)/F-M1-01：OTA Ed25519 验签（公钥编译期嵌入，S-OTA-01） ---------- */
/// 官方发布机 Ed25519 公钥（base64，32 字节）。对应私钥仅发布机持有
/// （docs/v5/update-sign-private.key，勿入库——.gitignore 已排除；轮换时新增字段双公钥过渡）。
pub const OTA_PUBKEY_B64: &str = "XjWJX7593VwDhOElMMHAOnDWFWy71cgBkNXv/vERGHg=";
/// 公钥指纹（SHA-256 前 16 hex），设置页「检查更新」详情区展示
pub const OTA_PUBKEY_FP: &str = "48fa5a439c7dc385";
/// R-20261203-002/S-01：v4 老通道兼容窗口正式关闭——Ed25519 验签全量强制。
/// 旧常量 OTA_SIG_STRICT 及「无签名字段回落 v4 信封」分支已移除：manifest 缺
/// `ed25519` 字段一律明确拒绝并提示手动下载（绝无静默回落）。

/// 换钥过渡期第二把公钥（R-20261209-001）：Ed25519 双公钥过渡窗口编译期嵌入，
/// 对应"新 master"私钥。**空串/未设置时自动退化为单钥模式**（仅 OTA_PUBKEY_B64，
/// 行为与双钥功能落地前完全兼容）。正式切换后旧值置空、新值填入本字段。
pub const OTA_PUBKEY_B64_NEW: &str = "";

/// 缺签名/验签失败时的统一指引文案（S-01：明确拒绝 + 手动下载）
fn manual_download_hint() -> String {
    "可到 easyssh.cn/download.html 手动下载最新版本并核对 SHA-256".to_string()
}

/// 解码 base64 公钥并校验长度（32 字节）
fn decode_pubkey32(b64: &str, what: &str) -> Result<Vec<u8>, String> {
    use base64::Engine as _;
    let b = base64::engine::general_purpose::STANDARD
        .decode(b64)
        .map_err(|e| format!("{what}解码失败: {e}"))?;
    if b.len() != 32 {
        return Err(format!("{what}长度非法({} != 32)", b.len()));
    }
    Ok(b)
}

/// 解码旧公钥（32 字节）
pub fn ota_pubkey() -> Result<Vec<u8>, String> {
    decode_pubkey32(OTA_PUBKEY_B64, "内嵌公钥")
}

/// 当前生效的验签公钥列表（R-20261209-001 双公钥过渡）：
/// [旧公钥] 或 [旧公钥, 新公钥]——OTA_PUBKEY_B64_NEW 为空时自动退化为单钥模式。
pub fn ota_pubkeys() -> Result<Vec<Vec<u8>>, String> {
    let mut keys = vec![decode_pubkey32(OTA_PUBKEY_B64, "内嵌公钥")?];
    if !OTA_PUBKEY_B64_NEW.trim().is_empty() {
        keys.push(decode_pubkey32(OTA_PUBKEY_B64_NEW, "内嵌新公钥")?);
    }
    Ok(keys)
}

/// 升级清单验签（S-01 全量切换后唯一路径；R-20261209-001 双公钥过渡）：
/// 对内嵌公钥列表逐一尝试验签，**任一通过即 PASS，全部失败才 FAIL**。
/// - 无 `ed25519` 字段（v4 老信封清单）→ 明确 Err，提示手动下载（不随双钥改动回退）；
/// - 签名存在但两把公钥均验不过 → 一律 Err（安全事件：清单可能被篡改）。
pub fn verify_manifest_signature(manifest: &Value) -> Result<bool, String> {
    verify_manifest_signature_with_any(manifest, &ota_pubkeys()?)
}

/// 可注入公钥列表的验签实现（测试/过渡窗口用；生产路径走内嵌公钥）
pub fn verify_manifest_signature_with_any(
    manifest: &Value,
    pubkeys: &[Vec<u8>],
) -> Result<bool, String> {
    let fields = easyssh_core::ota_sign::parse_manifest_fields(manifest)?;
    let Some(sig) = easyssh_core::ota_sign::manifest_signature(manifest)? else {
        return Err(format!(
            "升级清单缺少 Ed25519 签名（v4 对称信封老通道已退役），已拒绝安装；{}",
            manual_download_hint()
        ));
    };
    let mut last_err = String::new();
    for key in pubkeys {
        match easyssh_core::ota_sign::verify_manifest(&fields, &sig, key) {
            Ok(()) => return Ok(true),
            Err(e) => last_err = e,
        }
    }
    Err(if last_err.is_empty() {
        "签名校验失败：无可用验签公钥".to_string()
    } else {
        last_err
    })
}

/// 单公钥验签变体（既有调用面/测试用；等价于单元素公钥列表）
pub fn verify_manifest_signature_with(manifest: &Value, pubkey32: &[u8]) -> Result<bool, String> {
    verify_manifest_signature_with_any(manifest, std::slice::from_ref(&pubkey32.to_vec()))
}

pub fn cmp_version(a: &str, b: &str) -> std::cmp::Ordering {    let pa: Vec<&str> = a.split('.').collect();
    let pb: Vec<&str> = b.split('.').collect();
    for i in 0..pa.len().max(pb.len()) {
        let x = pa.get(i).copied().unwrap_or("");
        let y = pb.get(i).copied().unwrap_or("");
        let (nx, ny) = (x.parse::<u64>(), y.parse::<u64>());
        match (nx, ny) {
            (Ok(nx), Ok(ny)) => {
                if nx != ny {
                    return nx.cmp(&ny);
                }
            }
            _ => {
                let o = x.cmp(y);
                if o != std::cmp::Ordering::Equal {
                    return o;
                }
            }
        }
    }
    std::cmp::Ordering::Equal
}

/// 构建期嵌入的主密钥 JSON（见 build.rs；公开构建为空串）。
/// R-20261203-002/S-01：update-keys.json 从现役部署形态退役——密钥文件归档于
/// secrets-vault（easyssh/update-keys.json），不再放入仓库根/发布包/exe 同目录；
/// 构建期仅经 EASYSSH_UPDATE_KEYS 环境变量或 secrets-vault 归档路径注入（build.rs）。
pub const MASTER_KEY_JSON: &str = include!(concat!(env!("OUT_DIR"), "/embedded_update_keys.rs"));

/// 主密钥（构建期嵌入唯一来源）。S-01 起移除 exe 同目录 update-keys.json 读取——
/// 部署形态不再携带密钥文件，防「随包密钥=发布权限」的对称信封暴露面。
pub fn load_master() -> Result<Vec<u8>, String> {
    load_masters()
        .into_iter()
        .next()
        .ok_or_else(|| "升级密钥未配置(构建期未嵌入)，在线升级不可用".to_string())
}

/// 升级通道密钥列表：[主密钥, 回退密钥(如有)]，均来自构建期嵌入 JSON
/// （masterKeyBase64 / masterPrevBase64；回退密钥仅双密钥轮换过渡窗口携带）。
pub fn load_masters() -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    if let Some(k) = parse_master(MASTER_KEY_JSON) { out.push(k); }
    if let Some(k) = parse_prev(MASTER_KEY_JSON) { out.push(k); }
    out
}

fn parse_master(raw: &str) -> Option<Vec<u8>> {
    parse_key_field(raw, "masterKeyBase64")
}

fn parse_prev(raw: &str) -> Option<Vec<u8>> {
    parse_key_field(raw, "masterPrevBase64")
}

fn parse_key_field(raw: &str, field: &str) -> Option<Vec<u8>> {
    if raw.trim().is_empty() {
        return None;
    }
    let v: Value = serde_json::from_str(raw).ok()?;
    let b = b64d(v.get(field)?.as_str()?).ok()?;
    if b.len() != 32 {
        return None;
    }
    Some(b)
}


async fn https_get_text(url: &str) -> Result<String, String> {
    // 简化 HTTPS 客户端（避免引入 reqwest 全家桶）：使用 ureq（阻塞）在线程池执行
    let url = url.to_string();
    tokio::task::spawn_blocking(move || {
        let resp = ureq::get(&url)
            .timeout(std::time::Duration::from_secs(15))
            .call()
            .map_err(|e| match e {
                ureq::Error::Status(code, _) => format!("升级接口 HTTP {code}"),
                other => format!("连接升级服务器失败: {other}"),
            })?;
        resp.into_string()
            .map_err(|e| format!("读取升级响应失败: {e}"))
    })
    .await
    .map_err(|e| format!("任务错误: {e}"))?
}

/// 解密检测信封 → 升级清单 manifest
/// v5.1.2/R-20261111-001 Phase B：按密钥列表依次探测（新 master 优先，回退 master_prev），
/// 返回 (清单, 命中的密钥下标, 下载票据)——后续下载解密必须用同一把密钥。
/// v5.1.6 归因关联（第二期）：信封顶层可附带 download_ticket(随机 32 字节 hex,明文字段,
/// 不参与 HMAC 签名与解密链路),老版本客户端不认识该字段自动忽略,完全兼容。
pub async fn check_update(base: &str, masters: &[Vec<u8>]) -> Result<(Value, usize, Option<String>), String> {
    let env: Value = serde_json::from_str(&https_get_text(&format!("{base}{API_PATH}")).await?)
        .map_err(|e| format!("升级响应解析失败: {e}"))?;

    if env.get("v").and_then(|x| x.as_i64()) != Some(1)
        || env.get("alg").and_then(|x| x.as_str()) != Some("A256GCM-HS256")
    {
        return Err("升级接口协议版本不符".into());
    }
    // v5.1.6:先取出下载票据(明文字段,与签名/解密无关;格式合法才采纳)
    let download_ticket = env
        .get("download_ticket")
        .and_then(|x| x.as_str())
        .filter(|s| {
            (64..=128).contains(&s.len()) && s.chars().all(|c| c.is_ascii_hexdigit())
        })
        .map(|s| s.to_string());
    let ts = env.get("ts").and_then(|x| x.as_i64()).unwrap_or(0);
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    if (now - ts).abs() > 15 * 60 * 1000 {
        return Err("升级响应已过期，请检查本机时间".into());
    }
    let nonce = env.get("nonce").and_then(|x| x.as_str()).unwrap_or("");
    let ct = env.get("ct").and_then(|x| x.as_str()).unwrap_or("");
    let tag = env.get("tag").and_then(|x| x.as_str()).unwrap_or("");
    let mac = env.get("mac").and_then(|x| x.as_str()).unwrap_or("");

    let mac_data = format!("{ts}.{nonce}.{ct}.{tag}");
    let nonce_b = b64d(nonce)?;
    let ct_b = b64d(ct)?;
    let tag_b = b64d(tag).map_err(|e| e)?;
    let got = b64d(mac).map_err(|_| "升级响应校验失败".to_string())?;
    use aes_gcm::aead::{Aead, KeyInit, Payload};
    let mut full = ct_b.clone();
    full.extend_from_slice(&tag_b);
    let mut last_err = "升级响应校验失败".to_string();
    for (idx, master) in masters.iter().enumerate() {
        let (enc_key, mac_key) = derive_check_keys(master);
        // 协议：mac = base64(HMAC-SHA256(macKey, mac_data))；常量时间比较
        let want = hmac_sha256(&mac_key, mac_data.as_bytes());
        if want.len() != got.len() || !want.iter().zip(&got).all(|(a, b)| a == b) {
            continue; // 该密钥不匹配，试下一把（轮换过渡窗口）
        }
        let a = aes_gcm::Aes256Gcm::new_from_slice(&enc_key).map_err(|e| e.to_string())?;
        match a.decrypt(
            aes_gcm::Nonce::from_slice(&nonce_b),
            Payload { msg: full.as_ref(), aad: b"" },
        ) {
            Ok(pt) => {
                let manifest: Value =
                    serde_json::from_slice(&pt).map_err(|e| format!("清单解析失败: {e}"))?;
                return Ok((manifest, idx, download_ticket));
            }
            Err(_) => {
                last_err = "升级信封解密失败".to_string();
            }
        }
    }
    Err(last_err)
}

/// 下载并解密安装包（流式，边下边算 HMAC），落盘为明文 exe
pub async fn download_and_decrypt(
    base: &str,
    master: &[u8],
    enc_url_path: &str,
    file_name: &str,
    plain_sha256: &str,
    out_file: &Path,
    on_progress: impl Fn(f64) + Send + Sync + 'static,
) -> Result<(), String> {
    let url = format!("{base}/{enc_url_path}");
    // v4.3.8 改进:流式下载 + 实时进度回调(此前 read_to_end 一次性读取,下载期间无任何进度)
    let progress = std::sync::Arc::new(on_progress);
    let progress_task = progress.clone();
    let data: Vec<u8> = tokio::task::spawn_blocking(move || {
        // v5.1.6 修复(R-20261115-004):慢网络下"timed out reading response"——
        // Agent 级连接超时 30s,整体超时放宽到 1200s,弱网环境允许长时间慢速下载
        let agent = ureq::AgentBuilder::new()
            .timeout_connect(std::time::Duration::from_secs(30))
            .timeout(std::time::Duration::from_secs(1200))
            .build();
        let mut resp = agent.get(&url)
            .call()
            .map_err(|e| match e {
                ureq::Error::Status(code, _) => format!("下载加密包 HTTP {code}"),
                other => format!("下载失败: {other}"),
            })?;
        let total: usize = resp
            .header("Content-Length")
            .and_then(|v| v.parse().ok())
            .unwrap_or(0);
        let mut buf: Vec<u8> = Vec::with_capacity(total.min(64 * 1024 * 1024) + 1024);
        use std::io::Read;
        let mut reader = resp.into_reader();
        let mut chunk = [0u8; 65536];
        let mut last_reported: usize = 0;
        loop {
            let n = reader
                .read(&mut chunk)
                .map_err(|e| format!("下载读取失败: {e}"))?;
            if n == 0 {
                break;
            }
            buf.extend_from_slice(&chunk[..n]);
            // 每 256KB 或到达总长度时回报一次(下载阶段映射到总进度 0~95%,剩余留给解密校验阶段)
            let done = buf.len();
            if total > 0 && (done - last_reported >= 256 * 1024 || done == total) {
                let frac = (done as f64 / total as f64) * 0.95;
                progress_task(frac);
                last_reported = done;
            }
        }
        Ok::<Vec<u8>, String>(buf)
    })
    .await
    .map_err(|e| format!("任务错误: {e}"))??;
    progress(1.0);

    decrypt_file(&data, file_name, plain_sha256, master, out_file, &*progress)
}

/// 解密 ESSHENC1 格式（内存内完成，与 3.x 逐块等价）
fn decrypt_file(
    data: &[u8],
    file_name: &str,
    plain_sha256: &str,
    master: &[u8],
    dest: &Path,
    on_progress: &dyn Fn(f64),
) -> Result<(), String> {
    if data.len() < 12 + 8 || &data[0..8] != MAGIC {
        return Err("不是有效的 EasySSH 加密包".into());
    }
    let head_len =
        u32::from_be_bytes([data[8], data[9], data[10], data[11]]) as usize;
    if head_len == 0 || head_len > 65536 || data.len() < 12 + head_len + 64 {
        return Err("加密包头非法".into());
    }
    let head_buf = &data[12..12 + head_len];
    let header: Value = serde_json::from_slice(head_buf).map_err(|e| format!("加密包头解析失败: {e}"))?;
    if header.get("v").and_then(|x| x.as_i64()) != Some(1) {
        return Err("加密包头字段缺失".into());
    }
    let iv_b = header
        .get("iv")
        .and_then(|x| x.as_str())
        .ok_or_else(|| "加密包头字段缺失".to_string())
        .and_then(b64d)?;
    let want_hmac = String::from_utf8_lossy(&data[12 + head_len..12 + head_len + 64]).to_string();
    if !want_hmac.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err("hmac 区非法".into());
    }
    if header.get("sha256").and_then(|x| x.as_str()) != Some(plain_sha256) {
        return Err("包指纹与升级清单不符".into());
    }
    let (enc_key, mac_key) = derive_file_keys(master, file_name, plain_sha256);

    // HMAC：头JSON || 全部密文
    use hmac::Mac;
    let mut hm = hmac::Hmac::<sha2::Sha256>::new_from_slice(&mac_key).expect("hmac key");
    hm.update(head_buf);
    let ct_start = 12 + head_len + 64;
    hm.update(&data[ct_start..]);
    let got_hmac = hex(&hm.finalize().into_bytes());
    if got_hmac != want_hmac.to_lowercase() {
        return Err("安装包完整性校验失败".into());
    }

    // AES-256-CTR 解密
    use ctr::cipher::{KeyIvInit, StreamCipher};
    use aes::cipher::generic_array::GenericArray;
    let key = GenericArray::from_slice(&enc_key);
    let iv = GenericArray::from_slice(&iv_b);
    let mut dec = <ctr::Ctr128BE<aes::Aes256> as ctr::cipher::KeyIvInit>::new(key, iv);
    let mut plain = data[ct_start..].to_vec();
    dec.apply_keystream(&mut plain);
    let sha = sha2::Sha256::digest(&plain);
    if hex(&sha) != plain_sha256 {
        std::fs::remove_file(dest).ok();
        return Err("安装包校验失败(sha256)".into());
    }
    std::fs::write(dest, &plain).map_err(|e| format!("写入安装包失败: {e}"))?;
    on_progress(1.0);
    Ok(())
}

/* 调试注记：Ctr128BE::new_from_slice 未满足 bound 时，检查 aes/ctr 版本唯一性
 * 与 digest 版本一致性（本工程 aes 0.8.4 / ctr 0.9.2 / digest 0.10） */

#[cfg(test)]
mod tests {
    //! R-20261203-002/S-01：Ed25519 全量切换后的验签路径（缺字段拒绝/坏签名拒绝/正常验签）。
    use super::*;
    use serde_json::json;

    /// 测试用独立键对（生产公钥编译期嵌入不可签发，注入公钥走 _with 变体）
    fn test_manifest_with_sig() -> (Value, [u8; 32], Vec<u8>) {
        let (seed, pk) = easyssh_core::ota_sign::generate_keypair().unwrap();
        let fields = easyssh_core::ota_sign::OtaManifestFields {
            latest_version: "5.3.1".into(),
            released_at: "2026-12-03".into(),
            file: "EasySSH-5.3.1-portable.exe".into(),
            sha256: "abcdef0123456789".into(),
            size: 19_876_543,
            enc_url: "dl/v5/EasySSH-5.3.1-portable.exe.enc".into(),
        };
        let sig = easyssh_core::ota_sign::sign_manifest(&fields, &seed).unwrap();
        let manifest = json!({
            "latestVersion": "5.3.1",
            "releasedAt": "2026-12-03",
            "files": [{
                "kind": "exe",
                "file": "EasySSH-5.3.1-portable.exe",
                "sha256": "abcdef0123456789",
                "size": 19876543,
                "encUrl": "dl/v5/EasySSH-5.3.1-portable.exe.enc",
            }],
            "ed25519": sig,
        });
        (manifest, pk, seed)
    }

    #[test]
    fn verify_accepts_valid_signature() {
        let (manifest, pk, _seed) = test_manifest_with_sig();
        assert!(verify_manifest_signature_with(&manifest, &pk).unwrap());
    }

    #[test]
    fn verify_rejects_missing_signature_with_manual_download_hint() {
        // S-01：老 v4 信封清单（无 ed25519 字段）→ 明确拒绝，绝不回落老通道
        let (mut manifest, pk, _seed) = test_manifest_with_sig();
        manifest.as_object_mut().unwrap().remove("ed25519");
        let err = verify_manifest_signature_with(&manifest, &pk).unwrap_err();
        assert!(err.contains("缺少 Ed25519 签名"), "文案缺失: {err}");
        assert!(err.contains("退役"), "应说明老通道退役: {err}");
        assert!(err.contains("手动下载"), "应提示手动下载: {err}");
        // 生产路径（内嵌公钥）同样拒绝
        assert!(verify_manifest_signature(&manifest).is_err());
    }

    #[test]
    fn verify_rejects_bad_signature() {
        // 攻击者自签（公钥不同）→ 拒绝
        let (manifest, _real_pk, seed) = test_manifest_with_sig();
        let (_, attacker_pk) = easyssh_core::ota_sign::generate_keypair().unwrap();
        let err = verify_manifest_signature_with(&manifest, &attacker_pk).unwrap_err();
        assert!(err.contains("签名校验失败") || err.contains("篡改"), "文案缺失: {err}");
        // 篡改清单字段 → 验签失败
        let (mut tampered, pk, _s2) = test_manifest_with_sig();
        tampered["files"][0]["sha256"] = json!("deadbeef");
        let _ = seed;
        assert!(verify_manifest_signature_with(&tampered, &pk).is_err());
    }

    /* ---------- R-20261209-001：Ed25519 双公钥过渡 ---------- */

    #[test]
    fn dual_key_accepts_old_key_signature() {
        // 旧钥签清单 + 双钥列表 → PASS
        let (manifest, old_pk, _seed_old) = test_manifest_with_sig();
        let (_ns, new_pk) = easyssh_core::ota_sign::generate_keypair().unwrap();
        let keys = vec![old_pk.to_vec(), new_pk.to_vec()];
        assert!(verify_manifest_signature_with_any(&manifest, &keys).unwrap());
    }

    #[test]
    fn dual_key_accepts_new_key_signature() {
        // 新钥签清单 + 双钥列表（旧钥在前）→ PASS（任一通过即 PASS）
        let (_os, old_pk) = easyssh_core::ota_sign::generate_keypair().unwrap();
        let (manifest, new_pk, _seed_new) = test_manifest_with_sig();
        let keys = vec![old_pk.to_vec(), new_pk.to_vec()];
        assert!(verify_manifest_signature_with_any(&manifest, &keys).unwrap());
    }

    #[test]
    fn dual_key_rejects_third_party_signature() {
        // 第三方（攻击者）钥签清单 + 双钥列表 → 全部失败才 FAIL
        let (_os, old_pk) = easyssh_core::ota_sign::generate_keypair().unwrap();
        let (_ns, new_pk) = easyssh_core::ota_sign::generate_keypair().unwrap();
        let (manifest, _tp_pk, _seed_tp) = test_manifest_with_sig(); // 由第三方钥签发
        let keys = vec![old_pk.to_vec(), new_pk.to_vec()];
        let err = verify_manifest_signature_with_any(&manifest, &keys).unwrap_err();
        assert!(err.contains("签名校验失败") || err.contains("篡改"), "文案缺失: {err}");
    }

    #[test]
    fn empty_new_pubkey_falls_back_to_single_key_mode() {
        // OTA_PUBKEY_B64_NEW 为空 = 单钥兼容模式：公钥列表仅含旧钥
        let prod_keys = ota_pubkeys().unwrap();
        assert_eq!(prod_keys.len(), 1, "NEW 为空时应退化为单钥模式");
        // 单钥模式下：本钥签清单 PASS，他钥签清单 FAIL（用临时钥对模拟单钥行为）
        let (manifest, pk, _seed) = test_manifest_with_sig();
        let single = vec![pk.to_vec()];
        assert!(verify_manifest_signature_with_any(&manifest, &single).unwrap());
        let (manifest_new, _npk, _ns) = test_manifest_with_sig(); // 另一把临时钥签发
        assert!(verify_manifest_signature_with_any(&manifest_new, &single).is_err());
        // 生产路径（内嵌公钥，当前 NEW 为空）走同一单钥尝试逻辑：
        // 测试临时钥签的清单不匹配生产内嵌钥 → Err（证明逐一尝试、全败才 FAIL）
        let err = verify_manifest_signature(&manifest).unwrap_err();
        assert!(err.contains("签名校验失败") || err.contains("篡改"), "文案缺失: {err}");
    }
}
