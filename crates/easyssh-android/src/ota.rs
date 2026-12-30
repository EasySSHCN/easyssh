/*! Android 自建 OTA 客户端：清单拉取 + Ed25519 验签 + APK 下载 + SHA-256 校验。
 *
 * 链路（YG 拍板「安卓走自建 OTA，鸿蒙应用市场暂缓」）：
 *   AboutScreen「检查更新」→ `ota_check(manifestUrl)` → 有新版 → `ota_download(apkUrl, sha256, destDir)`
 *   → FileProvider 安装 Intent。
 *
 * 与桌面版（`src-tauri/src/updater.rs` + `easyssh-core/src/ota_sign.rs`）的关系：
 * - **同一套机制**：发布侧离线 Ed25519 私钥签名清单，公钥编译期嵌进客户端，
 *   客户端验签失败一律拒绝安装，绝无回落分支（桌面 v4 老通道兼容窗口已关闭，
 *   安卓直接按「缺签名即拒绝」实现）。
 * - **不同的字段集与密钥**：桌面签 exe 加密包（size/encUrl），安卓签 APK 直链 +
 *   versionCode，见 `ota_canon.rs` 模块头；两侧公钥独立，互不交叉验证。
 *
 * 公钥内嵌：见 [`OTA_PUBKEY_B64`]（2026-12-12 已轮换为**真实发布公钥**，非占位常量）。
 * 网络层：ureq（阻塞 + rustls 纯 Rust TLS，与 `webdav.rs` / `tunnel.rs` 同源根证书），
 * 跑在 uniffi 内置 tokio worker 的 spawn_blocking 上，不阻塞调用线程。
 *
 * # 错误分类前缀（Kotlin UI 按前缀给本地化提示）
 * ```text
 * OTA_ARG     —— 参数非法（URL 空/非 http(s) / 摘要格式错 / 目标目录空）
 * OTA_PUBKEY  —— 客户端公钥未配置（仍是占位常量），无法验签（fail closed）
 * OTA_NET     —— 清单或 APK 的网络/HTTP 失败
 * OTA_FORMAT  —— 清单 JSON 非法 / 缺字段 / 字段类型不符
 * OTA_SIG     —— 验签失败（篡改、私钥不匹配、签名缺失）
 * OTA_VERSION —— 验签通过但清单版本**不高于本机**（旧清单回放 / 同版本重签回滚），拒绝安装
 * OTA_HASH    —— APK SHA-256 与清单不符（下载损坏或被中间人替换）
 * OTA_IO      —— 本地写文件/建目录失败
 * ```
 *
 * # 版本单调校验（配合私钥泄露事件的补充防线）
 * 签名只能证明「清单确实由发布私钥签过」，**不能证明它是最新那版**：私钥泄露期间
 * 签出的旧清单（或旧清单文件被原样回放）验签完全合法。因此在**验签成功之后**、
 * 返回可安装信息之前加一道 `versionCode` 严格递增校验（清单无 versionCode 时退回
 * `version` 语义化比较），不满足即 `OTA_VERSION|更新包版本不高于当前版本，已拒绝`。
 */
use std::io::{Read, Write};
use std::time::Duration;

use sha2::{Digest, Sha256};

use crate::ota_canon::{self as canon, MobileManifest, MobileVariant, OtaManifest};

/// 客户端内嵌的发布侧公钥（32 字节 Ed25519 公钥的 base64）。
///
/// **真实发布公钥**（2026-12-12 轮换；旧钥指纹 `3d71771fd557cf43` 已随历史提交泄露 → 弃用）。
/// - 来源：`scripts/android-ota-publish.ps1 -Keygen -KeyFile keys/ota-ed25519.key`
///   （脚本打印的「公钥(base64)」原样填入这里，与 `crates/easyssh-ohos/src/ota.rs` 同一把钥）；
/// - 公钥 hex：`f3fc33f86b358c1c365470f0802aec78e37586bfdc6cd357bd2cea05fc9bcfc2`
/// - SHA-256(公钥) 指纹：`949e8a210e041e467a1b9d07e9e99a493ad25d785bb79e1ad3b02f64587b7322`
///   （前 16 hex = `949e8a210e041e46`，即 `ota_canon::pubkey_fingerprint` 返回值）
/// - 记录：`docs/RELEASE-KEY.md`「OTA（安卓 + 鸿蒙）」小节。
///
/// 若有人把它改回 `PLACEHOLDER…`，`ota_check` 会以 `OTA_PUBKEY|...` 明确失败（fail closed，绝不跳过验签）。
pub const OTA_PUBKEY_B64: &str = "8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=";

/// 清单响应体上限（APK 清单只有几百字节；512KB 防御性兜底）
const MANIFEST_MAX_BYTES: usize = 512 * 1024;

/// 统一 mobile 清单的分离签名文件（`manifest.json.sig`）响应上限
const MOBILE_SIG_MAX_BYTES: usize = 4 * 1024;

/// 下载分块大小（64KB，与 SFTP 传输同粒度）
const CHUNK: usize = 64 * 1024;

/// 进度回调最小间隔（字节）：避免小分块回调把 Kotlin UI 线程淹掉
const PROGRESS_STEP: u64 = 256 * 1024;

/// 下载进度回调（Kotlin 实现；Rust 在 spawn_blocking 线程上调用，实现方自行切线程）。
#[uniffi::export(callback_interface)]
pub trait OtaProgressCallback: Send + Sync {
    /// received：已下载字节；total：Content-Length（服务端未给时为 0）
    fn on_progress(&self, received: u64, total: u64);
}

fn agent() -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_secs(15))
        // 单次读超时（不是整包超时）：大 APK 在慢网下也不会被整体掐断
        .timeout_read(Duration::from_secs(60))
        .timeout_write(Duration::from_secs(30))
        .user_agent("EasySSH-Android-OTA/1")
        .build()
}

fn url_for_log(url: &str) -> String {
    // 清单/APK 地址不含凭据，但仍统一剥掉可能内嵌的 userinfo
    if let Some(p) = url.find("://") {
        let rest = &url[p + 3..];
        if let Some(at) = rest.find('@') {
            let host = &rest[at + 1..];
            if !host.is_empty() && !host.contains('@') {
                return format!("{}://<redacted>@{}", &url[..p], host);
            }
        }
    }
    url.to_string()
}

fn is_http_url(url: &str) -> bool {
    let u = url.trim();
    (u.starts_with("https://") || u.starts_with("http://")) && u.len() > 8
}

/// 内嵌公钥解码；占位常量或长度非法 → `OTA_PUBKEY|` 错误（fail closed）
fn client_pubkey() -> Result<[u8; 32], String> {
    if OTA_PUBKEY_B64.starts_with("PLACEHOLDER") {
        return Err(
            "OTA_PUBKEY|客户端 OTA 公钥未配置（OTA_PUBKEY_B64 仍是占位常量）；\
             发布侧请用 ota-sign --keygen 生成密钥并把公钥填入 crates/easyssh-android/src/ota.rs"
                .into(),
        );
    }
    let raw = canon::b64d(OTA_PUBKEY_B64.trim())
        .map_err(|e| format!("OTA_PUBKEY|内嵌公钥 base64 非法: {e}"))?;
    raw.try_into()
        .map_err(|v: Vec<u8>| format!("OTA_PUBKEY|内嵌公钥长度非法({} != 32)", v.len()))
}

/* ============================ 版本单调校验 ============================ */

/// 版本单调校验的错误分类前缀（与 `OTA_*` 同族，Kotlin `OtaError` 按 token 分类）。
///
/// 语义：**验签已通过**，但清单版本不高于本机 → 拒绝（旧清单回放 / 同版本重签回滚）。
/// 与鸿蒙端 `crates/easyssh-ohos/src/ota.rs::ERR_VERSION` 同一常量值，两端行为一致。
pub const ERR_VERSION: &str = "OTA_VERSION";

/// 单调校验结论（显式枚举，避免布尔返回值在调用侧被读反）
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VersionGuard {
    /// 清单版本严格高于本机 → 允许继续（可安装）
    Increasing,
    /// 清单版本 ≤ 本机（回放旧清单 / 同版本重签）→ 拒绝
    NotIncreasing,
}

/// `"5.4.0"` / `"v5.4.0-beta"` → `[5,4,0]`（非数字段按 0，缺位补 0）。
/// 与鸿蒙端 `version_parts` 同实现，保证两端判定一致。
pub fn version_parts(v: &str) -> Vec<u64> {
    let t = v.trim().trim_start_matches(['v', 'V']);
    t.split(['.', '-', '+'])
        .map(|seg| {
            let digits: String = seg.chars().take_while(|c| c.is_ascii_digit()).collect();
            digits.parse::<u64>().unwrap_or(0)
        })
        .collect()
}

/// `a > b`（逐段数值比较，缺位按 0）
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

/// 单调判定：`versionCode` 优先（双方都 > 0 时），否则退回 `version` 点分比较。
///
/// - 清单**无** `versionCode`（0）或本机 `versionCode` 未知（0）→ 只用 `version`；
/// - 两端规则与鸿蒙 `has_update` 逐字一致（同一判定语义，避免两端结论不同）。
pub fn version_guard(m: &OtaManifest, cur_version: &str, cur_code: u64) -> VersionGuard {
    let newer = if m.version_code > 0 && cur_code > 0 {
        m.version_code > cur_code
    } else {
        version_gt(&m.version, cur_version)
    };
    if newer {
        VersionGuard::Increasing
    } else {
        VersionGuard::NotIncreasing
    }
}

/// 单调校验闸门：**验签成功后**调用；不满足严格递增即 `OTA_VERSION|…` 拒绝。
///
/// 位置约束（勿挪动）：必须在 `manifest.verify()` 之后、`check()` 回包之前。
/// 放在验签前毫无意义（未验签的清单本来就不进安装链路），放在回包后等于没拦。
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

/// 清单拉取 + 验签。返回已验签的清单。
fn fetch_and_verify(manifest_url: &str) -> Result<OtaManifest, String> {
    let url = manifest_url.trim();
    if !is_http_url(url) {
        return Err(format!("OTA_ARG|manifestUrl 非 http(s) 地址: {url}"));
    }
    // 先解公钥：公钥没配就没必要发网络请求（也避免把「未配置」伪装成网络错误）
    let pk = client_pubkey()?;

    let resp = agent().request("GET", url).call().map_err(|e| match e {
        ureq::Error::Status(code, _) => {
            format!("OTA_NET|清单拉取失败: HTTP {code} {}", url_for_log(url))
        }
        ureq::Error::Transport(t) => format!("OTA_NET|清单拉取传输失败: {t}"),
    })?;

    let mut body = Vec::new();
    resp.into_reader()
        .take(MANIFEST_MAX_BYTES as u64 + 1)
        .read_to_end(&mut body)
        .map_err(|e| format!("OTA_NET|清单响应读取失败: {e}"))?;
    if body.is_empty() {
        return Err("OTA_NET|清单为空（服务端返回 0 字节）".into());
    }
    if body.len() > MANIFEST_MAX_BYTES {
        return Err(format!(
            "OTA_FORMAT|清单超过 {}KB 上限",
            MANIFEST_MAX_BYTES / 1024
        ));
    }

    let manifest: OtaManifest = serde_json::from_slice(&body)
        .map_err(|e| format!("OTA_FORMAT|清单 JSON 解析失败: {e}"))?;
    manifest.validate()?;
    manifest.verify(&pk)?;
    Ok(manifest)
}

/* ============================ 统一 mobile 清单（easymobile-ota-v1） ============================ */

fn normalize_channel(channel: &str) -> Result<&'static str, String> {
    match channel.trim() {
        "stable" => Ok("stable"),
        "beta" => Ok("beta"),
        other => Err(format!(
            "OTA_ARG|channel 仅支持 stable/beta（实际: {other}）"
        )),
    }
}

fn parse_supported_abis(csv: &str) -> Result<Vec<String>, String> {
    let abis: Vec<String> = csv
        .split(',')
        .map(|s| s.trim().to_ascii_lowercase())
        .filter(|s| !s.is_empty())
        .collect();
    if abis.is_empty() {
        return Err("OTA_ARG|supported_abis_csv 为空".into());
    }
    Ok(abis)
}

/// 按上限读取一个 HTTP(S) 资源；网络/HTTP/读失败均为 `OTA_NET|`，超限用调用方指定前缀。
fn http_get_limited(
    url: &str,
    max: usize,
    what: &str,
    oversize_prefix: &str,
) -> Result<Vec<u8>, String> {
    let resp = agent().request("GET", url).call().map_err(|e| match e {
        ureq::Error::Status(code, _) => {
            format!("OTA_NET|{what}拉取失败: HTTP {code} {}", url_for_log(url))
        }
        ureq::Error::Transport(t) => format!("OTA_NET|{what}拉取传输失败: {t}"),
    })?;
    let mut body = Vec::new();
    resp.into_reader()
        .take(max as u64 + 1)
        .read_to_end(&mut body)
        .map_err(|e| format!("OTA_NET|{what}响应读取失败: {e}"))?;
    if body.len() > max {
        return Err(format!(
            "{oversize_prefix}|{what}超过 {}KB 上限",
            max / 1024
        ));
    }
    Ok(body)
}

/// 纯决策逻辑（已验签、已校验的 mobile 清单）：渠道/ABI/minSdk 过滤 → 选最高 versionCode →
/// 同版/旧版返回 `updateAvailable:false` → minVersion 门 → 灰度桶。
///
/// 成功回包 JSON 字段见 [`check_mobile`]；不包含 `install_id` 等调用方输入值。
pub fn evaluate_mobile_manifest(
    m: &MobileManifest,
    current_version: &str,
    current_version_code: i64,
    install_id: &str,
    channel: &str,
    supported_abis_csv: &str,
    min_sdk: u32,
) -> Result<String, String> {
    canon::validate_mobile(m)?;
    let req_channel = normalize_channel(channel)?;
    let abis = parse_supported_abis(supported_abis_csv)?;
    let cur_ver = current_version.trim().to_string();
    let cur_code = current_version_code.max(0) as u64;
    let pk = client_pubkey()?;

    let android = m
        .platforms
        .android
        .as_ref()
        .ok_or("OTA_FORMAT|清单缺少 android 平台")?;
    if android.app_id.trim() != canon::ANDROID_APP_ID {
        return Err(format!(
            "OTA_FORMAT|android appId 不匹配（期望 {}，实际 {}）",
            canon::ANDROID_APP_ID,
            android.app_id.trim()
        ));
    }

    // eligible = channel 允许 + ABI 在支持列表 + minSdk <= 设备 min_sdk
    // 选最高 versionCode；同 versionCode 时：请求渠道优先（beta 用户优先 beta）→ ABI 列表靠前优先。
    let mut best: Option<(&MobileVariant, usize, u8)> = None;
    for v in &android.variants {
        let chan_ok = v.channel == "stable" || (req_channel == "beta" && v.channel == "beta");
        if !chan_ok {
            continue;
        }
        let abi_norm = v.abi.trim().to_ascii_lowercase();
        let abi_rank = match abis.iter().position(|a| a == &abi_norm) {
            Some(i) => i,
            None => continue,
        };
        let sdk_ok = matches!(v.min_sdk, Some(s) if s > 0 && s <= min_sdk);
        if !sdk_ok {
            continue;
        }
        let chan_rank: u8 = if v.channel == req_channel { 1 } else { 0 };
        let better = match best {
            None => true,
            Some((bv, brank, bchan)) => {
                v.version_code > bv.version_code
                    || (v.version_code == bv.version_code && chan_rank > bchan)
                    || (v.version_code == bv.version_code
                        && chan_rank == bchan
                        && abi_rank < brank)
            }
        };
        if better {
            best = Some((v, abi_rank, chan_rank));
        }
    }
    let (v, _abi_rank, _chan_rank) =
        best.ok_or("OTA_FORMAT|没有适配当前设备的更新变体")?;

    let fp = canon::pubkey_fingerprint(&pk);
    let fetched_at = canon::unix_secs();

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

    // minVersion 门：当前版本低于最低可升级版本 → 提示官网完整包（不提供跨大版本升级）
    let min_v = v.min_version.trim();
    if !min_v.is_empty() && version_gt(min_v, &cur_ver) {
        return Err(format!(
            "{ERR_VERSION}|当前版本低于最低可升级版本（当前 {cur_ver}，最低 {min_v}），请前往官网下载完整安装包"
        ));
    }

    // 灰度：rolloutPercent < 100 且 bucket >= rolloutPercent → 成功返回但不推送
    let pct = v.rollout_percent.unwrap_or(0);
    if pct < 100 && !canon::rollout_included(install_id, &v.channel, v.version_code, pct) {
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
        "minSdk": v.min_sdk.unwrap_or(0),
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

/// 统一 mobile OTA 检查入口（Android）：GET `manifest_url` 与 `manifest_url.sig`（上限 512KB / 4KB），
/// **先验签原始字节再解析**，随后做 appId 校验、渠道/ABI/minSdk 选择、同版/旧版判定、minVersion 门、
/// 灰度桶。`channel` 仅 `stable`/`beta`；`beta` 可同时接受 stable 变体。
///
/// 同版/旧版或灰度排除 → **成功**返回 `updateAvailable:false`（灰度排除另带 `rolloutExcluded:true`）；
/// 当前版本低于选中变体的 `minVersion` → `OTA_VERSION|...`；无适配变体 → `OTA_FORMAT|没有适配当前设备的更新变体`。
/// 不返回 `install_id` 等调用方输入值。
pub async fn check_mobile(
    manifest_url: String,
    current_version: String,
    current_version_code: i64,
    install_id: String,
    channel: String,
    supported_abis_csv: String,
    min_sdk: u32,
) -> Result<String, String> {
    let url = manifest_url.trim().to_string();
    if !is_http_url(&url) {
        return Err(format!("OTA_ARG|manifestUrl 非 http(s) 地址: {url}"));
    }
    let req_channel = normalize_channel(&channel)?;
    let _ = parse_supported_abis(&supported_abis_csv)?;
    let pk = client_pubkey()?;
    let sig_url = format!("{url}.sig");
    let url_for_req = url.clone();

    let (manifest_bytes, sig_text) =
        tokio::task::spawn_blocking(move || -> Result<(Vec<u8>, String), String> {
            let mb = http_get_limited(&url_for_req, MANIFEST_MAX_BYTES, "清单", "OTA_FORMAT")?;
            if mb.is_empty() {
                return Err("OTA_NET|清单为空（服务端返回 0 字节）".into());
            }
            let sb = http_get_limited(&sig_url, MOBILE_SIG_MAX_BYTES, "签名文件", "OTA_SIG")?;
            if sb.is_empty() {
                return Err("OTA_SIG|签名文件为空（服务端返回 0 字节）".into());
            }
            let st = String::from_utf8(sb)
                .map_err(|e| format!("OTA_SIG|签名文件非 UTF-8: {e}"))?;
            Ok((mb, st))
        })
        .await
        .map_err(|e| format!("OTA_IO|内部任务失败: {e}"))??;

    // 先验签原始字节，再解析（verify_mobile_manifest_bytes 内部顺序固定）
    let m = canon::verify_mobile_manifest_bytes(&manifest_bytes, &sig_text, &pk)?;
    let out = evaluate_mobile_manifest(
        &m,
        &current_version,
        current_version_code,
        &install_id,
        req_channel,
        &supported_abis_csv,
        min_sdk,
    )?;
    let n_variants = m
        .platforms
        .android
        .as_ref()
        .map(|p| p.variants.len())
        .unwrap_or(0);
    println!(
        "[EasySSH][I] otaCheckMobile: {} android variants={} verified; channel={} current={} ({})",
        url_for_log(&url),
        n_variants,
        req_channel,
        current_version.trim(),
        current_version_code.max(0)
    );
    Ok(out)
}

/// 安卓 OTA 通道入口（内部实现；uniffi 导出在 `lib.rs`，错误统一包成 `SshError`，
/// 与本 crate 其余通道（webdav/knock/keygen）同一模式）。
///
/// 拉清单 + 验签 + **版本单调校验**，返回 JSON：
/// ```json
/// {"ok":true,"version":"5.4.0","versionCode":5040000,
///  "apkUrl":"https://.../EasySSH-android-5.4.0.apk","sha256":"...","notes":"...",
///  "releaseDate":"2026-12-10","signatureVerified":true,"pubkeyFingerprint":"...",
///  "manifestUrl":"https://.../manifest.json","fetchedAt":1730000000,
///  "currentVersion":"5.3.9","currentVersionCode":5030900,"versionIncreasing":true}
/// ```
///
/// **拒绝语义**：清单版本不高于本机 → `Err("OTA_VERSION|更新包版本不高于当前版本，已拒绝")`，
/// 不回包、不进安装链路（旧清单即使签名合法也不得回放）。
///
/// 当前版本由 Kotlin 侧传入（`BuildConfig.VERSION_NAME` / `BuildConfig.VERSION_CODE`，
/// 见 `android/app/src/main/java/cn/easyssh/app/bridge/SshBridge.kt::otaCheck`），
/// 本函数**不硬编码**任何版本号。
pub async fn check(
    manifest_url: String,
    current_version: String,
    current_version_code: i64,
) -> Result<String, String> {
    let cur_ver = current_version.trim().to_string();
    // i64 → u64：负值（不该出现）按 0 处理，交由 version 比较兜底
    let cur_code = current_version_code.max(0) as u64;

    let m = tokio::task::spawn_blocking(move || fetch_and_verify(&manifest_url))
        .await
        .map_err(|e| format!("OTA_IO|内部任务失败: {e}"))??;

    // 验签通过后的**第二道闸**：版本必须严格递增，否则拒绝（防旧清单回放）
    ensure_version_increasing(&m, &cur_ver, cur_code)?;

    let pk = client_pubkey()?;
    println!(
        "[EasySSH][I] otaCheck: v{} ({}) sha256={}... verified; current v{} ({}) → increasing",
        m.version,
        m.version_code,
        &m.sha256[..8.min(m.sha256.len())],
        cur_ver,
        cur_code
    );
    Ok(serde_json::json!({
        "ok": true,
        "version": m.version,
        "versionCode": m.version_code,
        "apkUrl": m.apk_url,
        "sha256": m.sha256.to_ascii_lowercase(),
        "notes": m.notes,
        "releaseDate": m.release_date,
        "signatureVerified": true,
        "pubkeyFingerprint": canon::pubkey_fingerprint(&pk),
        "fetchedAt": canon::unix_secs(),
        "currentVersion": cur_ver,
        "currentVersionCode": cur_code,
        "versionIncreasing": true,
    })
    .to_string())
}

/// APK 文件名：取 URL 最后一段，只保留安全字符；不以 .apk 结尾时用固定名兜底。
fn apk_file_name(apk_url: &str) -> String {
    let path = apk_url.split(['?', '#']).next().unwrap_or("");
    let last = path.rsplit('/').next().unwrap_or("");
    let mut name: String = last
        .chars()
        .filter(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_'))
        .collect();
    // 去掉 .. 前缀与多重前导点（防目录穿越 / 隐藏文件）
    while name.starts_with('.') {
        name.remove(0);
    }
    if name.is_empty() || !name.to_ascii_lowercase().ends_with(".apk") {
        name = "easyssh-update.apk".into();
    }
    name
}

fn sha256_file_hex(path: &std::path::Path) -> Result<String, String> {
    let mut f = std::fs::File::open(path).map_err(|e| format!("OTA_IO|打开已存在文件失败: {e}"))?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; CHUNK];
    loop {
        let n = f.read(&mut buf).map_err(|e| format!("OTA_IO|读取已存在文件失败: {e}"))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex(&hasher.finalize()))
}

fn hex(d: &[u8]) -> String {
    let mut s = String::with_capacity(d.len() * 2);
    for b in d {
        s.push_str(&format!("{b:02x}"));
    }
    s
}

/// 流式下载 APK → `dest_dir`，边下边算 SHA-256，落盘前校验。
/// `expected_size` 为 `Some(n)` 时额外强制 HTTP Content-Length / 实际字节数 / 最终文件长度均等于 n。
fn download_inner(
    apk_url: &str,
    sha256: &str,
    expected_size: Option<u64>,
    dest_dir: &str,
    progress: &dyn OtaProgressCallback,
) -> Result<String, String> {
    let url = apk_url.trim();
    let want = sha256.trim().to_ascii_lowercase();
    if !is_http_url(url) {
        return Err(format!("OTA_ARG|apkUrl 非 http(s) 地址: {url}"));
    }
    if want.len() != 64 || !want.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err("OTA_ARG|sha256 必须是 64 位 hex 字符串".into());
    }
    if dest_dir.trim().is_empty() {
        return Err("OTA_ARG|目标目录为空".into());
    }
    if matches!(expected_size, Some(0)) {
        return Err("OTA_ARG|size 非法（必须 > 0）".into());
    }

    let dir = std::path::PathBuf::from(dest_dir.trim());
    std::fs::create_dir_all(&dir).map_err(|e| format!("OTA_IO|创建目录失败 {}: {e}", dir.display()))?;
    let name = apk_file_name(url);
    let final_path = dir.join(&name);
    let part_path = dir.join(format!("{name}.part"));

    // 断点续传的简化版：目标文件已存在且摘要匹配 → 直接复用（不重复下 20MB）
    if final_path.exists() {
        let existing_ok = match sha256_file_hex(&final_path) {
            Ok(existing) => {
                let existing_len = std::fs::metadata(&final_path).map(|m| m.len()).unwrap_or(0);
                existing == want
                    && expected_size.map_or(true, |ws| existing_len == ws)
            }
            Err(_) => false,
        };
        if existing_ok {
            let size = std::fs::metadata(&final_path).map(|m| m.len()).unwrap_or(0);
            progress.on_progress(size, size);
            println!("[EasySSH][I] otaDownload: 复用已存在且摘要一致的 {}", final_path.display());
            return Ok(final_path.to_string_lossy().into_owned());
        }
        // 摘要或大小不符（旧包/被改动）→ 删掉重下
        let _ = std::fs::remove_file(&final_path);
    }

    let resp = agent().request("GET", url).call().map_err(|e| match e {
        ureq::Error::Status(code, _) => {
            format!("OTA_NET|APK 下载失败: HTTP {code} {}", url_for_log(url))
        }
        ureq::Error::Transport(t) => format!("OTA_NET|APK 下载传输失败: {t}"),
    })?;
    let total: u64 = resp
        .header("Content-Length")
        .and_then(|v| v.trim().parse::<u64>().ok())
        .unwrap_or(0);
    if let Some(ws) = expected_size {
        if total != ws {
            let _ = std::fs::remove_file(&part_path);
            let _ = std::fs::remove_file(&final_path);
            return Err(format!(
                "OTA_HASH|APK 大小与清单不符（Content-Length {total} != 清单 size {ws}），已丢弃下载文件"
            ));
        }
    }
    if total > 0 && total < 1024 {
        return Err(format!("OTA_NET|APK 响应体过小（{total} 字节，疑似错误页）"));
    }

    let mut reader = resp.into_reader();
    let mut file = std::fs::File::create(&part_path)
        .map_err(|e| format!("OTA_IO|创建临时文件失败 {}: {e}", part_path.display()))?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; CHUNK];
    let mut received: u64 = 0;
    let mut notified: u64 = 0;
    progress.on_progress(0, total);
    loop {
        let n = reader
            .read(&mut buf)
            .map_err(|e| format!("OTA_NET|下载中断: {e}"))?;
        if n == 0 {
            break;
        }
        file.write_all(&buf[..n])
            .map_err(|e| format!("OTA_IO|写入失败 {}: {e}", part_path.display()))?;
        hasher.update(&buf[..n]);
        received += n as u64;
        if received - notified >= PROGRESS_STEP {
            notified = received;
            progress.on_progress(received, total);
        }
    }
    let got = hex(&hasher.finalize());
    let _ = file.flush();
    drop(file);

    if received == 0 {
        let _ = std::fs::remove_file(&part_path);
        let _ = std::fs::remove_file(&final_path);
        return Err("OTA_NET|APK 响应体为空".into());
    }
    if let Some(ws) = expected_size {
        if received != ws {
            let _ = std::fs::remove_file(&part_path);
            let _ = std::fs::remove_file(&final_path);
            return Err(format!(
                "OTA_HASH|APK 实际字节数与清单 size 不符（实际 {received} != 清单 {ws}），已丢弃下载文件"
            ));
        }
    }
    if total > 0 && received != total {
        let _ = std::fs::remove_file(&part_path);
        if expected_size.is_some() {
            let _ = std::fs::remove_file(&final_path);
        }
        return Err(format!("OTA_NET|下载不完整（{received}/{total} 字节）"));
    }
    if got != want {
        // 摘要不符：删掉坏包，绝不留给安装器（这是防中间人替换的最后一道闸）
        let _ = std::fs::remove_file(&part_path);
        if expected_size.is_some() {
            let _ = std::fs::remove_file(&final_path);
        }
        return Err(format!(
            "OTA_HASH|APK SHA-256 校验失败（期望 {want}，实际 {got}），已丢弃下载文件"
        ));
    }
    if let Some(ws) = expected_size {
        let part_len = std::fs::metadata(&part_path).map(|m| m.len()).unwrap_or(0);
        if part_len != ws {
            let _ = std::fs::remove_file(&part_path);
            let _ = std::fs::remove_file(&final_path);
            return Err(format!(
                "OTA_HASH|临时文件大小与清单不符（{part_len} != 清单 size {ws}），已丢弃下载文件"
            ));
        }
    }

    std::fs::rename(&part_path, &final_path)
        .map_err(|e| format!("OTA_IO|落盘失败 {}: {e}", final_path.display()))?;
    if let Some(ws) = expected_size {
        let final_len = std::fs::metadata(&final_path).map(|m| m.len()).unwrap_or(0);
        if final_len != ws {
            let _ = std::fs::remove_file(&final_path);
            let _ = std::fs::remove_file(&part_path);
            return Err(format!(
                "OTA_HASH|最终文件大小与清单不符（{final_len} != 清单 size {ws}），已丢弃下载文件"
            ));
        }
    }
    progress.on_progress(received, received.max(total));
    println!(
        "[EasySSH][I] otaDownload: {} → {} ({} bytes, sha256 ok)",
        url_for_log(url),
        final_path.display(),
        received
    );
    Ok(final_path.to_string_lossy().into_owned())
}

/// 旧下载入口：不校验清单 size（保持旧 `ota_download` 行为不变）。
fn download(apk_url: &str, sha256: &str, dest_dir: &str, progress: &dyn OtaProgressCallback) -> Result<String, String> {
    download_inner(apk_url, sha256, None, dest_dir, progress)
}

/// 内部实现：下载到 `dest_dir`（Kotlin 传 `context.filesDir/ota`），返回本地绝对路径。
/// 进度通过 [`OtaProgressCallback`] 上报（可选：传空实现即无进度）。
/// uniffi 导出见 `lib.rs::ota_download`。
pub async fn download_to(
    apk_url: String,
    sha256: String,
    dest_dir: String,
    on_progress: Box<dyn OtaProgressCallback>,
) -> Result<String, String> {
    tokio::task::spawn_blocking(move || download(&apk_url, &sha256, &dest_dir, on_progress.as_ref()))
        .await
        .map_err(|e| format!("OTA_IO|内部任务失败: {e}"))?
}

/// 统一 mobile 下载入口（内部实现）：在旧下载流程上强制校验清单 `size`
/// （HTTP Content-Length / 实际字节数 / 临时与最终文件长度必须等于 `size`；
/// 不匹配删除临时文件与最终文件并返回 `OTA_HASH|`）。`size <= 0` → `OTA_ARG|`。
/// uniffi 导出见 `lib.rs::ota_download_mobile`。
pub async fn download_to_with_size(
    apk_url: String,
    sha256: String,
    size: i64,
    dest_dir: String,
    on_progress: Box<dyn OtaProgressCallback>,
) -> Result<String, String> {
    if size <= 0 {
        return Err(format!("OTA_ARG|size 非法（必须 > 0）: {size}"));
    }
    tokio::task::spawn_blocking(move || {
        download_inner(&apk_url, &sha256, Some(size as u64), &dest_dir, on_progress.as_ref())
    })
    .await
    .map_err(|e| format!("OTA_IO|内部任务失败: {e}"))?
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Noop;
    impl OtaProgressCallback for Noop {
        fn on_progress(&self, _received: u64, _total: u64) {}
    }

    #[test]
    fn apk_name_is_sanitized() {
        assert_eq!(
            apk_file_name("https://ota.example.com/ota/android/apk/EasySSH-android-5.4.0.apk"),
            "EasySSH-android-5.4.0.apk"
        );
        assert_eq!(apk_file_name("https://x/y/app.apk?v=1#frag"), "app.apk");
        // 穿越 / 隐藏文件 / 非 apk → 固定名
        assert_eq!(apk_file_name("https://x/..%2f..%2fetc/passwd"), "easyssh-update.apk");
        assert_eq!(apk_file_name("https://x/.hidden"), "easyssh-update.apk");
        assert_eq!(apk_file_name("https://x/app.apk/"), "easyssh-update.apk");
        assert_eq!(apk_file_name(""), "easyssh-update.apk");
    }

    #[test]
    fn arg_validation() {
        let d = download("ftp://x/a.apk", &"a".repeat(64), "d", &Noop);
        assert!(d.unwrap_err().starts_with("OTA_ARG|"));
        let d = download("https://x/a.apk", "zz", "d", &Noop);
        assert!(d.unwrap_err().starts_with("OTA_ARG|"));
        let d = download("https://x/a.apk", &"a".repeat(64), "  ", &Noop);
        assert!(d.unwrap_err().starts_with("OTA_ARG|"));
    }

    #[test]
    fn embedded_pubkey_is_real_and_stable() {
        // 2026-12-12 轮换后：内嵌公钥必须是真实发布公钥（不再是占位常量），
        // 且指纹与 docs/RELEASE-KEY.md / 鸿蒙端常量一致。漂移即红。
        assert!(!OTA_PUBKEY_B64.starts_with("PLACEHOLDER"));
        let pk = client_pubkey().expect("内嵌公钥应可解出 32 字节");
        assert_eq!(pk.len(), 32);
        assert_eq!(canon::pubkey_fingerprint(&pk), "949e8a210e041e46");
    }

    #[test]
    fn download_reuses_verified_existing_file() {
        // 已存在且摘要一致的本地文件 → 不再发网络请求，直接返回路径
        let dir = std::env::temp_dir().join("easyssh-ota-test-reuse");
        let _ = std::fs::create_dir_all(&dir);
        let f = dir.join("app.apk");
        std::fs::write(&f, b"hello-ota").unwrap();
        let digest = hex(&Sha256::digest(b"hello-ota"));
        let out = download("https://127.0.0.1:1/app.apk", &digest, dir.to_str().unwrap(), &Noop).unwrap();
        assert!(out.ends_with("app.apk"));
        let _ = std::fs::remove_dir_all(&dir);
    }

    /* ---------------- 版本单调校验（防旧清单回放） ---------------- */

    /// 造一份「已验签」的清单（这里只关心版本字段，签名流程由 ota_canon 测试覆盖）
    fn manifest_with(version: &str, code: u64) -> OtaManifest {
        OtaManifest {
            version: version.into(),
            version_code: code,
            apk_url: "https://ota.example.com/ota/android/apk/EasySSH-android.apk".into(),
            sha256: "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789".into(),
            notes: "更新说明".into(),
            release_date: "2026-12-10".into(),
            signature: "c2ln".into(),
        }
    }

    /// ① 清单版本更高 → 通过（versionCode 路径 + version 语义化路径都要过）
    #[test]
    fn version_guard_passes_when_manifest_is_newer() {
        // versionCode 路径：5.4.0 (5040000) > 本机 5.3.9 (5030900)
        let m = manifest_with("5.4.0", 5_040_000);
        assert_eq!(version_guard(&m, "5.3.9", 5_030_900), VersionGuard::Increasing);
        assert!(ensure_version_increasing(&m, "5.3.9", 5_030_900).is_ok());
        // 同版号但 versionCode 更高也算升级（发布侧补丁包常这么发）
        let m2 = manifest_with("5.3.9", 5_030_901);
        assert!(ensure_version_increasing(&m2, "5.3.9", 5_030_900).is_ok());
        // 清单**无** versionCode（老清单/桌面兼容格式）→ 退回语义化比较；5.10.0 > 5.9.9
        let legacy = manifest_with("5.10.0", 0);
        assert_eq!(version_guard(&legacy, "5.9.9", 5_030_900), VersionGuard::Increasing);
        assert!(ensure_version_increasing(&legacy, "5.9.9", 5_030_900).is_ok());
        // 本机 versionCode 未知（Kotlin 没传/取不到 → 0）→ 同样退回语义化比较
        let m3 = manifest_with("5.4.0", 5_040_000);
        assert!(ensure_version_increasing(&m3, "5.3.9", 0).is_ok());
    }

    /// ② 清单版本相同或更低 → 拒绝（含「回放旧清单」场景）
    #[test]
    fn version_guard_rejects_same_or_older_manifest() {
        // 同版本重签（签名合法、内容一致）：versionCode 相等 → 拒
        let same = manifest_with("5.3.9", 5_030_900);
        let e = ensure_version_increasing(&same, "5.3.9", 5_030_900).unwrap_err();
        assert!(e.starts_with("OTA_VERSION|"), "got: {e}");
        assert!(e.contains("更新包版本不高于当前版本，已拒绝"), "got: {e}");

        // 回放旧清单：私钥泄露期签出的 5.3.0 被原样回放 → 版本更低 → 拒
        let replay = manifest_with("5.3.0", 5_030_000);
        assert_eq!(version_guard(&replay, "5.3.9", 5_030_900), VersionGuard::NotIncreasing);
        assert!(ensure_version_increasing(&replay, "5.3.9", 5_030_900).is_err());
        // 更极端的回放：直接降一个大版本
        let ancient = manifest_with("4.0.0", 4_000_000);
        assert!(ensure_version_increasing(&ancient, "5.3.9", 5_030_900).is_err());

        // versionCode 降级但 version 字符串写成更大的值 → 仍拒（versionCode 优先，防绕过）
        let sneaky = manifest_with("9.0.0", 5_000_000);
        assert!(ensure_version_increasing(&sneaky, "5.3.9", 5_030_900).is_err());

        // 无 versionCode 的老清单 + version 相同 → 拒（语义化比较不满足严格大于）
        let legacy_same = manifest_with("5.3.9", 0);
        assert!(ensure_version_increasing(&legacy_same, "5.3.9", 5_030_900).is_err());
        let legacy_older = manifest_with("5.3.2-beta", 0);
        assert!(ensure_version_increasing(&legacy_older, "5.3.9", 5_030_900).is_err());
    }

    /// version 解析与比较（与鸿蒙端 version_parts/version_gt 同口径）
    #[test]
    fn version_parts_are_semver_like() {
        assert_eq!(version_parts("5.4.0"), vec![5, 4, 0]);
        assert_eq!(version_parts("v5.3.2-beta"), vec![5, 3, 2, 0]);
        assert!(version_gt("5.10.0", "5.9.9"));
        assert!(!version_gt("5.3.9", "5.3.9"));
        assert!(version_gt("6", "5.99.99"));
    }

    /* ---------------- 统一 mobile 清单选择/版本/灰度 ---------------- */

    use crate::ota_canon::{MobilePlatform, MobilePlatforms};

    const TEST_SHA: &str =
        "ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789";

    fn mv(
        version: &str,
        code: u64,
        abi: &str,
        channel: &str,
        min_sdk: u32,
        min_version: &str,
        rollout: u16,
    ) -> MobileVariant {
        MobileVariant {
            version: version.into(),
            version_code: code,
            url: format!(
                "https://easyssh.cn/ota/mobile/android/EasySSH-android-{version}-{abi}.apk"
            ),
            sha256: TEST_SHA.into(),
            size: 16_424_347,
            abi: abi.into(),
            min_sdk: Some(min_sdk),
            api: None,
            channel: channel.into(),
            min_version: min_version.into(),
            notes: "测试说明".into(),
            published_at: "2026-12-20T02:00:00Z".into(),
            rollout_percent: Some(rollout),
        }
    }

    fn mm(variants: Vec<MobileVariant>) -> MobileManifest {
        MobileManifest {
            schema: canon::MOBILE_SCHEMA.into(),
            generated_at: "2026-12-20T02:00:00Z".into(),
            platforms: MobilePlatforms {
                android: Some(MobilePlatform {
                    app_id: canon::ANDROID_APP_ID.into(),
                    variants,
                }),
                harmony: None,
            },
        }
    }

    fn eval(m: &MobileManifest, cur_ver: &str, cur_code: i64, abis: &str, channel: &str, sdk: u32) -> Result<String, String> {
        evaluate_mobile_manifest(m, cur_ver, cur_code, "test-install", channel, abis, sdk)
    }

    fn parse_out(s: &str) -> serde_json::Value {
        serde_json::from_str(s).unwrap()
    }

    #[test]
    fn mobile_evaluate_filters_abi_and_minsdk() {
        let m = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100)]);

        // ABI 不匹配
        let e = eval(&m, "5.3.10", 5_031_000, "armeabi-v7a", "stable", 26).unwrap_err();
        assert_eq!(e, "OTA_FORMAT|没有适配当前设备的更新变体");

        // 设备 min_sdk 低于变体 minSdk
        let e = eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "stable", 25).unwrap_err();
        assert_eq!(e, "OTA_FORMAT|没有适配当前设备的更新变体");

        // 命中：返回完整字段，sha256 归一化小写，不回传 install_id
        let out = eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap();
        assert!(!out.contains("test-install"), "installId leaked: {out}");
        let j = parse_out(&out);
        assert_eq!(j["updateAvailable"], true);
        assert_eq!(j["rolloutExcluded"], false);
        assert_eq!(j["version"], "5.4.0");
        assert_eq!(j["versionCode"], 5_040_000);
        assert_eq!(j["abi"], "arm64-v8a");
        assert_eq!(j["minSdk"], 26);
        assert_eq!(j["size"], 16_424_347);
        assert_eq!(j["channel"], "stable");
        assert_eq!(j["minVersion"], "5.3.10");
        assert_eq!(j["publishedAt"], "2026-12-20T02:00:00Z");
        assert_eq!(j["rolloutPercent"], 100);
        assert_eq!(j["sha256"], TEST_SHA.to_ascii_lowercase());
        assert_eq!(j["signatureVerified"], true);
        assert_eq!(j["pubkeyFingerprint"], "949e8a210e041e46");
        assert_eq!(j["currentVersion"], "5.3.10");
        assert_eq!(j["currentVersionCode"], 5_031_000);
        assert!(j["fetchedAt"].as_u64().unwrap() > 0);
    }

    #[test]
    fn mobile_evaluate_abi_order_and_highest_version() {
        // 同 versionCode：按 supported_abis_csv 顺序取靠前 ABI
        let m = mm(vec![
            mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100),
            mv("5.4.0", 5_040_000, "armeabi-v7a", "stable", 26, "5.3.10", 100),
        ]);
        let j = parse_out(&eval(&m, "5.3.10", 5_031_000, "armeabi-v7a,arm64-v8a", "stable", 26).unwrap());
        assert_eq!(j["abi"], "armeabi-v7a");
        let j = parse_out(&eval(&m, "5.3.10", 5_031_000, "arm64-v8a,armeabi-v7a", "stable", 26).unwrap());
        assert_eq!(j["abi"], "arm64-v8a");

        // versionCode 更高优先于 ABI 顺序
        let m = mm(vec![
            mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100),
            mv("5.4.1", 5_040_100, "armeabi-v7a", "stable", 26, "5.3.10", 100),
        ]);
        let j = parse_out(&eval(&m, "5.3.10", 5_031_000, "arm64-v8a,armeabi-v7a", "stable", 26).unwrap());
        assert_eq!(j["abi"], "armeabi-v7a");
        assert_eq!(j["versionCode"], 5_040_100);
        assert_eq!(j["version"], "5.4.1");

        // minSdk 过滤：arm64 变体 minSdk 27，设备 26 → 落到 v7 变体
        let m = mm(vec![
            mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 27, "5.3.10", 100),
            mv("5.4.0", 5_040_000, "armeabi-v7a", "stable", 26, "5.3.10", 100),
        ]);
        let j = parse_out(&eval(&m, "5.3.10", 5_031_000, "arm64-v8a,armeabi-v7a", "stable", 26).unwrap());
        assert_eq!(j["abi"], "armeabi-v7a");
    }

    #[test]
    fn mobile_evaluate_same_or_older_returns_update_available_false() {
        // 同 versionCode → 成功返回 updateAvailable:false（不是 OTA_VERSION 错误）
        let m = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100)]);
        let out = eval(&m, "5.4.0", 5_040_000, "arm64-v8a", "stable", 26).unwrap();
        assert!(!out.contains("test-install"));
        let j = parse_out(&out);
        assert_eq!(j["updateAvailable"], false);
        assert_eq!(j["rolloutExcluded"], false);
        assert_eq!(j["reason"], "upToDate");
        assert_eq!(j["signatureVerified"], true);

        // 旧 versionCode（清单比本机低）→ 同样成功返回 updateAvailable:false
        let j = parse_out(&eval(&m, "5.5.0", 5_050_000, "arm64-v8a", "stable", 26).unwrap());
        assert_eq!(j["updateAvailable"], false);
        // 负的当前 versionCode 按 0 处理 → 视为有更新（版本名不低于 minVersion）
        let j = parse_out(&eval(&m, "5.3.10", -1, "arm64-v8a", "stable", 26).unwrap());
        assert_eq!(j["updateAvailable"], true);
    }

    #[test]
    fn mobile_evaluate_min_version_blocks_too_low_current() {
        let m = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.4.0", 100)]);
        // 当前 5.3.10 < minVersion 5.4.0 → OTA_VERSION（提示官网完整包）
        let e = eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap_err();
        assert!(e.starts_with("OTA_VERSION|"), "got: {e}");
        assert!(e.contains("当前版本低于最低可升级版本"), "got: {e}");
        assert!(e.contains("官网"), "got: {e}");
        // 当前版本不低于 minVersion → 正常有更新
        let j = parse_out(&eval(&m, "5.4.0-beta", 5_031_000, "arm64-v8a", "stable", 26).unwrap());
        assert_eq!(j["updateAvailable"], true);
        // 空 minVersion 视为无门槛
        let m = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "", 100)]);
        assert_eq!(parse_out(&eval(&m, "1.0.0", 1, "arm64-v8a", "stable", 26).unwrap())["updateAvailable"], true);
    }

    #[test]
    fn mobile_evaluate_rollout_exclusion() {
        // test-install + stable + 5040000 的桶 = 98
        let m50 = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 50)]);
        let out = eval(&m50, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap();
        let j = parse_out(&out);
        assert_eq!(j["updateAvailable"], false);
        assert_eq!(j["rolloutExcluded"], true);
        assert_eq!(j["reason"], "rolloutExcluded");
        assert!(!out.contains("test-install"));
        // rolloutPercent=0 → 恒排除
        let m0 = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 0)]);
        let j = parse_out(&eval(&m0, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap());
        assert_eq!(j["rolloutExcluded"], true);
        assert_eq!(j["updateAvailable"], false);
        // 98 < 99 → 命中；100 → 命中
        let m99 = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 99)]);
        let j = parse_out(&eval(&m99, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap());
        assert_eq!(j["updateAvailable"], true);
        assert_eq!(j["rolloutExcluded"], false);
        let m100 = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100)]);
        let j = parse_out(&eval(&m100, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap());
        assert_eq!(j["updateAvailable"], true);
    }

    #[test]
    fn mobile_evaluate_channel_rules() {
        // stable 请求只看 stable；beta 请求可看 beta + stable，且更高 versionCode 优先
        let m = mm(vec![
            mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100),
            mv("5.4.1-beta.1", 5_040_101, "arm64-v8a", "beta", 26, "5.3.10", 100),
        ]);
        let j = parse_out(&eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap());
        assert_eq!(j["channel"], "stable");
        assert_eq!(j["versionCode"], 5_040_000);
        let j = parse_out(&eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "beta", 26).unwrap());
        assert_eq!(j["channel"], "beta");
        assert_eq!(j["versionCode"], 5_040_101);

        // 同 versionCode：beta 用户优先 beta 变体
        let m = mm(vec![
            mv("5.4.0", 5_040_000, "arm64-v8a", "beta", 26, "5.3.10", 100),
            mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100),
        ]);
        let j = parse_out(&eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "beta", 26).unwrap());
        assert_eq!(j["channel"], "beta");
        let j = parse_out(&eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap());
        assert_eq!(j["channel"], "stable");

        // beta 请求在只有 stable 时接受 stable
        let m = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100)]);
        let j = parse_out(&eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "beta", 26).unwrap());
        assert_eq!(j["channel"], "stable");
        assert_eq!(j["updateAvailable"], true);

        // 请求渠道非法 → OTA_ARG
        let e = eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "nightly", 26).unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");
        // 清单里变体 channel 非法 → 校验阶段 OTA_FORMAT
        let bad = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "nightly", 26, "5.3.10", 100)]);
        let e = eval(&bad, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap_err();
        assert!(e.starts_with("OTA_FORMAT|"), "got: {e}");
    }

    #[test]
    fn mobile_evaluate_wrong_appid_or_missing_android() {
        let mut m = mm(vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100)]);
        m.platforms.android.as_mut().unwrap().app_id = "com.evil.app".into();
        let e = eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap_err();
        assert!(e.starts_with("OTA_FORMAT|"), "got: {e}");

        let m = MobileManifest {
            schema: canon::MOBILE_SCHEMA.into(),
            generated_at: "2026-12-20T02:00:00Z".into(),
            platforms: MobilePlatforms {
                android: None,
                harmony: Some(MobilePlatform {
                    app_id: canon::ANDROID_APP_ID.into(),
                    variants: vec![mv("5.4.0", 5_040_000, "arm64-v8a", "stable", 26, "5.3.10", 100)],
                }),
            },
        };
        let e = eval(&m, "5.3.10", 5_031_000, "arm64-v8a", "stable", 26).unwrap_err();
        assert!(e.starts_with("OTA_FORMAT|"), "got: {e}");
    }

    #[tokio::test]
    async fn mobile_check_args_are_validated_before_network() {
        // 非法 manifest_url → OTA_ARG（不会发请求）
        let e = check_mobile(
            "ftp://x/manifest.json".into(),
            "5.3.10".into(),
            5_031_000,
            "id".into(),
            "stable".into(),
            "arm64-v8a".into(),
            26,
        )
        .await
        .unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");

        // 非法 channel → OTA_ARG（在 spawn_blocking/网络前返回）
        let e = check_mobile(
            "https://example.invalid/ota/mobile/manifest.json".into(),
            "5.3.10".into(),
            5_031_000,
            "id".into(),
            "nightly".into(),
            "arm64-v8a".into(),
            26,
        )
        .await
        .unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");

        // 空 ABI 列表 → OTA_ARG
        let e = check_mobile(
            "https://example.invalid/ota/mobile/manifest.json".into(),
            "5.3.10".into(),
            5_031_000,
            "id".into(),
            "stable".into(),
            " , ".into(),
            26,
        )
        .await
        .unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");
    }

    #[tokio::test]
    async fn mobile_download_size_argument_is_validated() {
        let e = download_to_with_size(
            "https://x/a.apk".into(),
            "a".repeat(64),
            0,
            "d".into(),
            Box::new(Noop),
        )
        .await
        .unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");
        let e = download_to_with_size(
            "https://x/a.apk".into(),
            "a".repeat(64),
            -5,
            "d".into(),
            Box::new(Noop),
        )
        .await
        .unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");
    }

    #[test]
    fn mobile_download_reuse_requires_matching_size() {
        // 已存在文件：摘要 + size 都匹配 → 复用，不发网络请求
        let dir = std::env::temp_dir().join("easyssh-ota-test-mobile-reuse");
        let _ = std::fs::create_dir_all(&dir);
        let f = dir.join("app.apk");
        std::fs::write(&f, b"hello-ota").unwrap();
        let digest = hex(&Sha256::digest(b"hello-ota"));
        let out = download_inner(
            "https://127.0.0.1:1/app.apk",
            &digest,
            Some(9),
            dir.to_str().unwrap(),
            &Noop,
        )
        .unwrap();
        assert!(out.ends_with("app.apk"));
        let _ = std::fs::remove_dir_all(&dir);

        // size=0 在进入网络前即被拒绝
        let e = download_inner("https://127.0.0.1:1/app.apk", &digest, Some(0), "d", &Noop).unwrap_err();
        assert!(e.starts_with("OTA_ARG|"), "got: {e}");
    }
}
