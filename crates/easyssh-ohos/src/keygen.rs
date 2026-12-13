/* E5：密钥对生成（移植自 src-tauri/src/key.rs::generate 的本机生成部分）。
 *
 * 与桌面版差异（移动端形态）：
 * - 不落盘：桌面版写入 <baseDir>/keys/id_ed25519_easyssh(.pub) 并幂等复用；
 *   移动端私钥/公钥行以 PEM 文本返回给 ArkTS，由 UI 存 securestore 加密存储
 *   （Me.ets 密钥管理 meKey.<id> 同款通道），Android/OHOS 无 DPAPI 概念。
 * - 支持 ed25519 与 rsa（russh_keys 0.45 KeyPair::generate_ed25519 /
 *   generate_rsa(bits, SHA2_256)），algo="ed25519" 默认。
 * - passphrase 非空 → PKCS#8 加密 PEM（-----BEGIN ENCRYPTED PRIVATE KEY-----，
 *   russh_keys::encode_pkcs8_pem_encrypted，16 轮派生），OpenSSH 工具链原生可读。
 *
 * 公钥行格式："<algo> <base64 wire> easyssh-mobile-<comment>"，write_public_key_base64
 * 输出（与 ssh-keygen -y 一致）；指纹 SHA256:xxxx（OpenSSH 口径，与 sshLastHostFingerprint
 * 同算法），可直接贴服务器 authorized_keys。
 */
use napi_derive_ohos::napi;
use russh_keys::key::{KeyPair, SignatureHash};
use russh_keys::{encode_pkcs8_pem, encode_pkcs8_pem_encrypted, write_public_key_base64};

use crate::logx;

/// 公开：UNIX 秒 → "YYYY-MM-DD"（UTC，无 chrono 依赖，桌面版 key.rs 同款民用历算法）
fn date_today() -> String {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let (y, m, d) = civil_from_days((secs / 86400) as i64);
    format!("{y:04}-{m:02}-{d:02}")
}

fn civil_from_days(z: i64) -> (i64, u32, u32) {
    let z = z + 719468;
    let era = if z >= 0 { z } else { z - 146096 } / 146097;
    let doe = (z - era * 146097) as u64;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let m = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    (if m <= 2 { y + 1 } else { y }, m, d)
}

fn generate_keypair(algo: &str, bits: u32) -> Result<KeyPair, String> {
    match algo {
        "ed25519" => KeyPair::generate_ed25519().ok_or_else(|| "生成 ed25519 密钥失败".to_string()),
        "rsa" => {
            // russh-keys 后端对 <2048 也肯生成，安全下限在此显式挡住
            // （上限 8192 防移动端生成卡死数分钟；入口 clamp 仅是归一，不是防线）
            if !(2048..=8192).contains(&bits) {
                return Err(format!("KEYGEN|rsa bits 须在 2048..=8192，收到 {bits}"));
            }
            KeyPair::generate_rsa(bits as usize, SignatureHash::SHA2_256)
                .ok_or_else(|| format!("生成 rsa-{bits} 密钥失败"))
        }
        other => Err(format!("KEYGEN:algo 仅支持 ed25519/rsa，收到 {other}")),
    }
}

/// 生成主体：返回 JSON Value（key_generate 入口转字符串）。
fn generate_inner(algo: &str, bits: u32, passphrase: Option<&str>) -> Result<serde_json::Value, String> {
    let pass = passphrase.unwrap_or("").trim().to_string();
    let kp_full = generate_keypair(algo, bits)?;

    // 公钥行："<algo> <b64(wire)> easyssh-mobile-<date>"
    let pub_key = kp_full
        .clone_public_key()
        .map_err(|e| format!("生成公钥失败: {e}"))?;
    let mut pub_buf: Vec<u8> = Vec::new();
    write_public_key_base64(&mut pub_buf, &pub_key)
        .map_err(|e| format!("编码公钥行失败: {e}"))?;
    let base_line = String::from_utf8_lossy(&pub_buf).trim().to_string();
    let pub_line = format!("{base_line} easyssh-mobile-{}", date_today());

    // 指纹（SHA256 base64 nopad，OpenSSH 口径）
    let fingerprint = format!("SHA256:{}", pub_key.fingerprint());

    // 私钥 PEM：passphrase 非空 → 加密 PKCS#8；空 → 明文 PKCS#8
    let mut pem: Vec<u8> = Vec::new();
    let encrypted = !pass.is_empty();
    if encrypted {
        encode_pkcs8_pem_encrypted(&kp_full, pass.as_bytes(), 16, &mut pem)
            .map_err(|e| format!("加密编码私钥失败: {e}"))?;
    } else {
        encode_pkcs8_pem(&kp_full, &mut pem).map_err(|e| format!("编码私钥失败: {e}"))?;
    }
    let private_key_pem = String::from_utf8(pem).map_err(|_| "私钥 PEM 非法 UTF-8".to_string())?;

    let effective_bits = if algo == "rsa" { bits } else { 0 };
    Ok(serde_json::json!({
        "algo": algo,
        "bits": effective_bits,
        "encrypted": encrypted,
        "privateKeyPem": private_key_pem,
        "pubLine": pub_line,
        "fingerprint": fingerprint,
    }))
}

/// ArkTS 入口：keyGenerate(algo, bits, passphrase) —— 生成 OpenSSH 可用的密钥对。
/// - algo："ed25519"（默认/推荐）| "rsa"；bits 仅 rsa 生效（默认 3072，clamp 2048..=8192）。
/// - passphrase：可选；非空 → PKCS#8 加密私钥（encrypted=true），空 → 明文 PEM。
/// 返回 JSON 字符串 {algo,bits,encrypted,privateKeyPem,pubLine,fingerprint}：
///   privateKeyPem 存 securestore（meKey.<id>），pubLine 贴服务器 authorized_keys，
///   fingerprint 供 UI 列表展示。失败 Err(KEYGEN:/生成... 前缀文本)。
#[napi]
pub async fn key_generate(
    algo: Option<String>,
    bits: Option<u32>,
    passphrase: Option<String>,
) -> napi_ohos::Result<String> {
    let algo = algo.unwrap_or_else(|| "ed25519".into());
    let algo_l = algo.trim().to_lowercase();
    // RSA bits 边界：2048 起步（低于 2048 拒绝），上限 8192 防移动端生成卡死数分钟
    let bits = if algo_l == "rsa" {
        bits.unwrap_or(3072).clamp(2048, 8192)
    } else {
        bits.unwrap_or(0)
    };
    match generate_inner(&algo_l, bits, passphrase.as_deref()) {
        Ok(j) => {
            logx::info(&format!(
                "keyGenerate: {}{} {}",
                algo_l,
                if algo_l == "rsa" { format!("-{bits}") } else { String::new() },
                if j["encrypted"].as_bool().unwrap_or(false) { "encrypted" } else { "plain" },
            ));
            Ok(j.to_string())
        }
        Err(e) => Err(logx::napi_err("keyGenerate", format!("KEYGEN|{e}"))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ed25519_roundtrip_fields() {
        let v = generate_inner("ed25519", 0, None).unwrap();
        assert!(v["privateKeyPem"]
            .as_str()
            .unwrap()
            .starts_with("-----BEGIN PRIVATE KEY-----"));
        assert!(v["pubLine"].as_str().unwrap().starts_with("ssh-ed25519 "));
        assert!(v["fingerprint"].as_str().unwrap().starts_with("SHA256:"));
        assert_eq!(v["encrypted"], false);
    }

    #[test]
    fn ed25519_passphrase_encrypted() {
        let v = generate_inner("ed25519", 0, Some("secret-pass")).unwrap();
        assert!(v["privateKeyPem"]
            .as_str()
            .unwrap()
            .starts_with("-----BEGIN ENCRYPTED PRIVATE KEY-----"));
        assert_eq!(v["encrypted"], true);
        // 加密私钥能被同栈 decode_secret_key + passphrase 解回（UI 登录路径语义）
        let kp = russh_keys::decode_secret_key(v["privateKeyPem"].as_str().unwrap(), Some("secret-pass"));
        assert!(kp.is_ok());
        // 错口令必须失败
        assert!(russh_keys::decode_secret_key(v["privateKeyPem"].as_str().unwrap(), Some("wrong")).is_err());
    }

    #[test]
    fn rsa_rejects_small_bits() {
        assert!(generate_inner("rsa", 1024, None).is_err());
        assert!(generate_inner("rsa", 2048, None).is_ok());
    }

    #[test]
    fn unknown_algo_rejected() {
        assert!(generate_inner("dsa", 0, None).is_err());
    }
}
