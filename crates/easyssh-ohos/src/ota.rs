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
}
