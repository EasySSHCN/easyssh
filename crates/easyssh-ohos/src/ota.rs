/* HarmonyOS 自建 OTA（YG 2026-12-10 拍板：鸿蒙先走自建 OTA 兼容，应用市场暂缓等手续）。
 *
 * # 与安卓 ad-ota 共用发布管线：manifest 逐字段同构
 * ```json
 * {
 *   "version": "5.3.3",
 *   "versionCode": 5030300,
 *   "url": "https://ota.example.com/ota/harmony/EasySSH-5.3.3.hap",
 *   "sha256": "<64 hex 小写>",
 *   "notes": "…更新说明…",
 *   "releaseDate": "2026-12-10",
 *   "signature": "<Ed25519 64 字节签名的 base64>"
 * }
 * ```
 * 桌面端 easyssh-core::ota_sign 的清单形态是 v4/v5 的历史桌面格式
 * （latestVersion/releasedAt/files[]/ed25519 字段）；移动端统一使用上面的扁平格式，
 * **验签模式**与桌面一致（规范化字符串 + Ed25519 + 公钥编译期内嵌）。
 *
 * # 规范化待签名消息（ESSH-OTA-MANIFEST-V1，签名字段不参与签名）
 * ```text
 * ESSH-OTA-MANIFEST-V1\n
 * version={version}\n
 * versionCode={versionCode}\n
 * url={url}\n
 * sha256={sha256 小写}\n
 * notes={notes}\n
 * releaseDate={releaseDate}\n
 * ```
 * 字段顺序固定、每行以 `\n` 结尾（末行同样带 `\n`），UTF-8 编码，无空格填充。
 * 客户端（本文件 canonical_message）与发布脚本
 * scripts/harmony-ota-publish.ps1 逐字节一致；安卓 ad-ota 必须照此实现，
 * 任一字段/行序变更须递增 OTA_SIG_PROTOCOL 并三端同步。
 *
 * # 职责
 * - otaCheck(manifestUrl, curVersion?, curVersionCode?, pubkeyB64?) → JSON
 *   拉清单 → 验签 → **版本单调校验** → 返回可用更新信息（可选 HTTP HEAD 补文件大小）。
 * - otaDownload(url, sha256, filename, baseDir, onProgress) → 本地绝对路径
 *   下载到 `{baseDir}/ota/`（ArkTS 传入 ctx.filesDir），流式 SHA256 校验，
 *   失败清理 .part 临时文件，成功 rename 落盘。
 *
 * # 版本单调校验（配合私钥泄露事件的补充防线，与安卓端同构）
 * 签名只证明「清单由发布私钥签过」，**不证明它是最新那版**：私钥泄露期签出的旧清单、
 * 或被原样回放的旧清单文件，验签完全合法。因此验签之后、回包之前强制
 * `versionCode` 严格递增（清单无 versionCode 时退回 `version` 语义化比较），
 * 不满足即 `OTA_VERSION|更新包版本不高于当前版本，已拒绝`（不回包、不进下载链路）。
 * 当前版本由 ArkTS 侧 `bundleManager` 实读传入（`Me.ets::appVersionName/appVersionCode`），
 * Rust 侧不硬编码版本号。
 *
 * # 错误分类前缀（UI 按 split('|')[0] 分类提示）
 * - OTA_ARG    —— 参数缺失/非法（url 空、sha256 非 64 hex、filename 越界）
 * - OTA_NET    —— 网络/HTTP 状态/响应体过大
 * - OTA_VERIFY —— 清单格式、签名、公钥、摘要校验失败（一律拒绝安装）
 * - OTA_VERSION—— 验签通过但清单版本不高于本机（旧清单回放/同版本重签），拒绝
 */
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use base64::Engine as _;
use napi_derive_ohos::napi;
use napi_ohos::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use serde::Deserialize;
use sha2::{Digest, Sha256};

use crate::logx;

/// 规范化消息协议版本（与安卓 ad-ota / harmony-ota-publish.ps1 同一常量）
pub const OTA_SIG_PROTOCOL: &str = "ESSH-OTA-MANIFEST-V1";

/// 客户端内嵌 Ed25519 公钥（32 字节 base64）。
///
/// **真实发布公钥**（2026-12-12 与安卓端同批轮换）。
/// - 来源：`scripts/harmony-ota-publish.ps1 -Keygen -KeyFile keys/ota-ed25519.key`
///   （脚本打印的「公钥(base64)」原样填入；与安卓 `crates/easyssh-android/src/ota.rs`
///   的 `OTA_PUBKEY_B64` **必须逐字符相同**，三端共用同一把发布钥）。
/// - 公钥 hex：`f3fc33f86b358c1c365470f0802aec78e37586bfdc6cd357bd2cea05fc9bcfc2`
/// - SHA-256(公钥) 指纹：`949e8a210e041e467a1b9d07e9e99a493ad25d785bb79e1ad3b02f64587b7322`
///   （前 16 hex = `949e8a210e041e46`，即 `pubkey_fingerprint` 返回值）
/// - 记录：`docs/RELEASE-KEY.md`「OTA（安卓 + 鸿蒙）」小节。
///
/// 该常量为空串时 `otaCheck` 走「内嵌公钥未配置」分支；联调期可由调用方传第 4 参
/// `pubkeyB64` 指定公钥自测（内嵌公钥一旦非空，该参数被忽略，防止运行期被替换公钥绕过验签）。
pub const OTA_PUBKEY_B64: &str = "8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=";

/// 清单响应体上限（manifest 只有几百字节；1MB 足够宽裕，防内存失控）
const MANIFEST_MAX_BYTES: u64 = 1024 * 1024;
/// HAP 下载上限（当前 HAP ~20-40MB；512MB 仅作失控防护）
const HAP_MAX_BYTES: u64 = 512 * 1024 * 1024;
const IO_CHUNK: usize = 64 * 1024;
/// 进度回调节流：每 256KB 或结束时报一次
const PROGRESS_STEP: u64 = 256 * 1024;

/* ============================ 清单模型 ============================ */

/// 移动端统一 OTA 清单（字段名即 JSON 键，与安卓 ad-ota 逐字段同构）。
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OtaManifest {
    /// 版本名（"5.3.3"）
    pub version: String,
    /// 版本号（整数，与 app.json5 versionCode 同口径；缺省 0 = 只用 version 比较）
    #[serde(default)]
    pub version_code: u64,
    /// HAP 下载地址（http/https 绝对 URL）
    pub url: String,
    /// HAP SHA-256（64 hex，比较时大小写归一）
    pub sha256: String,
    /// 更新说明（可含换行；参与签名，发布后不可再改）
    #[serde(default)]
    pub notes: String,
    /// 发布日期（YYYY-MM-DD，参与签名）
    #[serde(default)]
    pub release_date: String,
    /// Ed25519 签名（64 字节 base64）
    #[serde(default)]
    pub signature: String,
}

impl OtaManifest {
    /// 规范化待签名消息：协议行 + 6 个字段行（顺序固定，末行带 \n）。
    /// 与 scripts/harmony-ota-publish.ps1 的 Get-CanonicalMessage 逐字节一致。
    pub fn canonical_message(&self) -> Vec<u8> {
        format!(
            "{}\nversion={}\nversionCode={}\nurl={}\nsha256={}\nnotes={}\nreleaseDate={}\n",
            OTA_SIG_PROTOCOL,
            self.version,
            self.version_code,
            self.url,
            self.sha256.to_ascii_lowercase(),
            self.notes,
            self.release_date,
        )
        .into_bytes()
    }
}

/// 解析清单 JSON（未知字段忽略，允许发布侧附加 size/minSdk 等扩展字段）。
pub fn parse_manifest(json: &str) -> Result<OtaManifest, String> {
    serde_json::from_str::<OtaManifest>(json.trim()).map_err(|e| {
        format!("OTA_VERIFY|清单 JSON 非法或字段缺失（需 version/versionCode/url/sha256/notes/releaseDate/signature）: {e}")
    })
}

/// 解出签名（base64 → 64 字节）；缺失/非法一律 OTA_VERIFY。
fn decode_signature(b64: &str) -> Result<[u8; 64], String> {
    if b64.trim().is_empty() {
        return Err("OTA_VERIFY|清单缺少 signature 字段（拒绝安装，请走手动下载）".into());
    }
    let raw = base64::engine::general_purpose::STANDARD
        .decode(b64.trim())
        .map_err(|e| format!("OTA_VERIFY|signature base64 解码失败: {e}"))?;
    let arr: [u8; 64] = raw
        .as_slice()
        .try_into()
        .map_err(|_| format!("OTA_VERIFY|signature 长度非法({} != 64)", raw.len()))?;
    Ok(arr)
}

/// 解出公钥（base64 → 32 字节）。
fn decode_pubkey(b64: &str) -> Result<[u8; 32], String> {
    let raw = base64::engine::general_purpose::STANDARD
        .decode(b64.trim())
        .map_err(|e| format!("OTA_VERIFY|公钥 base64 解码失败: {e}"))?;
    raw.as_slice()
        .try_into()
        .map_err(|_| format!("OTA_VERIFY|公钥长度非法({} != 32)", raw.len()))
}

/// 公钥指纹：SHA-256(公钥) 前 16 hex（与 essh-sign / 发布脚本输出同口径，便于人工比对）
pub fn pubkey_fingerprint(pubkey32: &[u8]) -> String {
    Sha256::digest(pubkey32)
        .iter()
        .take(8)
        .map(|b| format!("{b:02x}"))
        .collect()
}

/// Ed25519 验签（规范化消息 + 清单签名 + 公钥）。任一步失败即 OTA_VERIFY。
pub fn verify_manifest(m: &OtaManifest, pubkey32: &[u8]) -> Result<(), String> {
    use ed25519_dalek::{Signature, Verifier, VerifyingKey};
    let pk: [u8; 32] = pubkey32
        .try_into()
        .map_err(|_| "OTA_VERIFY|公钥长度非法(必须 32 字节)".to_string())?;
    let vk = VerifyingKey::from_bytes(&pk).map_err(|e| format!("OTA_VERIFY|公钥解析失败: {e}"))?;
    let sig_bytes = decode_signature(&m.signature)?;
    let sig = Signature::from_bytes(&sig_bytes);
    vk.verify(&m.canonical_message(), &sig)
        .map_err(|_| "OTA_VERIFY|清单签名校验失败（清单被篡改或签名无效）".to_string())
}

/* ============================ 版本比较 ============================ */

/// "5.3.2" / "v5.3.2-beta" → [5,3,2]（非数字段按 0 处理，缺位补 0）
pub fn version_parts(v: &str) -> Vec<u64> {
    let t = v.trim().trim_start_matches(['v', 'V']);
    t.split(['.', '-', '+'])
        .map(|seg| {
            let digits: String = seg.chars().take_while(|c| c.is_ascii_digit()).collect();
            digits.parse::<u64>().unwrap_or(0)
        })
        .collect()
}

/// a > b（逐段数值比较，缺位按 0）
pub fn version_gt(a: &str, b: &str) -> bool {
    let (pa, pb) = (version_parts(a), version_parts(b));
    let n = pa.len().max(pb.len());
    for i in 0..n {
        let x = *pa.get(i).unwrap_or(&0);
        let y = *pb.get(i).unwrap_or(&0);
        if x != y {
            return x > y;
        }
    }
    false
}

/// 是否有更新：versionCode 优先（双方 > 0 时），否则退回 versionName 点分比较。
pub fn has_update(m: &OtaManifest, cur_version: &str, cur_code: u64) -> bool {
    if m.version_code > 0 && cur_code > 0 {
        return m.version_code > cur_code;
    }
    version_gt(&m.version, cur_version)
}

/// 版本单调校验的错误分类前缀（与安卓端 `ERR_VERSION` 同一常量值，两端行为一致）。
///
/// 语义：**验签已通过**，但清单版本不高于本机 → 拒绝（旧清单回放 / 同版本重签回滚）。
pub const ERR_VERSION: &str = "OTA_VERSION";

/// 单调校验结论（显式枚举，避免布尔返回值在调用侧被读反）
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VersionGuard {
    /// 清单版本严格高于本机 → 允许继续（可安装）
    Increasing,
    /// 清单版本 ≤ 本机（回放旧清单 / 同版本重签）→ 拒绝
    NotIncreasing,
}

/// 单调判定：与 [`has_update`] 同一规则（versionCode 优先，否则 version 点分比较）。
pub fn version_guard(m: &OtaManifest, cur_version: &str, cur_code: u64) -> VersionGuard {
    if has_update(m, cur_version, cur_code) {
        VersionGuard::Increasing
    } else {
        VersionGuard::NotIncreasing
    }
}

/// 单调校验闸门：**验签成功后**调用；不满足严格递增即 `OTA_VERSION|…` 拒绝。
///
/// 位置约束：必须在 `verify_manifest()` 之后、`ota_check` 回包之前。
pub fn ensure_version_increasing(
    m: &OtaManifest,
    cur_version: &str,
    cur_code: u64,
) -> Result<(), String> {
    match version_guard(m, cur_version, cur_code) {
        VersionGuard::Increasing => Ok(()),
        VersionGuard::NotIncreasing => Err(format!(
            "{ERR_VERSION}|更新包版本不高于当前版本，已拒绝\
             （清单 {} / versionCode {} · 当前 {} / versionCode {}）",
            m.version, m.version_code, cur_version, cur_code
        )),
    }
}

/* ============================ 统一 mobile 清单（easymobile-ota-v1，HarmonyOS） ============================ */

/// 统一移动清单 schema
pub const MOBILE_SCHEMA: &str = "easymobile-ota-v1";
/// HarmonyOS 统一 appId（bundleName）
pub const HARMONY_APP_ID: &str = "cn.easyssh.app";
/// HarmonyOS 统一 ABI（固定 arm64-v8a）
pub const HARMONY_ABI: &str = "arm64-v8a";

/// 统一 mobile 清单响应上限（512KB）与分离 `.sig` 上限（4KB）
const MOBILE_MANIFEST_MAX_BYTES: u64 = 512 * 1024;
const MOBILE_SIG_MAX_BYTES: usize = 4 * 1024;

/// 统一 mobile 清单根对象（camelCase；未知字段忽略）。
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MobileManifest {
    #[serde(default)]
    pub schema: String,
    #[serde(default)]
    pub generated_at: String,
    #[serde(default)]
    pub platforms: MobilePlatforms,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MobilePlatforms {
    #[serde(default)]
    pub android: Option<MobilePlatform>,
    #[serde(default)]
    pub harmony: Option<MobilePlatform>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MobilePlatform {
    #[serde(default)]
    pub app_id: String,
    #[serde(default)]
    pub variants: Vec<MobileVariant>,
}

#[derive(Debug, Clone, Default, Deserialize)]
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

/// UNIX 秒时钟（mobile 回包 fetchedAt 用；与 Android 回包同口径）
fn unix_secs_now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn is_https_url(url: &str) -> bool {
    let u = url.trim();
    if !u.starts_with("https://") {
        return false;
    }
    let rest = &u["https://".len()..];
    !rest.is_empty() && !rest.starts_with('/')
}

fn validate_mobile_variant(v: &MobileVariant, idx: usize, require_api: bool) -> Result<(), String> {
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
    if require_api && !matches!(v.api, Some(a) if a > 0) {
        return Err(format!("OTA_FORMAT|variants[{idx}].api 缺失或非法（Harmony 必须 > 0）"));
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
        if p.variants.is_empty() {
            return Err("OTA_FORMAT|android 平台缺少 variants".into());
        }
        for (i, v) in p.variants.iter().enumerate() {
            validate_mobile_variant(v, i, false)?;
        }
    }
    if let Some(p) = &m.platforms.harmony {
        if p.app_id.trim().is_empty() {
            return Err("OTA_FORMAT|harmony 平台缺少 appId".into());
        }
        if p.app_id.trim() != HARMONY_APP_ID {
            return Err(format!(
                "OTA_FORMAT|harmony appId 不匹配（期望 {HARMONY_APP_ID}，实际 {}）",
                p.app_id.trim()
            ));
        }
        if p.variants.is_empty() {
            return Err("OTA_FORMAT|harmony 平台缺少 variants".into());
        }
        for (i, v) in p.variants.iter().enumerate() {
            validate_mobile_variant(v, i, true)?;
        }
    }
    Ok(())
}

fn mobile_pubkey() -> Result<[u8; 32], String> {
    let embedded = OTA_PUBKEY_B64.trim();
    if embedded.is_empty() {
        return Err("OTA_VERIFY|客户端内嵌公钥未配置".into());
    }
    let raw = base64::engine::general_purpose::STANDARD
        .decode(embedded)
        .map_err(|e| format!("OTA_VERIFY|内嵌公钥 base64 非法: {e}"))?;
    raw.try_into()
        .map_err(|v: Vec<u8>| format!("OTA_VERIFY|内嵌公钥长度非法({} != 32)", v.len()))
}

/// **先验签原始字节，再解析 JSON 并校验字段**。
/// `.sig`：Ed25519 对 `manifest.json` 原始字节的 64 字节签名，标准 base64 单行（允许末尾 LF）。
/// 失败前缀：签名类 `OTA_SIG|`、格式类 `OTA_FORMAT|`。
pub fn verify_mobile_manifest_bytes(
    manifest_bytes: &[u8],
    sig_b64: &str,
    pubkey32: &[u8],
) -> Result<MobileManifest, String> {
    let raw = base64::engine::general_purpose::STANDARD
        .decode(sig_b64.trim())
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

/// 灰度分桶：`sha256("{install_id}:{channel}:{version_code}")` 前 8 字节按**大端**解释后 `% 100`。
/// 与 Android 契约一致，结果恒 0..=99。
pub fn rollout_bucket(install_id: &str, channel: &str, version_code: u64) -> u8 {
    let input = format!("{install_id}:{channel}:{version_code}");
    let digest = Sha256::digest(input.as_bytes());
    let mut be = [0u8; 8];
    be.copy_from_slice(&digest[..8]);
    (u64::from_be_bytes(be) % 100) as u8
}

pub fn rollout_included(install_id: &str, channel: &str, version_code: u64, rollout_percent: u16) -> bool {
    if rollout_percent >= 100 {
        return true;
    }
    rollout_bucket(install_id, channel, version_code) < rollout_percent.min(100) as u8
}

fn normalize_channel(channel: &str) -> Result<&'static str, String> {
    match channel.trim() {
        "stable" => Ok("stable"),
        "beta" => Ok("beta"),
        other => Err(format!("OTA_ARG|channel 仅支持 stable/beta（实际: {other}）")),
    }
}

/// 统一 mobile 检查参数校验（联网前调用；纯函数便于单测）。
fn validate_mobile_check_args(
    manifest_url: &str,
    install_id: &str,
    channel: &str,
) -> Result<(&'static str, String), String> {
    let url = manifest_url.trim();
    if url.is_empty() {
        return Err("OTA_ARG|manifestUrl 缺失".into());
    }
    if !(url.starts_with("http://") || url.starts_with("https://")) {
        return Err(format!("OTA_ARG|manifestUrl 必须是 http(s) 绝对地址: {url}"));
    }
    let ch = normalize_channel(channel)?;
    let install = install_id.trim();
    if install.is_empty() {
        return Err("OTA_ARG|installId 不能为空".into());
    }
    Ok((ch, install.to_string()))
}

/// 按上限 GET 一个资源；网络/HTTP/读失败 → `OTA_NET|`，超限 → 指定前缀。
fn http_get_limited(
    url: &str,
    max: usize,
    what: &str,
    oversize_prefix: &str,
) -> Result<Vec<u8>, String> {
    let resp = ota_agent()
        .get(url)
        .call()
        .map_err(|e| net_err(what, url, e))?;
    let mut buf = Vec::new();
    resp.into_reader()
        .take(max as u64 + 1)
        .read_to_end(&mut buf)
        .map_err(|e| format!("OTA_NET|{what}读取失败: {e}"))?;
    if buf.len() > max {
        return Err(format!(
            "{oversize_prefix}|{what}超过 {}KB 上限",
            max / 1024
        ));
    }
    Ok(buf)
}

/// 纯决策逻辑（已验签、已校验的 mobile 清单）：取 platforms.harmony → appId 校验 →
/// 渠道过滤（beta 可接受 stable；同 versionCode 优先请求渠道）→ ABI 固定 arm64-v8a →
/// `api <= 设备 api_version` → 取最高 versionCode → 同版/旧版成功返回 `updateAvailable:false` →
/// minVersion 门 → 灰度桶。成功回包不包含 `install_id`。
pub fn evaluate_mobile_manifest(
    m: &MobileManifest,
    cur_version: &str,
    cur_code: u64,
    install_id: &str,
    channel: &str,
    api_version: u32,
) -> Result<String, String> {
    validate_mobile(m)?;
    let req_channel = normalize_channel(channel)?;
    let install = install_id.trim();
    if install.is_empty() {
        return Err("OTA_ARG|installId 不能为空".into());
    }
    let cur_ver = cur_version.trim().to_string();
    let pk = mobile_pubkey()?;
    let fp = pubkey_fingerprint(&pk);
    let fetched_at = unix_secs_now();

    let harmony = m
        .platforms
        .harmony
        .as_ref()
        .ok_or("OTA_FORMAT|清单缺少 harmony 平台")?;
    if harmony.app_id.trim() != HARMONY_APP_ID {
        return Err(format!(
            "OTA_FORMAT|harmony appId 不匹配（期望 {HARMONY_APP_ID}，实际 {}）",
            harmony.app_id.trim()
        ));
    }

    // eligible = 渠道允许 + abi 固定 arm64-v8a + api <= 设备 api_version
    // 选最高 versionCode；同 versionCode 时请求渠道优先（beta 用户优先 beta 变体）。
    let mut best: Option<(&MobileVariant, u8)> = None;
    for v in &harmony.variants {
        let chan_ok = v.channel == "stable" || (req_channel == "beta" && v.channel == "beta");
        if !chan_ok {
            continue;
        }
        if !v.abi.trim().eq_ignore_ascii_case(HARMONY_ABI) {
            continue;
        }
        let api_ok = matches!(v.api, Some(a) if a > 0 && a <= api_version);
        if !api_ok {
            continue;
        }
        let chan_rank: u8 = if v.channel == req_channel { 1 } else { 0 };
        let better = match best {
            None => true,
            Some((bv, bchan)) => {
                v.version_code > bv.version_code
                    || (v.version_code == bv.version_code && chan_rank > bchan)
            }
        };
        if better {
            best = Some((v, chan_rank));
        }
    }
    let (v, _chan_rank) = best.ok_or("OTA_FORMAT|没有适配当前设备的更新变体")?;

    // 同版/旧版：成功返回 updateAvailable:false（不是错误，绝不抛 OTA_VERSION）
    if v.version_code <= cur_code {
        return Ok(serde_json::json!({
            "ok": true,
            "updateAvailable": false,
            "rolloutExcluded": false,
            "reason": "upToDate",
            "currentVersion": cur_ver,
            "currentVersionCode": cur_code,
            "signatureVerified": true,
            "pubkeyFingerprint": fp,
            "fetchedAt": fetched_at,
        })
        .to_string());
    }

    // minVersion 门：当前版本低于最低可升级版本 → 提示官网完整包
    let min_v = v.min_version.trim();
    if !min_v.is_empty() && version_gt(min_v, &cur_ver) {
        return Err(format!(
            "{ERR_VERSION}|当前版本低于最低可升级版本（当前 {cur_ver}，最低 {min_v}），请前往官网下载完整安装包"
        ));
    }

    // 灰度：rolloutPercent < 100 且 bucket >= rolloutPercent → 成功返回但不推送
    let pct = v.rollout_percent.unwrap_or(0);
    if pct < 100 && !rollout_included(install, &v.channel, v.version_code, pct) {
        return Ok(serde_json::json!({
            "ok": true,
            "updateAvailable": false,
            "rolloutExcluded": true,
            "reason": "rolloutExcluded",
            "currentVersion": cur_ver,
            "currentVersionCode": cur_code,
            "signatureVerified": true,
            "pubkeyFingerprint": fp,
            "fetchedAt": fetched_at,
        })
        .to_string());
    }

    Ok(serde_json::json!({
        "ok": true,
        "updateAvailable": true,
        "rolloutExcluded": false,
        "version": v.version,
        "versionCode": v.version_code,
        "url": v.url,
        "sha256": v.sha256.trim().to_ascii_lowercase(),
        "size": v.size,
        "abi": v.abi,
        "api": v.api.unwrap_or(0),
        "channel": v.channel,
        "minVersion": v.min_version,
        "notes": v.notes,
        "publishedAt": v.published_at,
        "rolloutPercent": pct,
        "signatureVerified": true,
        "pubkeyFingerprint": fp,
        "fetchedAt": fetched_at,
        "currentVersion": cur_ver,
        "currentVersionCode": cur_code,
    })
    .to_string())
}

/* ============================ 下载路径 ============================ */

/// 文件名净化：只取末段 basename（防 ../ 穿越），控制字符替换为 '_'。
pub fn sanitize_filename(name: &str) -> Result<String, String> {
    let base = name
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or("")
        .trim()
        .trim_matches('.');
    if base.is_empty() {
        return Err("OTA_ARG|filename 非法（为空或仅路径分隔符）".into());
    }
    let safe: String = base
        .chars()
        .map(|c| if c.is_control() || c == ':' { '_' } else { c })
        .collect();
    if safe.len() > 128 {
        return Err("OTA_ARG|filename 过长（>128 字节）".into());
    }
    Ok(safe)
}

/// 从 URL 推导文件名（取路径末段并剥查询串），失败回落 easyssh-update.hap。
pub fn filename_from_url(url: &str) -> String {
    let no_query = url.split(['?', '#']).next().unwrap_or(url);
    let last = no_query.rsplit('/').next().unwrap_or("").trim();
    if last.is_empty() || last.contains('.') == false {
        return "easyssh-update.hap".into();
    }
    sanitize_filename(last).unwrap_or_else(|_| "easyssh-update.hap".into())
}

/// 下载目录：`{base_dir}/ota`（ArkTS 传 ctx.filesDir，本函数负责建目录）。
pub fn ota_dir(base_dir: &str) -> Result<PathBuf, String> {
    let base = base_dir.trim();
    if base.is_empty() {
        return Err("OTA_ARG|baseDir 缺失（ArkTS 传 ctx.filesDir）".into());
    }
    let dir = Path::new(base).join("ota");
    std::fs::create_dir_all(&dir)
        .map_err(|e| format!("OTA_ARG|创建下载目录 {} 失败: {e}", dir.display()))?;
    Ok(dir)
}

/* ============================ 网络 ============================ */

fn ota_agent() -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(15))
        .timeout_read(Duration::from_secs(120))
        .timeout_write(Duration::from_secs(30))
        .build()
}

fn net_err(ctx: &str, url: &str, e: ureq::Error) -> String {
    match e {
        ureq::Error::Status(code, _) => {
            format!("OTA_NET|{ctx} HTTP {code}: {url}")
        }
        ureq::Error::Transport(t) => format!("OTA_NET|{ctx} 传输失败: {t}"),
    }
}

/// 拉清单文本（≤1MB）。
fn fetch_manifest_text(url: &str) -> Result<String, String> {
    let resp = ota_agent()
        .get(url)
        .call()
        .map_err(|e| net_err("manifest GET 失败", url, e))?;
    let mut buf = Vec::new();
    resp.into_reader()
        .take(MANIFEST_MAX_BYTES + 1)
        .read_to_end(&mut buf)
        .map_err(|e| format!("OTA_NET|manifest 读取失败: {e}"))?;
    if buf.len() as u64 > MANIFEST_MAX_BYTES {
        return Err(format!(
            "OTA_NET|manifest 超过 {}KB 上限",
            MANIFEST_MAX_BYTES / 1024
        ));
    }
    if buf.is_empty() {
        return Err("OTA_NET|manifest 响应为空".into());
    }
    String::from_utf8(buf).map_err(|e| format!("OTA_VERIFY|manifest 非 UTF-8: {e}"))
}

/// HEAD 取安装包大小（失败返回 0，仅用于 UI 展示，不影响可用性判定）。
fn head_size(url: &str) -> u64 {
    let resp = match ota_agent().head(url).call() {
        Ok(r) => r,
        Err(_) => return 0,
    };
    resp.header("content-length")
        .and_then(|v| v.trim().parse::<u64>().ok())
        .unwrap_or(0)
}

fn tsfn_send(tsfn: &ThreadsafeFunction<String>, msg: String) {
    let _ = tsfn.call(Ok(msg), ThreadsafeFunctionCallMode::NonBlocking);
}

/// 流式下载 + 边下边算 SHA256（先写 .part，校验通过再 rename；任何失败都清临时文件）。
fn download_to_dir(
    url: &str,
    expect_sha: &str,
    filename: &str,
    dir: &Path,
    on_progress: &ThreadsafeFunction<String>,
) -> Result<String, String> {
    let target = dir.join(filename);
    let tmp = dir.join(format!("{filename}.part"));
    // 上一次中断残留：先清掉，避免 append 语义缺失导致脏数据
    let _ = std::fs::remove_file(&tmp);

    let result = (|| -> Result<u64, String> {
        let resp = ota_agent()
            .get(url)
            .call()
            .map_err(|e| net_err("HAP GET 失败", url, e))?;
        let total: u64 = resp
            .header("content-length")
            .and_then(|v| v.trim().parse::<u64>().ok())
            .unwrap_or(0);
        if total > HAP_MAX_BYTES {
            return Err(format!(
                "OTA_NET|安装包 {} 字节超过上限 {} 字节",
                total, HAP_MAX_BYTES
            ));
        }
        tsfn_send(on_progress, format!("p:0:{total}"));

        let mut out = std::fs::File::create(&tmp)
            .map_err(|e| format!("OTA_ARG|创建临时文件 {} 失败: {e}", tmp.display()))?;
        let mut hasher = Sha256::new();
        let mut reader = resp.into_reader();
        let mut chunk = vec![0u8; IO_CHUNK];
        let mut done: u64 = 0;
        let mut reported: u64 = 0;
        loop {
            let n = reader
                .read(&mut chunk)
                .map_err(|e| format!("OTA_NET|下载读取失败（已收 {done} 字节）: {e}"))?;
            if n == 0 {
                break;
            }
            done += n as u64;
            if done > HAP_MAX_BYTES {
                return Err(format!("OTA_NET|安装包超过 {} 字节上限", HAP_MAX_BYTES));
            }
            hasher.update(&chunk[..n]);
            out.write_all(&chunk[..n])
                .map_err(|e| format!("OTA_ARG|写本地文件失败: {e}"))?;
            if done - reported >= PROGRESS_STEP || (total > 0 && done == total) {
                reported = done;
                tsfn_send(on_progress, format!("p:{done}:{total}"));
            }
        }
        out.flush().map_err(|e| format!("OTA_ARG|落盘失败: {e}"))?;
        drop(out);
        if done == 0 {
            return Err("OTA_NET|安装包响应为空".into());
        }
        // SHA256 校验（大小写归一）
        let got: String = hasher
            .finalize()
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        if got != expect_sha.trim().to_ascii_lowercase() {
            return Err(format!(
                "OTA_VERIFY|安装包 SHA256 不符（清单 {} / 实际 {}），已删除下载文件",
                expect_sha.trim().to_ascii_lowercase(),
                got
            ));
        }
        std::fs::rename(&tmp, &target)
            .map_err(|e| format!("OTA_ARG|重命名到 {} 失败: {e}", target.display()))?;
        tsfn_send(on_progress, format!("p:{done}:{done}"));
        Ok(done)
    })();

    if result.is_err() {
        // 失败清理：临时文件与可能的半成品都不留
        let _ = std::fs::remove_file(&tmp);
        let _ = std::fs::remove_file(&target);
    }
    result.map(|_| target.display().to_string())
}

/* ============================ NAPI 导出 ============================ */

/// 从 bridgeMod.version() 文本兜底解析本机版本。
/// version() 形如 `easyssh-ohos 0.1.0 | russh 0.45 | napi-ohos | core=ok`；
/// 只取第一段的语义版本号（UI 正常会显式传参，此路径仅兜底）。
pub fn parse_version_string(text: &str) -> String {
    for tok in text.split(|c: char| c.is_whitespace() || c == '|') {
        let t = tok.trim();
        if t.is_empty() {
            continue;
        }
        let first = t.chars().next().unwrap_or(' ');
        if first.is_ascii_digit() && t.contains('.') {
            return t.trim_end_matches(',').to_string();
        }
    }
    "0.0.0".into()
}

/// ArkTS: otaCheck(manifestUrl, curVersion?, curVersionCode?, pubkeyB64?) → JSON。
///
/// 流程：GET 清单 → 解析 → 用内嵌公钥验签 → **版本单调校验**（清单版本必须严格高于
/// 本机，否则 `OTA_VERSION|更新包版本不高于当前版本，已拒绝`）
/// → （可选）HEAD 取 HAP 大小 → 返回结构：
/// `{updateAvailable,currentVersion,currentVersionCode,version,versionCode,url,
///   sha256,notes,releaseDate,size,filename,pubkeyFingerprint,versionIncreasing}`
///
/// - curVersion 缺省：从 crate 版本兜底（UI 应传 bundle 真实 versionName）。
/// - curVersionCode 缺省 0：只用 versionName 点分比较。
/// - pubkeyB64 仅在内嵌公钥为空（占位期）时生效，用于联调自测。
///
/// 当前版本由 ArkTS 侧 `bundleManager.getBundleInfoForSelfSync` 实读后传入
/// （`harmony/entry/src/main/ets/pages/Me.ets::checkUpdate`），Rust 侧不硬编码。
#[napi]
pub async fn ota_check(
    manifest_url: String,
    cur_version: Option<String>,
    cur_version_code: Option<f64>,
    pubkey_b64: Option<String>,
) -> napi_ohos::Result<String> {
    let url = manifest_url.trim().to_string();
    if url.is_empty() {
        return Err(logx::napi_err("otaCheck", "OTA_ARG|manifestUrl 缺失"));
    }
    if !(url.starts_with("http://") || url.starts_with("https://")) {
        return Err(logx::napi_err(
            "otaCheck",
            format!("OTA_ARG|manifestUrl 必须是 http(s) 绝对地址: {url}"),
        ));
    }
    // curVersion 缺省：回落到 bridgeMod.version() 文本解析（与 UI 同源，取首个语义版本号）
    let cur_v = cur_version
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| parse_version_string(&crate::version()));
    let cur_code = cur_version_code.unwrap_or(0.0).max(0.0) as u64;
    let override_pk = pubkey_b64.unwrap_or_default();
    let log_url = url.clone();

    let out = tokio::task::spawn_blocking(move || -> Result<String, String> {
        // 1) 拉清单
        let text = fetch_manifest_text(&url)?;
        let manifest = parse_manifest(&text)?;
        // 2) 验签（内嵌公钥优先；占位期允许调用方传公钥自测）
        let embedded = OTA_PUBKEY_B64.trim();
        let pk_b64 = if !embedded.is_empty() {
            embedded.to_string()
        } else if !override_pk.trim().is_empty() {
            override_pk.trim().to_string()
        } else {
            return Err(
                "OTA_VERIFY|客户端内嵌公钥未配置（占位期：可由 otaCheck 第 4 参传入发布公钥自测）"
                    .to_string(),
            );
        };
        let pk = decode_pubkey(&pk_b64)?;
        verify_manifest(&manifest, &pk)?;
        // 3) 版本单调校验（验签通过后立刻闸门：旧清单即使签名合法也不得回放；
        //    清单版本不高于本机 → OTA_VERSION 拒绝，不回包）
        ensure_version_increasing(&manifest, &cur_v, cur_code)?;
        // 4) 大小（HEAD，失败为 0，不阻断）
        let size = head_size(&manifest.url);
        Ok(serde_json::json!({
            "updateAvailable": true,
            "currentVersion": cur_v,
            "currentVersionCode": cur_code,
            "version": manifest.version,
            "versionCode": manifest.version_code,
            "url": manifest.url,
            "sha256": manifest.sha256.to_ascii_lowercase(),
            "notes": manifest.notes,
            "releaseDate": manifest.release_date,
            "size": size,
            "filename": filename_from_url(&manifest.url),
            "pubkeyFingerprint": pubkey_fingerprint(&pk),
            "versionIncreasing": true,
        })
        .to_string())
    })
    .await
    .map_err(|e| logx::napi_err("otaCheck", format!("OTA_NET|内部任务失败: {e}")))?
    .map_err(|e| logx::napi_err("otaCheck", e))?;

    logx::info(&format!("otaCheck: {log_url}"));
    Ok(out)
}

/// ArkTS: otaDownload(url, sha256, filename, baseDir, onProgress) → 本地绝对路径。
///
/// - 目标目录 `{baseDir}/ota/`（ArkTS 传 ctx.filesDir）。
/// - 进度消息（字符串）：`p:<已收字节>:<总字节>`（总字节未知为 0）。
/// - 流式 SHA256 校验，不符/中途失败均清理 .part 与半成品。
#[napi]
pub async fn ota_download(
    url: String,
    sha256: String,
    filename: String,
    base_dir: String,
    on_progress: Arc<ThreadsafeFunction<String>>,
) -> napi_ohos::Result<String> {
    let url = url.trim().to_string();
    if url.is_empty() {
        return Err(logx::napi_err("otaDownload", "OTA_ARG|url 缺失"));
    }
    if !(url.starts_with("http://") || url.starts_with("https://")) {
        return Err(logx::napi_err(
            "otaDownload",
            format!("OTA_ARG|url 必须是 http(s) 绝对地址: {url}"),
        ));
    }
    let sha = sha256.trim().to_ascii_lowercase();
    if sha.len() != 64 || !sha.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err(logx::napi_err(
            "otaDownload",
            "OTA_ARG|sha256 必须是 64 位十六进制摘要（清单字段缺失勿调用）",
        ));
    }
    let name = sanitize_filename(&filename).map_err(|e| logx::napi_err("otaDownload", e))?;
    let dir = ota_dir(&base_dir).map_err(|e| logx::napi_err("otaDownload", e))?;
    let progress = Arc::clone(&on_progress);
    let log_url = url.clone();

    let path = tokio::task::spawn_blocking(move || {
        download_to_dir(&url, &sha, &name, &dir, &progress)
    })
    .await
    .map_err(|e| logx::napi_err("otaDownload", format!("OTA_NET|内部任务失败: {e}")))?
    .map_err(|e| logx::napi_err("otaDownload", e))?;

    logx::info(&format!("otaDownload: {log_url} → {path}"));
    Ok(path)
}

/// ArkTS: otaCheckMobile(manifestUrl, curVersion?, curVersionCode?, installId, channel, apiVersion) → JSON。
///
/// 统一 mobile 清单（`easymobile-ota-v1`）检查：GET `manifestUrl`（≤512KB）与 `manifestUrl.sig`（≤4KB），
/// **先验签原始字节再解析**，随后取 `platforms.harmony`、校验 appId=`cn.easyssh.app`、ABI 固定
/// `arm64-v8a`、`api <= apiVersion`、渠道 stable/beta（beta 可接受 stable）、最高 versionCode、同版/旧版
/// 返回 `updateAvailable:false`、`minVersion` 门、灰度桶。
///
/// - `curVersion` 缺省：回落到 `crate::version()` 文本解析（同旧 `ota_check`）；`curVersionCode` 缺省 0。
/// - 参数 `channel` 仅 `stable`/`beta`、`installId` 非空，均在联网前校验（失败 `OTA_ARG|`）。
/// - 回包不包含 `installId`；`signatureVerified:true`、`pubkeyFingerprint`、`fetchedAt` 与旧回包同口径。
#[napi]
pub async fn ota_check_mobile(
    manifest_url: String,
    cur_version: Option<String>,
    cur_version_code: Option<f64>,
    install_id: String,
    channel: String,
    api_version: u32,
) -> napi_ohos::Result<String> {
    // 参数校验（联网前）
    let (req_channel, install) = validate_mobile_check_args(&manifest_url, &install_id, &channel)
        .map_err(|e| logx::napi_err("otaCheckMobile", e))?;
    let url = manifest_url.trim().to_string();
    let sig_url = format!("{url}.sig");
    let pk = mobile_pubkey().map_err(|e| logx::napi_err("otaCheckMobile", e))?;

    let cur_v = cur_version
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| parse_version_string(&crate::version()));
    let cur_code = cur_version_code.unwrap_or(0.0).max(0.0) as u64;
    let url_for_req = url.clone();
    let log_url = url_for_req.clone();

    let (manifest_bytes, sig_text) = tokio::task::spawn_blocking(
        move || -> Result<(Vec<u8>, String), String> {
            let mb = http_get_limited(
                &url_for_req,
                MOBILE_MANIFEST_MAX_BYTES as usize,
                "mobile 清单 GET 失败",
                "OTA_FORMAT",
            )?;
            if mb.is_empty() {
                return Err("OTA_NET|清单为空（服务端返回 0 字节）".into());
            }
            let sb = http_get_limited(
                &sig_url,
                MOBILE_SIG_MAX_BYTES,
                "mobile 签名 GET 失败",
                "OTA_SIG",
            )?;
            if sb.is_empty() {
                return Err("OTA_SIG|签名文件为空（服务端返回 0 字节）".into());
            }
            let st = String::from_utf8(sb)
                .map_err(|e| format!("OTA_SIG|签名文件非 UTF-8: {e}"))?;
            Ok((mb, st))
        },
    )
    .await
    .map_err(|e| logx::napi_err("otaCheckMobile", format!("OTA_NET|内部任务失败: {e}")))?
    .map_err(|e| logx::napi_err("otaCheckMobile", e))?;

    // 先验签原始字节，再解析（verify_mobile_manifest_bytes 内部顺序固定）
    let m = verify_mobile_manifest_bytes(&manifest_bytes, &sig_text, &pk)
        .map_err(|e| logx::napi_err("otaCheckMobile", e))?;
    let out = evaluate_mobile_manifest(&m, &cur_v, cur_code, &install, req_channel, api_version)
        .map_err(|e| logx::napi_err("otaCheckMobile", e))?;

    let n_variants = m
        .platforms
        .harmony
        .as_ref()
        .map(|p| p.variants.len())
        .unwrap_or(0);
    logx::info(&format!(
        "otaCheckMobile: {log_url} harmony variants={n_variants} verified; channel={req_channel} current={cur_v} ({cur_code}) api={api_version}"
    ));
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};

    fn manifest() -> OtaManifest {
        OtaManifest {
            version: "5.3.3".into(),
            version_code: 5_030_300,
            url: "https://ota.example.com/ota/harmony/EasySSH-5.3.3.hap".into(),
            sha256: "ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789"
                .into(),
            notes: "修复：网关隧道重连抖动".into(),
            release_date: "2026-12-10".into(),
            signature: String::new(),
        }
    }

    /// 规范化消息必须与安卓/发布脚本逐字节一致（跨端同构的硬契约）
    #[test]
    fn canonical_message_is_cross_platform_contract() {
        let m = manifest();
        let want = "ESSH-OTA-MANIFEST-V1\n\
                    version=5.3.3\n\
                    versionCode=5030300\n\
                    url=https://ota.example.com/ota/harmony/EasySSH-5.3.3.hap\n\
                    sha256=abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789\n\
                    notes=修复：网关隧道重连抖动\n\
                    releaseDate=2026-12-10\n";
        assert_eq!(String::from_utf8(m.canonical_message()).unwrap(), want);
    }

    #[test]
    fn parse_manifest_camel_case_and_defaults() {
        let m = parse_manifest(
            r#"{"version":"5.3.3","versionCode":5030300,
                "url":"https://x/ota/harmony/a.hap","sha256":"AB",
                "notes":"n","releaseDate":"2026-12-10","signature":"c2ln",
                "minSdk":12}"#,
        )
        .unwrap();
        assert_eq!(m.version_code, 5_030_300);
        assert_eq!(m.release_date, "2026-12-10");
        // 缺 version/url/sha256 → 报错（OTA_VERIFY 分类）
        let e = parse_manifest(r#"{"versionCode":1}"#).unwrap_err();
        assert!(e.starts_with("OTA_VERIFY|"), "got: {e}");
    }

    #[test]
    fn sign_verify_roundtrip_and_tamper() {
        let seed = [0x2au8; 32];
        let sk = SigningKey::from_bytes(&seed);
        let pk = sk.verifying_key().to_bytes();
        let mut m = manifest();
        use base64::Engine as _;
        m.signature = base64::engine::general_purpose::STANDARD
            .encode(sk.sign(&m.canonical_message()).to_bytes());
        assert!(verify_manifest(&m, &pk).is_ok());
        // 篡改 sha256 → 拒
        let mut bad = m.clone();
        bad.sha256 = "00".repeat(32);
        assert!(verify_manifest(&bad, &pk).is_err());
        // 篡改 notes → 拒（notes 参与签名）
        let mut bad2 = m.clone();
        bad2.notes.push('x');
        assert!(verify_manifest(&bad2, &pk).is_err());
        // 第三方钥 → 拒
        let other = SigningKey::from_bytes(&[0x7bu8; 32]);
        assert!(verify_manifest(&m, &other.verifying_key().to_bytes()).is_err());
        // 缺签名 → OTA_VERIFY
        let mut none = m.clone();
        none.signature.clear();
        assert!(verify_manifest(&none, &pk).unwrap_err().starts_with("OTA_VERIFY|"));
    }

    #[test]
    fn version_compare_and_update_decision() {
        assert!(version_gt("5.3.3", "5.3.2"));
        assert!(version_gt("5.10.0", "5.9.9"));
        assert!(!version_gt("5.3.2", "5.3.2"));
        assert!(version_gt("6", "5.99.99"));
        assert_eq!(version_parts("v5.3.2-beta"), vec![5, 3, 2, 0]);
        let mut m = manifest();
        assert!(has_update(&m, "5.3.2", 5_030_200));
        assert!(!has_update(&m, "5.3.3", 5_030_300));
        // versionCode 缺省（0）→ 退回 version 比较
        m.version_code = 0;
        assert!(has_update(&m, "5.3.2", 9_999_999));
        assert!(!has_update(&m, "5.3.3", 9_999_999));
    }

    /* ---------------- 版本单调校验（防旧清单回放） ---------------- */

    /// ① 清单版本更高 → 通过（versionCode 路径 + version 语义化路径都要过）
    #[test]
    fn version_guard_passes_when_manifest_is_newer() {
        // versionCode 路径：5.3.3 (5030300) > 本机 5.3.2 (5030200)
        let m = manifest();
        assert_eq!(version_guard(&m, "5.3.2", 5_030_200), VersionGuard::Increasing);
        assert!(ensure_version_increasing(&m, "5.3.2", 5_030_200).is_ok());
        // 同版号但 versionCode 更高也算升级（发布侧补丁包常这么发）
        let mut m2 = manifest();
        m2.version_code = 5_030_201;
        assert!(ensure_version_increasing(&m2, "5.3.3", 5_030_200).is_ok());
        // 清单**无** versionCode（0）→ 退回语义化比较：5.10.0 > 5.9.9
        let mut legacy = manifest();
        legacy.version = "5.10.0".into();
        legacy.version_code = 0;
        assert_eq!(version_guard(&legacy, "5.9.9", 5_030_200), VersionGuard::Increasing);
        assert!(ensure_version_increasing(&legacy, "5.9.9", 5_030_200).is_ok());
        // 本机 versionCode 未知（ArkTS 读 bundle 失败 → 0）→ 同样退回语义化比较
        let m3 = manifest();
        assert!(ensure_version_increasing(&m3, "0.0.0", 0).is_ok());
    }

    /// ② 清单版本相同或更低 → 拒绝（含「回放旧清单」场景）
    #[test]
    fn version_guard_rejects_same_or_older_manifest() {
        // 同版本重签：versionCode 相等 → 拒，且错误前缀/中文文案固定
        let m = manifest();
        let e = ensure_version_increasing(&m, "5.3.3", 5_030_300).unwrap_err();
        assert!(e.starts_with("OTA_VERSION|"), "got: {e}");
        assert!(e.contains("更新包版本不高于当前版本，已拒绝"), "got: {e}");

        // 回放旧清单：私钥泄露期签出的 5.3.3 被回放给已升级 5.3.4 的设备 → 拒
        assert_eq!(version_guard(&m, "5.3.4", 5_030_400), VersionGuard::NotIncreasing);
        assert!(ensure_version_increasing(&m, "5.3.4", 5_030_400).is_err());
        // 更极端的回放：直接降一个大版本
        let mut ancient = manifest();
        ancient.version = "4.0.0".into();
        ancient.version_code = 4_000_000;
        assert!(ensure_version_increasing(&ancient, "5.3.3", 5_030_300).is_err());

        // versionCode 降级但 version 字符串写成更大的值 → 仍拒（versionCode 优先，防绕过）
        let mut sneaky = manifest();
        sneaky.version = "9.0.0".into();
        sneaky.version_code = 5_000_000;
        assert!(ensure_version_increasing(&sneaky, "5.3.3", 5_030_300).is_err());

        // 无 versionCode 的老清单 + version 相同 → 拒（语义化比较不满足严格大于）
        let mut legacy_same = manifest();
        legacy_same.version_code = 0;
        assert!(ensure_version_increasing(&legacy_same, "5.3.3", 5_030_300).is_err());
    }

    #[test]
    fn filename_and_dir_safety() {
        assert_eq!(sanitize_filename("../../etc/passwd").unwrap(), "passwd");
        assert_eq!(sanitize_filename("EasySSH-5.3.3.hap").unwrap(), "EasySSH-5.3.3.hap");
        assert!(sanitize_filename("../").is_err());
        assert!(sanitize_filename("").is_err());
        assert_eq!(
            filename_from_url("https://x/ota/harmony/EasySSH-5.3.3.hap?ts=1"),
            "EasySSH-5.3.3.hap"
        );
        assert_eq!(filename_from_url("https://x/ota/harmony/"), "easyssh-update.hap");
        assert!(ota_dir("").is_err());
        let dir = ota_dir(&std::env::temp_dir().display().to_string()).unwrap();
        assert!(dir.ends_with("ota"));
        assert!(dir.is_dir());
    }

    #[test]
    fn version_string_fallback() {
        assert_eq!(
            parse_version_string("easyssh-ohos 0.1.0 | russh 0.45 | napi-ohos | core=ok"),
            "0.1.0"
        );
        assert_eq!(parse_version_string("no version here"), "0.0.0");
    }

    /// 内嵌公钥必须与安卓端逐字符相同（2026-12-12 轮换后同一把发布钥）。
    ///
    /// 指纹漂移 = 有人只改了一端常量（必然导致另一端 OTA_SIG 全量拒绝），本测试即红。
    #[test]
    fn embedded_pubkey_matches_android() {
        use base64::Engine as _;
        let pk = base64::engine::general_purpose::STANDARD
            .decode(OTA_PUBKEY_B64)
            .expect("内嵌公钥必须是合法 base64");
        assert_eq!(pk.len(), 32, "内嵌公钥必须是 32 字节");
        assert_eq!(pubkey_fingerprint(&pk), "949e8a210e041e46");
    }

    /// 跨端互操作夹具（发布脚本 → 本端验签）。
    ///
    /// 来源：`scripts/harmony-ota-publish.ps1` 用固定测试种子
    /// base64 `AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA=`（字节 0x01..0x20，
    /// 仅测试用，勿作发布钥）对如下清单签名；HAP 夹具内容 = 0x01..0xFF 重复两遍
    /// （510 字节 → sha256 659c4f3d…）。
    ///
    /// 若本测试失败 = 发布脚本的规范化消息/签名与本端验签实现不再逐字节一致，
    /// **必须两端同时修正**（安卓 ad-ota 用同一份契约），禁止只改一端。
    #[test]
    fn publish_script_signature_is_accepted() {
        use base64::Engine as _;
        let json = r#"{
            "version": "5.3.3",
            "versionCode": 5030300,
            "url": "https://ota.example.com/ota/harmony/EasySSH-5.3.3.hap",
            "sha256": "659c4f3dd46658e5cfd9ad05d092f428241e043b8469b4de57863e6b161491d6",
            "notes": "OTA 跨端互操作固定夹具",
            "releaseDate": "2026-12-10",
            "signature": "r5ixYpso7CTadJsDOVutdXSR2ds7i203U4NJeJccTQcYX+wStljQTDRirgJOwAaAWvxu11Ys4vjFlrEYdW1PDQ=="
        }"#;
        let m = parse_manifest(json).unwrap();
        let pk = base64::engine::general_purpose::STANDARD
            .decode("ebVWLo/mVPlAeLES6KmLp5AfhTrmlb7X4OORC60ElmQ=")
            .unwrap();
        assert_eq!(pubkey_fingerprint(&pk), "65b60673d6ed884b");
        assert!(
            verify_manifest(&m, &pk).is_ok(),
            "发布脚本签名未被接受：规范化消息契约漂移"
        );
        // 夹具内任一字段被改 → 必须拒绝（远端清单不可被本地篡改后绕过）
        let mut bad = m.clone();
        bad.version_code = 5_030_301;
        assert!(verify_manifest(&bad, &pk).is_err());
        let mut bad2 = m.clone();
        bad2.url = bad2.url.replace("EasySSH-5.3.3.hap", "EasySSH-6.0.0.hap");
        assert!(verify_manifest(&bad2, &pk).is_err());
    }

    /* ---------------- 统一 mobile 清单（easymobile-ota-v1，HarmonyOS） ---------------- */

    /// RFC 8032 §7.1 TEST 1 测试私钥种子（仅测试用，非发布钥）
    const MOB_TEST_SEED: [u8; 32] = [
        0x9d, 0x61, 0xb1, 0x9d, 0xef, 0xfd, 0x5a, 0x60, 0xba, 0x84, 0x4a, 0xf4, 0x92, 0xec, 0x2c,
        0xc4, 0x44, 0x49, 0xc5, 0x69, 0x7b, 0x32, 0x69, 0x19, 0x70, 0x3b, 0xac, 0x03, 0x1c, 0xae,
        0x7f, 0x60,
    ];
    const MOB_TEST_PK_HEX: &str = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a";

    fn mob_sk() -> SigningKey {
        SigningKey::from_bytes(&MOB_TEST_SEED)
    }

    fn mob_pk() -> [u8; 32] {
        mob_sk().verifying_key().to_bytes()
    }

    fn mob_hex(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{b:02x}")).collect()
    }

    fn mob_sign_raw(bytes: &[u8]) -> String {
        use base64::Engine as _;
        base64::engine::general_purpose::STANDARD.encode(mob_sk().sign(bytes).to_bytes())
    }

    fn mob_json_with(overrides: &[(&str, serde_json::Value)]) -> String {
        let mut v = serde_json::json!({
            "schema": "easymobile-ota-v1",
            "generatedAt": "2026-12-20T02:00:00Z",
            "platforms": {
                "harmony": {
                    "appId": "cn.easyssh.app",
                    "variants": [{
                        "version": "5.4.0",
                        "versionCode": 5040000,
                        "url": "https://easyssh.cn/ota/mobile/harmony/EasySSH-harmony-5.4.0-arm64-v8a.hap",
                        "sha256": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
                        "size": 9446314,
                        "abi": "arm64-v8a",
                        "api": 19,
                        "channel": "stable",
                        "minVersion": "5.3.10",
                        "notes": "修复：鸿蒙测试说明",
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

    fn mob_manifest(json: &str) -> MobileManifest {
        serde_json::from_str(json).unwrap()
    }

    fn mob_eval(m: &MobileManifest, cur_ver: &str, cur_code: u64, channel: &str, api: u32) -> Result<String, String> {
        evaluate_mobile_manifest(m, cur_ver, cur_code, "test-install", channel, api)
    }

    fn mob_parse_out(s: &str) -> serde_json::Value {
        serde_json::from_str(s).unwrap()
    }

    #[test]
    fn mobile_test_key_is_rfc8032_test1() {
        assert_eq!(mob_hex(&mob_pk()), MOB_TEST_PK_HEX);
    }

    #[test]
    fn mobile_verify_raw_bytes_ok_and_tamper_rejected() {
        let pk = mob_pk();
        let json = mob_json_with(&[]);
        let bytes = json.as_bytes();
        let sig = mob_sign_raw(bytes);

        let m = verify_mobile_manifest_bytes(bytes, &sig, &pk).expect("raw bytes verify");
        assert_eq!(m.schema, "easymobile-ota-v1");
        assert_eq!(m.generated_at, "2026-12-20T02:00:00Z");
        let harmony = m.platforms.harmony.as_ref().unwrap();
        assert_eq!(harmony.app_id, "cn.easyssh.app");
        let v = &harmony.variants[0];
        assert_eq!(v.version, "5.4.0");
        assert_eq!(v.version_code, 5040000);
        assert_eq!(v.size, 9446314);
        assert_eq!(v.abi, "arm64-v8a");
        assert_eq!(v.api, Some(19));
        assert_eq!(v.min_version, "5.3.10");
        assert_eq!(v.published_at, "2026-12-20T02:00:00Z");
        assert_eq!(v.rollout_percent, Some(100));

        // 允许 .sig 末尾 LF
        assert!(verify_mobile_manifest_bytes(bytes, &format!("{sig}\n"), &pk).is_ok());

        // 篡改 1 字节（JSON 仍合法，仅签名不再匹配）
        let mut one = bytes.to_vec();
        let pos = one.windows(5).position(|w| w == b"5.4.0").unwrap();
        one[pos + 4] = b'1';
        let e = verify_mobile_manifest_bytes(&one, &sig, &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");

        // 篡改多字节
        let mut multi = bytes.to_vec();
        let npos = multi.windows("鸿蒙".as_bytes().len()).position(|w| w == "鸿蒙".as_bytes()).unwrap();
        multi[npos] = b'x';
        multi[npos + 1] = b'y';
        multi[pos + 4] = b'9';
        let e = verify_mobile_manifest_bytes(&multi, &sig, &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");

        // 篡改签名字节（保持合法 base64/64B）
        use base64::Engine as _;
        let mut sig_raw = base64::engine::general_purpose::STANDARD.decode(sig.trim()).unwrap();
        sig_raw[10] ^= 0x01;
        let bad_sig = base64::engine::general_purpose::STANDARD.encode(&sig_raw);
        let e = verify_mobile_manifest_bytes(bytes, &bad_sig, &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");

        // 坏 base64 / 长度不对 / 错公钥
        let e = verify_mobile_manifest_bytes(bytes, "!!!not-base64!!!", &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");
        let e = verify_mobile_manifest_bytes(bytes, &base64::engine::general_purpose::STANDARD.encode([0u8; 10]), &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");
        let other_pk = SigningKey::from_bytes(&[7u8; 32]).verifying_key().to_bytes();
        let e = verify_mobile_manifest_bytes(bytes, &sig, &other_pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");

        // 先验签再解析：签名正确但 JSON 缺平台 → OTA_FORMAT；签名错且 JSON 非法 → OTA_SIG
        let bad_json = br#"{"schema":"easymobile-ota-v1"}"#;
        let e = verify_mobile_manifest_bytes(bad_json, &mob_sign_raw(bad_json), &pk).unwrap_err();
        assert!(e.starts_with("OTA_FORMAT|"), "got: {e}");
        let e = verify_mobile_manifest_bytes(b"not json at all", &sig, &pk).unwrap_err();
        assert!(e.starts_with("OTA_SIG|"), "got: {e}");
    }

    #[test]
    fn mobile_validate_rejects_bad_fields() {
        let pk = mob_pk();
        let check = |json: String, expect_prefix: &str| {
            let bytes = json.as_bytes();
            let sig = mob_sign_raw(bytes);
            let e = verify_mobile_manifest_bytes(bytes, &sig, &pk).unwrap_err();
            assert!(e.starts_with(expect_prefix), "expect {expect_prefix}, got: {e}");
        };

        // 错 schema / 缺平台 / harmony 缺 variants
        check(mob_json_with(&[("schema", serde_json::json!("easymobile-ota-v2"))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms", serde_json::json!({}))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants", serde_json::json!([]))]), "OTA_FORMAT|");
        // 错 appId / 缺 appId
        check(mob_json_with(&[("platforms.harmony.appId", serde_json::json!("com.evil.app"))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.appId", serde_json::Value::Null)]), "OTA_FORMAT|");
        // 非 https / sha 非法 / size=0 / versionCode=0 / 空 version / 空 abi
        check(mob_json_with(&[("platforms.harmony.variants.0.url", serde_json::json!("http://easyssh.cn/a.hap"))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants.0.sha256", serde_json::json!("zz"))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants.0.size", serde_json::json!(0))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants.0.versionCode", serde_json::json!(0))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants.0.version", serde_json::json!(""))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants.0.abi", serde_json::json!(""))]), "OTA_FORMAT|");
        // channel / rolloutPercent / api
        check(mob_json_with(&[("platforms.harmony.variants.0.channel", serde_json::json!("nightly"))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants.0.rolloutPercent", serde_json::json!(101))]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants.0.rolloutPercent", serde_json::Value::Null)]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants.0.api", serde_json::Value::Null)]), "OTA_FORMAT|");
        check(mob_json_with(&[("platforms.harmony.variants.0.api", serde_json::json!(0))]), "OTA_FORMAT|");

        // 合法边界：rolloutPercent=0；未知字段忽略；只有 harmony 平台即可
        let json = mob_json_with(&[
            ("platforms.harmony.variants.0.rolloutPercent", serde_json::json!(0)),
            ("unknownField", serde_json::json!({"x":1})),
        ]);
        let bytes = json.as_bytes();
        assert!(verify_mobile_manifest_bytes(bytes, &mob_sign_raw(bytes), &pk).is_ok());
    }

    #[test]
    fn mobile_validate_rejects_missing_required_field() {
        // 缺必填字段（versionCode / size / rolloutPercent / sha256 / url）→ OTA_FORMAT
        let pk = mob_pk();
        for field in ["versionCode", "size", "rolloutPercent", "sha256", "url", "abi", "channel", "api", "version"] {
            let json = mob_json_with(&[(&format!("platforms.harmony.variants.0.{field}"), serde_json::Value::Null)]);
            let bytes = json.as_bytes();
            let e = verify_mobile_manifest_bytes(bytes, &mob_sign_raw(bytes), &pk).unwrap_err();
            assert!(e.starts_with("OTA_FORMAT|"), "missing {field}: got {e}");
        }
    }

    #[test]
    fn mobile_rollout_bucket_formula_and_threshold() {
        // 固定向量：sha256("test-install:stable:5040000") 前 8 字节大端 % 100 = 98
        assert_eq!(rollout_bucket("test-install", "stable", 5040000), 98);
        for i in 0..200u32 {
            let b = rollout_bucket(&format!("install-{i}"), "beta", 5040001);
            assert!(b < 100, "bucket out of range: {b}");
        }
        assert!(!rollout_included("test-install", "stable", 5040000, 0));
        assert!(!rollout_included("test-install", "stable", 5040000, 98));
        assert!(rollout_included("test-install", "stable", 5040000, 99));
        assert!(rollout_included("test-install", "stable", 5040000, 100));
    }

    #[test]
    fn mobile_evaluate_api_abi_filters() {
        // api：变体 20 > 设备 19 → 无适配变体
        let m = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.api", serde_json::json!(20))]));
        let e = mob_eval(&m, "5.3.10", 5_031_000, "stable", 19).unwrap_err();
        assert_eq!(e, "OTA_FORMAT|没有适配当前设备的更新变体");
        // 设备 api 等于变体 api → 命中
        let m = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.api", serde_json::json!(19))]));
        let j = mob_parse_out(&mob_eval(&m, "5.3.10", 5_031_000, "stable", 19).unwrap());
        assert_eq!(j["updateAvailable"], true);
        assert_eq!(j["api"], 19);

        // 错 ABI（合法非空字符串，但固定只匹配 arm64-v8a）
        let m = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.abi", serde_json::json!("armeabi-v7a"))]));
        let e = mob_eval(&m, "5.3.10", 5_031_000, "stable", 19).unwrap_err();
        assert_eq!(e, "OTA_FORMAT|没有适配当前设备的更新变体");
    }

    #[test]
    fn mobile_evaluate_same_or_older_returns_update_available_false() {
        let m = mob_manifest(&mob_json_with(&[]));
        // 同 versionCode
        let out = mob_eval(&m, "5.4.0", 5_040_000, "stable", 19).unwrap();
        assert!(!out.contains("test-install"), "installId leaked: {out}");
        let j = mob_parse_out(&out);
        assert_eq!(j["updateAvailable"], false);
        assert_eq!(j["rolloutExcluded"], false);
        assert_eq!(j["reason"], "upToDate");
        assert_eq!(j["signatureVerified"], true);
        assert_eq!(j["pubkeyFingerprint"], "949e8a210e041e46");
        assert!(j["fetchedAt"].as_u64().unwrap() > 0);
        // 旧 versionCode（清单比本机低）
        let j = mob_parse_out(&mob_eval(&m, "5.5.0", 5_050_000, "stable", 19).unwrap());
        assert_eq!(j["updateAvailable"], false);
        // 当前 versionCode=0、版本名不低于 minVersion → 有更新
        let j = mob_parse_out(&mob_eval(&m, "5.3.10", 0, "stable", 19).unwrap());
        assert_eq!(j["updateAvailable"], true);
    }

    #[test]
    fn mobile_evaluate_min_version_blocks_too_low_current() {
        let m = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.minVersion", serde_json::json!("5.4.0"))]));
        let e = mob_eval(&m, "5.3.10", 5_031_000, "stable", 19).unwrap_err();
        assert!(e.starts_with("OTA_VERSION|"), "got: {e}");
        assert!(e.contains("当前版本低于最低可升级版本"), "got: {e}");
        assert!(e.contains("官网"), "got: {e}");
        // 当前版本不低于 minVersion → 正常有更新
        let j = mob_parse_out(&mob_eval(&m, "5.4.0-beta", 5_031_000, "stable", 19).unwrap());
        assert_eq!(j["updateAvailable"], true);
        // 空 minVersion 视为无门槛
        let m = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.minVersion", serde_json::json!(""))]));
        let j = mob_parse_out(&mob_eval(&m, "1.0.0", 1, "stable", 19).unwrap());
        assert_eq!(j["updateAvailable"], true);
    }

    #[test]
    fn mobile_evaluate_rollout_exclusion() {
        // test-install + stable + 5040000 桶 = 98
        let m50 = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.rolloutPercent", serde_json::json!(50))]));
        let out = mob_eval(&m50, "5.3.10", 5_031_000, "stable", 19).unwrap();
        assert!(!out.contains("test-install"));
        let j = mob_parse_out(&out);
        assert_eq!(j["updateAvailable"], false);
        assert_eq!(j["rolloutExcluded"], true);
        assert_eq!(j["reason"], "rolloutExcluded");
        // rolloutPercent=0 恒排除
        let m0 = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.rolloutPercent", serde_json::json!(0))]));
        let j = mob_parse_out(&mob_eval(&m0, "5.3.10", 5_031_000, "stable", 19).unwrap());
        assert_eq!(j["rolloutExcluded"], true);
        assert_eq!(j["updateAvailable"], false);
        // 98 < 99 / 100 → 命中
        let m99 = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.rolloutPercent", serde_json::json!(99))]));
        let j = mob_parse_out(&mob_eval(&m99, "5.3.10", 5_031_000, "stable", 19).unwrap());
        assert_eq!(j["updateAvailable"], true);
        assert_eq!(j["rolloutExcluded"], false);
        let m100 = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.rolloutPercent", serde_json::json!(100))]));
        let j = mob_parse_out(&mob_eval(&m100, "5.3.10", 5_031_000, "stable", 19).unwrap());
        assert_eq!(j["updateAvailable"], true);
    }

    #[test]
    fn mobile_evaluate_channel_rules() {
        // stable 请求只选 stable；beta 可接受 stable + beta，更高 versionCode 优先
        let m = mob_manifest(&mob_json_with(&[(
            "platforms.harmony.variants",
            serde_json::json!([
                {
                    "version": "5.4.0", "versionCode": 5040000,
                    "url": "https://easyssh.cn/ota/mobile/harmony/EasySSH-harmony-5.4.0-arm64-v8a.hap",
                    "sha256": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
                    "size": 9446314, "abi": "arm64-v8a", "api": 19, "channel": "stable",
                    "minVersion": "5.3.10", "notes": "stable", "publishedAt": "2026-12-20T02:00:00Z",
                    "rolloutPercent": 100
                },
                {
                    "version": "5.4.1-beta.1", "versionCode": 5040101,
                    "url": "https://easyssh.cn/ota/mobile/harmony/EasySSH-harmony-5.4.1-beta.1-arm64-v8a.hap",
                    "sha256": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
                    "size": 9447000, "abi": "arm64-v8a", "api": 19, "channel": "beta",
                    "minVersion": "5.3.10", "notes": "beta", "publishedAt": "2026-12-20T02:00:00Z",
                    "rolloutPercent": 100
                }
            ])
        )]));
        let j = mob_parse_out(&mob_eval(&m, "5.3.10", 5_031_000, "stable", 19).unwrap());
        assert_eq!(j["channel"], "stable");
        assert_eq!(j["versionCode"], 5040000);
        let j = mob_parse_out(&mob_eval(&m, "5.3.10", 5_031_000, "beta", 19).unwrap());
        assert_eq!(j["channel"], "beta");
        assert_eq!(j["versionCode"], 5040101);

        // 同 versionCode：beta 请求优先 beta 变体；stable 请求只选 stable
        let m = mob_manifest(&mob_json_with(&[(
            "platforms.harmony.variants",
            serde_json::json!([
                {
                    "version": "5.4.0", "versionCode": 5040000,
                    "url": "https://easyssh.cn/ota/mobile/harmony/EasySSH-harmony-5.4.0-arm64-v8a.hap",
                    "sha256": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
                    "size": 9446314, "abi": "arm64-v8a", "api": 19, "channel": "beta",
                    "minVersion": "5.3.10", "notes": "beta", "publishedAt": "2026-12-20T02:00:00Z",
                    "rolloutPercent": 100
                },
                {
                    "version": "5.4.0", "versionCode": 5040000,
                    "url": "https://easyssh.cn/ota/mobile/harmony/EasySSH-harmony-5.4.0-arm64-v8a.hap",
                    "sha256": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
                    "size": 9446314, "abi": "arm64-v8a", "api": 19, "channel": "stable",
                    "minVersion": "5.3.10", "notes": "stable", "publishedAt": "2026-12-20T02:00:00Z",
                    "rolloutPercent": 100
                }
            ])
        )]));
        let j = mob_parse_out(&mob_eval(&m, "5.3.10", 5_031_000, "beta", 19).unwrap());
        assert_eq!(j["channel"], "beta");
        let j = mob_parse_out(&mob_eval(&m, "5.3.10", 5_031_000, "stable", 19).unwrap());
        assert_eq!(j["channel"], "stable");

        // beta 请求在只有 stable 时接受 stable
        let m = mob_manifest(&mob_json_with(&[]));
        let j = mob_parse_out(&mob_eval(&m, "5.3.10", 5_031_000, "beta", 19).unwrap());
        assert_eq!(j["channel"], "stable");
        assert_eq!(j["updateAvailable"], true);

        // 请求渠道非法 → OTA_ARG
        let e = mob_eval(&m, "5.3.10", 5_031_000, "nightly", 19).unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");
        // 清单变体 channel 非法 → 校验阶段 OTA_FORMAT
        let bad = mob_manifest(&mob_json_with(&[("platforms.harmony.variants.0.channel", serde_json::json!("nightly"))]));
        let e = mob_eval(&bad, "5.3.10", 5_031_000, "stable", 19).unwrap_err();
        assert!(e.starts_with("OTA_FORMAT|"), "got: {e}");
    }

    #[test]
    fn mobile_evaluate_missing_platform_or_wrong_appid() {
        // 只有 android 平台 → validate 通过，但 evaluate 取 harmony 失败
        let json = mob_json_with(&[(
            "platforms",
            serde_json::json!({
                "android": {
                    "appId": "cn.easyssh.app",
                    "variants": [{
                        "version": "5.4.0", "versionCode": 5040000,
                        "url": "https://easyssh.cn/ota/mobile/android/a.apk",
                        "sha256": "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789",
                        "size": 16424347, "abi": "arm64-v8a", "minSdk": 26, "channel": "stable",
                        "minVersion": "5.3.10", "notes": "android", "publishedAt": "2026-12-20T02:00:00Z",
                        "rolloutPercent": 100
                    }]
                }
            }),
        )]);
        let m = mob_manifest(&json);
        let e = mob_eval(&m, "5.3.10", 5_031_000, "stable", 19).unwrap_err();
        assert!(e.starts_with("OTA_FORMAT|"), "got: {e}");

        // 错 appId → OTA_FORMAT
        let m = mob_manifest(&mob_json_with(&[("platforms.harmony.appId", serde_json::json!("com.evil.app"))]));
        let e = mob_eval(&m, "5.3.10", 5_031_000, "stable", 19).unwrap_err();
        assert!(e.starts_with("OTA_FORMAT|"), "got: {e}");
    }

    #[test]
    fn mobile_args_validated_before_network() {
        let e = validate_mobile_check_args("ftp://x/manifest.json", "id", "stable").unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");
        let e = validate_mobile_check_args("https://x/m.json", "id", "nightly").unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");
        let e = validate_mobile_check_args("https://x/m.json", "  ", "stable").unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");
        let (ch, install) = validate_mobile_check_args("https://x/m.json", " id-1 ", "beta").unwrap();
        assert_eq!(ch, "beta");
        assert_eq!(install, "id-1");
    }

    #[tokio::test]
    async fn mobile_ota_check_mobile_rejects_bad_args_before_network() {
        // 空 installId / 非法 channel 在联网前即返回 OTA_ARG（不发起请求）
        let e = ota_check_mobile(
            "https://example.invalid/ota/mobile/manifest.json".into(),
            Some("5.3.10".into()),
            Some(5_031_000.0),
            "  ".into(),
            "stable".into(),
            19,
        )
        .await
        .unwrap_err();
        assert!(format!("{e:?}").contains("OTA_ARG"), "got: {e:?}");
        let e = ota_check_mobile(
            "https://example.invalid/ota/mobile/manifest.json".into(),
            Some("5.3.10".into()),
            Some(5_031_000.0),
            "id".into(),
            "nightly".into(),
            19,
        )
        .await
        .unwrap_err();
        assert!(format!("{e:?}").contains("OTA_ARG"), "got: {e:?}");
    }
}
