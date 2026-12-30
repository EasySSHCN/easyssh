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

/* ============================ 统一 mobile 清单（easymobile-ota-v1） ============================ */

/// 统一移动清单 schema 标识（M0 报告 §5；与 iOS/鸿蒙/Android 共用）
pub const MOBILE_SCHEMA: &str = "easymobile-ota-v1";

/// EasySSH 各端统一 appId（Android packageName / HarmonyOS bundleName）
pub const ANDROID_APP_ID: &str = "cn.easyssh.app";

/// 统一 mobile 清单根对象。字段全部 camelCase（serde rename_all）。
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MobileManifest {
    #[serde(default)]
    pub schema: String,
    #[serde(default)]
    pub generated_at: String,
    #[serde(default)]
    pub platforms: MobilePlatforms,
}

/// 平台容器：android / harmony 均可缺省（Option）。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MobilePlatforms {
    #[serde(default)]
    pub android: Option<MobilePlatform>,
    #[serde(default)]
    pub harmony: Option<MobilePlatform>,
}

/// 单个平台（appId + variants）。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MobilePlatform {
    #[serde(default)]
    pub app_id: String,
    #[serde(default)]
    pub variants: Vec<MobileVariant>,
}

/// 单个发布变体（平台 + channel + abi + minSdk/api + versionCode 唯一）。
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MobileVariant {
    #[serde(default)]
    pub version: String,
    #[serde(default)]
    pub version_code: u64,
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub sha256: String,
    #[serde(default)]
    pub size: u64,
    #[serde(default)]
    pub abi: String,
    #[serde(default)]
    pub min_sdk: Option<u32>,
    #[serde(default)]
    pub api: Option<u32>,
    #[serde(default)]
    pub channel: String,
    #[serde(default)]
    pub min_version: String,
    #[serde(default)]
    pub notes: String,
    #[serde(default)]
    pub published_at: String,
    /// 0..=100；缺失/越界均拒绝（保守：避免缺字段被当作全量）
    #[serde(default)]
    pub rollout_percent: Option<u16>,
}

fn is_https_url(url: &str) -> bool {
    let u = url.trim();
    if !u.starts_with("https://") {
        return false;
    }
    let rest = &u["https://".len()..];
    !rest.is_empty() && !rest.starts_with('/')
}

fn validate_mobile_variant(v: &MobileVariant, android: bool, idx: usize) -> Result<(), String> {
    if v.version.trim().is_empty() {
        return Err(format!("OTA_FORMAT|variants[{idx}].version 不能为空"));
    }
    if v.version_code == 0 {
        return Err(format!("OTA_FORMAT|variants[{idx}].versionCode 必须 > 0"));
    }
    if !is_https_url(&v.url) {
        return Err(format!("OTA_FORMAT|variants[{idx}].url 必须为 https:// 地址"));
    }
    let sha = v.sha256.trim();
    if sha.len() != 64 || !sha.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err(format!("OTA_FORMAT|variants[{idx}].sha256 必须为 64 位 hex 字符串"));
    }
    if v.size == 0 {
        return Err(format!("OTA_FORMAT|variants[{idx}].size 必须 > 0"));
    }
    if v.abi.trim().is_empty() {
        return Err(format!("OTA_FORMAT|variants[{idx}].abi 不能为空"));
    }
    if v.channel != "stable" && v.channel != "beta" {
        return Err(format!("OTA_FORMAT|variants[{idx}].channel 仅支持 stable/beta"));
    }
    match v.rollout_percent {
        Some(p) if p <= 100 => {}
        _ => return Err(format!("OTA_FORMAT|variants[{idx}].rolloutPercent 必须在 0..=100")),
    }
    if android && !matches!(v.min_sdk, Some(s) if s > 0) {
        return Err(format!("OTA_FORMAT|variants[{idx}].minSdk 缺失或非法（Android 必须 > 0）"));
    }
    Ok(())
}

/// 校验统一 mobile 清单字段（不验签；调用方必须先完成原始字节验签或本地生成后自检）。
pub fn validate_mobile(m: &MobileManifest) -> Result<(), String> {
    if m.schema.trim() != MOBILE_SCHEMA {
        return Err(format!(
            "OTA_FORMAT|schema 必须为 {MOBILE_SCHEMA}（实际: {}）",
            m.schema.trim()
        ));
    }
    if m.platforms.android.is_none() && m.platforms.harmony.is_none() {
        return Err("OTA_FORMAT|清单缺少平台数据（android/harmony 均为空）".into());
    }
    if let Some(p) = &m.platforms.android {
        if p.app_id.trim().is_empty() {
            return Err("OTA_FORMAT|android 平台缺少 appId".into());
        }
        if p.app_id.trim() != ANDROID_APP_ID {
            return Err(format!(
                "OTA_FORMAT|android appId 不匹配（期望 {ANDROID_APP_ID}，实际 {}）",
                p.app_id.trim()
            ));
        }
        if p.variants.is_empty() {
            return Err("OTA_FORMAT|android 平台缺少 variants".into());
        }
        for (i, v) in p.variants.iter().enumerate() {
            validate_mobile_variant(v, true, i)?;
        }
    }
    if let Some(p) = &m.platforms.harmony {
        if p.app_id.trim().is_empty() {
            return Err("OTA_FORMAT|harmony 平台缺少 appId".into());
        }
        if p.variants.is_empty() {
            return Err("OTA_FORMAT|harmony 平台缺少 variants".into());
        }
        for (i, v) in p.variants.iter().enumerate() {
            validate_mobile_variant(v, false, i)?;
        }
    }
    Ok(())
}

/// **先验签原始字节，再解析 JSON 并校验字段**。失败前缀：签名类 `OTA_SIG|`、格式类 `OTA_FORMAT|`。
/// `.sig`：Ed25519 对 `manifest.json` 原始字节的 64 字节签名，标准 base64 单行（允许末尾换行）。
pub fn verify_mobile_manifest_bytes(
    manifest_bytes: &[u8],
    sig_b64: &str,
    pubkey32: &[u8],
) -> Result<MobileManifest, String> {
    let raw = b64d(sig_b64.trim())
        .map_err(|e| format!("OTA_SIG|签名 base64 解码失败: {e}"))?;
    if raw.len() != 64 {
        return Err(format!("OTA_SIG|签名长度非法({} != 64)", raw.len()));
    }
    let pk: [u8; 32] = pubkey32
        .try_into()
        .map_err(|_| "OTA_SIG|公钥长度非法(必须 32 字节)".to_string())?;
    let vk = ed25519_dalek::VerifyingKey::from_bytes(&pk)
        .map_err(|e| format!("OTA_SIG|公钥解析失败: {e}"))?;
    let sig_arr: [u8; 64] = raw
        .as_slice()
        .try_into()
        .map_err(|_| "OTA_SIG|签名长度非法".to_string())?;
    let sig = ed25519_dalek::Signature::from_bytes(&sig_arr);
    use ed25519_dalek::Verifier as _;
    // 1) 先验签原始字节（任何 JSON 解析都在验签之后）
    vk.verify(manifest_bytes, &sig)
        .map_err(|_| "OTA_SIG|清单原始字节签名校验失败（清单被篡改或签名无效）".to_string())?;
    // 2) 再解析 + 字段校验
    let m: MobileManifest = serde_json::from_slice(manifest_bytes)
        .map_err(|e| format!("OTA_FORMAT|mobile 清单 JSON 解析失败: {e}"))?;
    validate_mobile(&m)?;
    Ok(m)
}

/// 灰度分桶：`sha256("{install_id}:{channel}:{version_code}")` 取前 8 字节按**大端**解释后 `% 100`。
/// 结果恒定 0..=99；同设备同渠道同 versionCode 桶稳定。
pub fn rollout_bucket(install_id: &str, channel: &str, version_code: u64) -> u8 {
    use sha2::Digest as _;
    let input = format!("{install_id}:{channel}:{version_code}");
    let digest = sha2::Sha256::digest(input.as_bytes());
    let mut be = [0u8; 8];
    be.copy_from_slice(&digest[..8]);
    (u64::from_be_bytes(be) % 100) as u8
}

/// 灰度是否命中：`rollout_percent >= 100` 恒命中；否则 `bucket < rollout_percent` 命中。
pub fn rollout_included(install_id: &str, channel: &str, version_code: u64, rollout_percent: u16) -> bool {
    if rollout_percent >= 100 {
        return true;
    }
    rollout_bucket(install_id, channel, version_code) < rollout_percent.min(100) as u8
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

    /* ---------------- 统一 mobile 清单（easymobile-ota-v1） ---------------- */

    /// RFC 8032 §7.1 TEST 1 的测试私钥种子（仅测试用，非发布钥）
    const RFC_TEST1_SEED: [u8; 32] = [
        0x9d, 0x61, 0xb1, 0x9d, 0xef, 0xfd, 0x5a, 0x60, 0xba, 0x84, 0x4a, 0xf4, 0x92, 0xec, 0x2c,
        0xc4, 0x44, 0x49, 0xc5, 0x69, 0x7b, 0x32, 0x69, 0x19, 0x70, 0x3b, 0xac, 0x03, 0x1c, 0xae,
        0x7f, 0x60,
    ];
    const RFC_TEST1_PK_HEX: &str = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a";

    fn test_signing_key() -> ed25519_dalek::SigningKey {
        ed25519_dalek::SigningKey::from_bytes(&RFC_TEST1_SEED)
    }

    fn test_pubkey() -> [u8; 32] {
        test_signing_key().verifying_key().to_bytes()
    }

    fn hex_of(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{b:02x}")).collect()
    }

    fn sign_raw(bytes: &[u8]) -> String {
        use ed25519_dalek::Signer as _;
        b64e(&test_signing_key().sign(bytes).to_bytes())
    }

    fn mobile_json_with(overrides: &[(&str, serde_json::Value)]) -> String {
        let mut v = serde_json::json!({
            "schema": "easymobile-ota-v1",
            "generatedAt": "2026-12-20T02:00:00Z",
            "platforms": {
                "android": {
                    "appId": "cn.easyssh.app",
                    "variants": [{
                        "version": "5.4.0",
                        "versionCode": 5040000,
                        "url": "https://easyssh.cn/ota/mobile/android/EasySSH-android-5.4.0-arm64-v8a.apk",
                        "sha256": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
                        "size": 16424347,
                        "abi": "arm64-v8a",
                        "minSdk": 26,
                        "channel": "stable",
                        "minVersion": "5.3.10",
                        "notes": "修复：测试说明",
                        "publishedAt": "2026-12-20T02:00:00Z",
                        "rolloutPercent": 100
                    }]
                }
            }
        });
        for (path, val) in overrides {
            let mut cur = &mut v;
            let segs: Vec<&str> = path.split('.').collect();
            for seg in &segs[..segs.len() - 1] {
                cur = if let Ok(idx) = seg.parse::<usize>() {
                    cur.get_mut(idx).unwrap_or_else(|| panic!("missing index in {path}"))
                } else {
                    cur.get_mut(*seg).unwrap_or_else(|| panic!("missing path {path}"))
                };
            }
            let obj = cur.as_object_mut().unwrap();
            let last = segs[segs.len() - 1];
            if val.is_null() {
                obj.remove(last);
            } else {
                obj.insert(last.to_string(), val.clone());
            }
        }
        serde_json::to_string(&v).unwrap()
    }

    #[test]
    fn mobile_test_key_is_rfc8032_test1() {
        assert_eq!(hex_of(&test_pubkey()), RFC_TEST1_PK_HEX);
    }

    #[test]
    fn mobile_verify_raw_bytes_ok_and_tamper_rejected() {
        let pk = test_pubkey();
        let json = mobile_json_with(&[]);
        let bytes = json.as_bytes();
        let sig = sign_raw(bytes);

        let m = verify_mobile_manifest_bytes(bytes, &sig, &pk).expect("raw bytes verify");
        assert_eq!(m.schema, "easymobile-ota-v1");
        assert_eq!(m.generated_at, "2026-12-20T02:00:00Z");
        let android = m.platforms.android.as_ref().unwrap();
        assert_eq!(android.app_id, "cn.easyssh.app");
        let v = &android.variants[0];
        assert_eq!(v.version, "5.4.0");
        assert_eq!(v.version_code, 5040000);
        assert_eq!(v.size, 16424347);
        assert_eq!(v.abi, "arm64-v8a");
        assert_eq!(v.min_sdk, Some(26));
        assert_eq!(v.api, None);
        assert_eq!(v.min_version, "5.3.10");
        assert_eq!(v.rollout_percent, Some(100));
        assert!(m.platforms.harmony.is_none());

        // 允许 .sig 末尾带一个 LF
        let sig_lf = format!("{sig}\n");
        assert!(verify_mobile_manifest_bytes(bytes, &sig_lf, &pk).is_ok());

        // 篡改 1 字节（JSON 仍合法，仅签名不再匹配）
        let mut one = bytes.to_vec();
        let pos = one.windows(5).position(|w| w == b"5.4.0").unwrap();
        one[pos + 4] = b'1';
        let e = verify_mobile_manifest_bytes(&one, &sig, &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");

        // 篡改多字节：同时改版本说明与 sha（仍为合法 JSON）
        let mut multi = bytes.to_vec();
        let npos = multi.windows("修复".as_bytes().len()).position(|w| w == "修复".as_bytes()).unwrap();
        multi[npos] = b'x';
        multi[npos + 1] = b'y';
        multi[pos + 4] = b'9';
        let e = verify_mobile_manifest_bytes(&multi, &sig, &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");

        // 篡改签名字节（保持合法 base64/64B）
        let mut sig_raw = b64d(sig.trim()).unwrap();
        sig_raw[10] ^= 0x01;
        let bad_sig = b64e(&sig_raw);
        let e = verify_mobile_manifest_bytes(bytes, &bad_sig, &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");

        // 坏 base64 / 长度不对 / 错公钥
        let e = verify_mobile_manifest_bytes(bytes, "!!!not-base64!!!", &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");
        let e = verify_mobile_manifest_bytes(bytes, &b64e(&[0u8; 10]), &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");
        let other_pk = ed25519_dalek::SigningKey::from_bytes(&[7u8; 32]).verifying_key().to_bytes();
        let e = verify_mobile_manifest_bytes(bytes, &sig, &other_pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");

        // 先验签再解析：签名正确但 JSON 缺平台 → OTA_FORMAT；签名错且 JSON 非法 → OTA_SIG
        let bad_json = br#"{"schema":"easymobile-ota-v1"}"#;
        let e = verify_mobile_manifest_bytes(bad_json, &sign_raw(bad_json), &pk).unwrap_err();
        assert!(e.starts_with("OTA_FORMAT|"), "got: {e}");
        let e = verify_mobile_manifest_bytes(b"not json at all", &sig, &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");
    }

    #[test]
    fn mobile_validate_rejects_bad_fields() {
        let pk = test_pubkey();
        let check = |json: String, expect_prefix: &str| {
            let bytes = json.as_bytes();
            let sig = sign_raw(bytes);
            let e = verify_mobile_manifest_bytes(bytes, &sig, &pk).unwrap_err();
            assert!(e.starts_with(expect_prefix), "expect {expect_prefix}, got: {e}");
        };

        // 错 schema
        check(
            mobile_json_with(&[("schema", serde_json::json!("easymobile-ota-v2"))]),
            "OTA_FORMAT|",
        );
        // 缺平台
        check(mobile_json_with(&[("platforms", serde_json::json!({}))]), "OTA_FORMAT|");
        // 错 appId
        check(
            mobile_json_with(&[("platforms.android.appId", serde_json::json!("com.evil.app"))]),
            "OTA_FORMAT|",
        );
        // 缺 appId
        check(mobile_json_with(&[("platforms.android.appId", serde_json::Value::Null)]), "OTA_FORMAT|");
        // 空 variants
        check(
            mobile_json_with(&[("platforms.android.variants", serde_json::json!([]))]),
            "OTA_FORMAT|",
        );
        // 非 https URL
        check(
            mobile_json_with(&[(
                "platforms.android.variants.0.url",
                serde_json::json!("http://easyssh.cn/ota/mobile/a.apk"),
            )]),
            "OTA_FORMAT|",
        );
        // sha256 非 64 hex
        check(
            mobile_json_with(&[("platforms.android.variants.0.sha256", serde_json::json!("zz"))]),
            "OTA_FORMAT|",
        );
        // size=0 / versionCode=0 / version 空 / abi 空
        check(
            mobile_json_with(&[("platforms.android.variants.0.size", serde_json::json!(0))]),
            "OTA_FORMAT|",
        );
        check(
            mobile_json_with(&[("platforms.android.variants.0.versionCode", serde_json::json!(0))]),
            "OTA_FORMAT|",
        );
        check(
            mobile_json_with(&[("platforms.android.variants.0.version", serde_json::json!(""))]),
            "OTA_FORMAT|",
        );
        check(
            mobile_json_with(&[("platforms.android.variants.0.abi", serde_json::json!(""))]),
            "OTA_FORMAT|",
        );
        // channel 非法
        check(
            mobile_json_with(&[("platforms.android.variants.0.channel", serde_json::json!("nightly"))]),
            "OTA_FORMAT|",
        );
        // rolloutPercent 越界 / 缺失
        check(
            mobile_json_with(&[("platforms.android.variants.0.rolloutPercent", serde_json::json!(101))]),
            "OTA_FORMAT|",
        );
        check(
            mobile_json_with(&[("platforms.android.variants.0.rolloutPercent", serde_json::Value::Null)]),
            "OTA_FORMAT|",
        );
        // Android 缺 minSdk / minSdk=0
        check(
            mobile_json_with(&[("platforms.android.variants.0.minSdk", serde_json::Value::Null)]),
            "OTA_FORMAT|",
        );
        check(
            mobile_json_with(&[("platforms.android.variants.0.minSdk", serde_json::json!(0))]),
            "OTA_FORMAT|",
        );

        // 合法边界：rolloutPercent=0 允许；harmony 可无 minSdk（用 api）
        let ok_zero_rollout =
            mobile_json_with(&[("platforms.android.variants.0.rolloutPercent", serde_json::json!(0))]);
        let bytes = ok_zero_rollout.as_bytes();
        assert!(verify_mobile_manifest_bytes(bytes, &sign_raw(bytes), &pk).is_ok());
        let ok_harmony = mobile_json_with(&[(
            "platforms.harmony",
            serde_json::json!({
                "appId": "cn.easyssh.app",
                "variants": [{
                    "version": "5.4.0",
                    "versionCode": 5040000,
                    "url": "https://easyssh.cn/ota/mobile/harmony/EasySSH-harmony-5.4.0-arm64-v8a.hap",
                    "sha256": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
                    "size": 9446314,
                    "abi": "arm64-v8a",
                    "api": 19,
                    "channel": "beta",
                    "minVersion": "5.3.10",
                    "notes": "harmony",
                    "publishedAt": "2026-12-20T02:00:00Z",
                    "rolloutPercent": 50
                }]
            }),
        )]);
        let bytes = ok_harmony.as_bytes();
        let m = verify_mobile_manifest_bytes(bytes, &sign_raw(bytes), &pk).unwrap();
        assert_eq!(m.platforms.harmony.as_ref().unwrap().variants[0].api, Some(19));
    }

    #[test]
    fn mobile_rollout_bucket_formula_and_threshold() {
        // 固定向量：sha256("test-install:stable:5040000") 前 8 字节大端 % 100 = 98
        assert_eq!(rollout_bucket("test-install", "stable", 5040000), 98);
        assert_eq!(rollout_bucket("test-install", "stable", 5040000), rollout_bucket("test-install", "stable", 5040000));
        // 桶值恒在 0..=99
        for i in 0..200u32 {
            let b = rollout_bucket(&format!("install-{i}"), "beta", 5040001);
            assert!(b < 100, "bucket out of range: {b}");
        }
        // 阈值语义：bucket=98
        assert!(!rollout_included("test-install", "stable", 5040000, 0));
        assert!(!rollout_included("test-install", "stable", 5040000, 98));
        assert!(rollout_included("test-install", "stable", 5040000, 99));
        assert!(rollout_included("test-install", "stable", 5040000, 100));
    }
}
