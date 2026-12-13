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

use crate::ota_canon::{self as canon, OtaManifest};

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
fn download(apk_url: &str, sha256: &str, dest_dir: &str, progress: &dyn OtaProgressCallback) -> Result<String, String> {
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

    let dir = std::path::PathBuf::from(dest_dir.trim());
    std::fs::create_dir_all(&dir).map_err(|e| format!("OTA_IO|创建目录失败 {}: {e}", dir.display()))?;
    let name = apk_file_name(url);
    let final_path = dir.join(&name);
    let part_path = dir.join(format!("{name}.part"));

    // 断点续传的简化版：目标文件已存在且摘要匹配 → 直接复用（不重复下 20MB）
    if final_path.exists() {
        if let Ok(existing) = sha256_file_hex(&final_path) {
            if existing == want {
                let size = std::fs::metadata(&final_path).map(|m| m.len()).unwrap_or(0);
                progress.on_progress(size, size);
                println!("[EasySSH][I] otaDownload: 复用已存在且摘要一致的 {}", final_path.display());
                return Ok(final_path.to_string_lossy().into_owned());
            }
        }
        // 摘要不符（旧包/被改动）→ 删掉重下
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

    if received == 0 {
        let _ = std::fs::remove_file(&part_path);
        return Err("OTA_NET|APK 响应体为空".into());
    }
    if total > 0 && received != total {
        let _ = std::fs::remove_file(&part_path);
        return Err(format!("OTA_NET|下载不完整（{received}/{total} 字节）"));
    }
    if got != want {
        // 摘要不符：删掉坏包，绝不留给安装器（这是防中间人替换的最后一道闸）
        let _ = std::fs::remove_file(&part_path);
        return Err(format!(
            "OTA_HASH|APK SHA-256 校验失败（期望 {want}，实际 {got}），已丢弃下载文件"
        ));
    }

    std::fs::rename(&part_path, &final_path)
        .map_err(|e| format!("OTA_IO|落盘失败 {}: {e}", final_path.display()))?;
    progress.on_progress(received, received.max(total));
    println!(
        "[EasySSH][I] otaDownload: {} → {} ({} bytes, sha256 ok)",
        url_for_log(url),
        final_path.display(),
        received
    );
    Ok(final_path.to_string_lossy().into_owned())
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
}
