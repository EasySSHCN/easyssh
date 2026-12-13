/*! Android 自建 OTA：清单结构 + Ed25519 规范化签名/验签（纯数据，无网络、无 uniffi）。
 *
 * 与桌面版 [`crates/easyssh-core/src/ota_sign.rs`] 同构但**字段集不同**：
 * - 桌面版签 `latestVersion/releasedAt/file/sha256/size/encUrl`（exe 加密包通道）；
 * - 安卓版按 `versionCode` 判定升级，下载地址直接就是 APK 公网 URL，且不再有 size/encUrl，
 *   因此定义独立的规范化协议；两侧各自持有独立密钥，互不交叉校验。
 *
 * 本文件被两处编译：
 *   1. `crate::ota`（客户端验签 / 下载校验）—— `pub mod ota_canon;`
 *   2. `src/bin/ota-sign.rs`（发布侧离线签名工具）—— `#[path = "../ota_canon.rs"]`
 * 共用同一份 `canonical_message()`，签名与验签逐字节一致，不会漂移。
 *
 * # 规范化消息（协议 V1）
 * ```text
 * ESSH-ANDROID-OTA-MANIFEST-SIG-V1
 * version=5.4.0
 * versionCode=5040000
 * apkUrl=https://ota.example.com/ota/android/apk/EasySSH-android-5.4.0.apk
 * sha256=<64 位小写 hex>
 * notes=<notes 单行转义文本>
 * releaseDate=2026-12-10
 * ```
 * `notes` 允许任意文本，但必须先转义成单行：`\` → `\\`、`\n` → 字面 `\n`、`\r` 丢弃。
 * 这样「一行一字段」的拼接没有歧义，也无法通过塞换行伪造其它字段。
 * `sha256` 统一小写（服务端大小写漂移容忍，与桌面版同策略）。
 */
use base64::Engine;
use serde::{Deserialize, Serialize};

/// 规范化消息协议版本（改字段集必须递增，并同步客户端与发布脚本）
pub const OTA_SIG_PROTOCOL: &str = "ESSH-ANDROID-OTA-MANIFEST-SIG-V1";

/// 清单 JSON 中的签名字段名
pub const OTA_SIG_FIELD: &str = "signature";

/// 安卓 OTA 清单（`manifest.json` 根对象）。
///
/// 服务端只放静态文件：`manifest.json` + `apk/*.apk`。客户端拿到清单后
/// 先验签（覆盖除 signature 外的全部字段），再按 versionCode 决定是否升级，
/// 下载完成后再核对 sha256，两道校验缺一不可。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OtaManifest {
    /// 展示用版本名（如 "5.4.0"）
    #[serde(default)]
    pub version: String,
    /// 整数版本号，Android `versionCode`；升级判定唯一依据
    #[serde(default)]
    pub version_code: u64,
    /// APK 直链（http/https）
    #[serde(default)]
    pub apk_url: String,
    /// APK 的 SHA-256（hex，比较时大小写不敏感）
    #[serde(default)]
    pub sha256: String,
    /// 更新说明（可含换行，签名前按规范化转义）
    #[serde(default)]
    pub notes: String,
    /// 发布日期（"YYYY-MM-DD"，仅展示）
    #[serde(default)]
    pub release_date: String,
    /// 64 字节 Ed25519 签名的 base64；客户端缺失即拒绝
    #[serde(default)]
    pub signature: String,
}

impl OtaManifest {
    /// 规范化待签名字符串：`协议行 + 6 个字段行`，顺序固定。
    /// 发布侧签名工具与客户端验签共用本函数，逐字节一致。
    pub fn canonical_message(&self) -> Vec<u8> {
        format!(
            "{}\nversion={}\nversionCode={}\napkUrl={}\nsha256={}\nnotes={}\nreleaseDate={}\n",
            OTA_SIG_PROTOCOL,
            self.version,
            self.version_code,
            self.apk_url,
            self.sha256.to_ascii_lowercase(),
            escape_single_line(&self.notes),
            self.release_date,
        )
        .into_bytes()
    }

    /// 字段自检：缺字段/类型不符/URL 非 http(s)/摘要长度不对 → 明确报错，绝不静默放行。
    pub fn validate(&self) -> Result<(), String> {
        if self.version.trim().is_empty() {
            return Err("OTA_FORMAT|清单缺少 version".into());
        }
        if self.version_code == 0 {
            return Err("OTA_FORMAT|清单 versionCode 非法（0）".into());
        }
        if !is_http_url(&self.apk_url) {
            return Err(format!("OTA_FORMAT|apkUrl 非 http(s) 地址: {}", self.apk_url));
        }
        if self.sha256.trim().len() != 64 || !self.sha256.trim().chars().all(|c| c.is_ascii_hexdigit()) {
            return Err("OTA_FORMAT|sha256 必须是 64 位 hex 字符串".into());
        }
        Ok(())
    }

    /// 验签（客户端）。签名缺失与签名非法分别报错，便于 UI 分类。
    pub fn verify(&self, pubkey32: &[u8]) -> Result<(), String> {
        if self.signature.trim().is_empty() {
            return Err(format!("OTA_SIG|清单缺少 {OTA_SIG_FIELD} 字段（签名缺失，拒绝安装）"));
        }
        let sig = b64d(self.signature.trim()).map_err(|e| format!("OTA_SIG|签名字段 base64 解码失败: {e}"))?;
        if sig.len() != 64 {
            return Err(format!("OTA_SIG|签名长度非法({} != 64)", sig.len()));
        }
        let pk: [u8; 32] = pubkey32
            .try_into()
            .map_err(|_| "OTA_SIG|公钥长度非法(必须 32 字节)".to_string())?;
        let vk = ed25519_dalek::VerifyingKey::from_bytes(&pk)
            .map_err(|e| format!("OTA_SIG|公钥解析失败: {e}"))?;
        let sig = ed25519_dalek::Signature::from_bytes(
            &sig.as_slice().try_into().map_err(|_| "OTA_SIG|签名长度非法".to_string())?,
        );
        use ed25519_dalek::Verifier as _;
        vk.verify(&self.canonical_message(), &sig)
            .map_err(|_| "OTA_SIG|清单签名校验失败（被篡改或非官方发布）".to_string())
    }
}

/// UNIX 秒时钟（`ota_check` 回包的 fetchedAt 用）
pub fn unix_secs() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

/// 单行转义：保证 notes 不引入额外行（防拼接歧义）
pub fn escape_single_line(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for c in s.chars() {
        match c {
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => {}
            _ => out.push(c),
        }
    }
    out
}

fn is_http_url(url: &str) -> bool {
    let u = url.trim();
    (u.starts_with("https://") || u.starts_with("http://")) && u.len() > 8
}

/* ============================ 发布侧（签名工具用） ============================ */

/// 用 32 字节私钥种子签名，返回 64 字节签名的 base64。
pub fn sign_manifest(m: &OtaManifest, seed32: &[u8]) -> Result<String, String> {
    use ed25519_dalek::Signer as _;
    let seed: [u8; 32] = seed32
        .try_into()
        .map_err(|_| "OTA_SIG|私钥种子长度非法(必须 32 字节)".to_string())?;
    let sk = ed25519_dalek::SigningKey::from_bytes(&seed);
    Ok(b64e(&sk.sign(&m.canonical_message()).to_bytes()))
}

/// 由私钥种子推导公钥（keygen 与公钥内嵌用）
pub fn pubkey_from_seed(seed32: &[u8]) -> Result<[u8; 32], String> {
    let seed: [u8; 32] = seed32
        .try_into()
        .map_err(|_| "OTA_SIG|私钥种子长度非法(必须 32 字节)".to_string())?;
    Ok(ed25519_dalek::SigningKey::from_bytes(&seed).verifying_key().to_bytes())
}

/// 公钥指纹：SHA-256(公钥) 前 16 hex（设置页 / 发布日志展示用）
pub fn pubkey_fingerprint(pubkey32: &[u8]) -> String {
    use sha2::Digest as _;
    let d = sha2::Sha256::digest(pubkey32);
    d.iter().take(8).map(|b| format!("{b:02x}")).collect()
}

/// 随机生成 Ed25519 密钥对（keygen）
pub fn generate_keypair() -> Result<(Vec<u8>, [u8; 32]), String> {
    use rand::RngCore as _;
    let mut seed = vec![0u8; 32];
    rand::thread_rng().fill_bytes(&mut seed);
    let pk = pubkey_from_seed(&seed)?;
    Ok((seed, pk))
}

pub fn b64d(s: &str) -> Result<Vec<u8>, base64::DecodeError> {
    base64::engine::general_purpose::STANDARD.decode(s)
}

pub fn b64e(b: &[u8]) -> String {
    base64::engine::general_purpose::STANDARD.encode(b)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> OtaManifest {
        OtaManifest {
            version: "5.4.0".into(),
            version_code: 5040000,
            apk_url: "https://ota.example.com/ota/android/apk/EasySSH-android-5.4.0.apk".into(),
            sha256: "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789".into(),
            notes: "修复：\n终端粘贴丢字符\\n 之类".into(),
            release_date: "2026-12-10".into(),
            signature: String::new(),
        }
    }

    #[test]
    fn sign_verify_roundtrip_and_tamper() {
        let (seed, pk) = generate_keypair().unwrap();
        let mut m = sample();
        m.signature = sign_manifest(&m, &seed).unwrap();
        m.validate().unwrap();
        assert!(m.verify(&pk).is_ok());

        // 任一关键字段被改 → 验签失败（versionCode / apkUrl / sha256 / notes / 日期 / 版本名）
        let mut t = m.clone();
        t.version_code += 1;
        assert!(t.verify(&pk).is_err());
        let mut t = m.clone();
        t.apk_url = "https://evil.example.com/x.apk".into();
        assert!(t.verify(&pk).is_err());
        let mut t = m.clone();
        t.sha256 = "0".repeat(64);
        assert!(t.verify(&pk).is_err());
        let mut t = m.clone();
        t.notes = "后门".into();
        assert!(t.verify(&pk).is_err());
        let mut t = m.clone();
        t.release_date = "2027-01-01".into();
        assert!(t.verify(&pk).is_err());
        let mut t = m.clone();
        t.version = "99.0".into();
        assert!(t.verify(&pk).is_err());

        // 换一把公钥（攻击者自签）→ 拒绝
        let (_, other_pk) = generate_keypair().unwrap();
        assert!(m.verify(&other_pk).is_err());
    }

    #[test]
    fn sha256_case_insensitive() {
        let (seed, pk) = generate_keypair().unwrap();
        let mut m = sample();
        m.signature = sign_manifest(&m, &seed).unwrap();
        let mut upper = m.clone();
        upper.sha256 = m.sha256.to_uppercase();
        // 签名基于小写归一化，服务端大小写漂移不影响验签
        assert!(upper.verify(&pk).is_ok());
    }

    #[test]
    fn notes_escaping_prevents_field_forgery() {
        // notes 里塞换行 + 伪字段，签名后仍只占一行，无法伪造 releaseDate 等字段
        let (seed, pk) = generate_keypair().unwrap();
        let mut m = sample();
        m.notes = "正常\nreleaseDate=1970-01-01".into();
        let msg = String::from_utf8(m.canonical_message()).unwrap();
        assert_eq!(msg.lines().count(), 7, "canonical message must stay 1+6 lines: {msg}");
        assert!(msg.contains("releaseDate=2026-12-10"));
        m.signature = sign_manifest(&m, &seed).unwrap();
        assert!(m.verify(&pk).is_ok());
    }

    #[test]
    fn validate_rejects_bad_fields() {
        let mut m = sample();
        m.apk_url = "ftp://x".into();
        assert!(m.validate().is_err());
        let mut m = sample();
        m.sha256 = "xyz".into();
        assert!(m.validate().is_err());
        let mut m = sample();
        m.version_code = 0;
        assert!(m.validate().is_err());
        // 空签名的清单必须被明确拒绝
        assert!(sample().verify(&[0u8; 32]).is_err());
    }

    #[test]
    fn json_field_names_are_camel_case() {
        let j = serde_json::to_value(sample()).unwrap();
        for k in ["version", "versionCode", "apkUrl", "sha256", "notes", "releaseDate", "signature"] {
            assert!(j.get(k).is_some(), "missing field {k} in {j}");
        }
    }
}
