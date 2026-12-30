//! # easyssh-android
//!
//! EasySSH 安卓端唯一原生门面（对齐 docs/mobile-ui-design.md §8 技术路线：UniFFI → Kotlin）。
//! API 面与 crates/easyssh-ohos 同等（version / probe / handshake / ssh_connect / shell 流 /
//! write / resize / disconnect / SFTP ls·download·upload / 网关隧道 / known_hosts 指纹），
//! 绑定层 NAPI → UniFFI（参考 Jmail core/bindings 模式）。
//!
//! UniFFI 选型（二选一定案）：**UniFFI**。
//! - Jmail 已验证 uniffi 0.28.3 + tokio async_runtime 在 Android 真机通路（bindings 提交 + jniLibs 集成）；
//! - async 导出（connect/SFTP）直接映射 Kotlin suspend；shell 下行用 callback interface
//!   （对齐 ohos TSFN 语义）；省掉 JNI 手写 marshalling/全局引用/线程 attach 的大量易错面。
//! - JNI 直连方案仅在需要零依赖单 so 时更优，此处绑定面广（对象+回调+异步），UniFFI 代码量与出错面更小。
//!
//! Kotlin 集成：
//! - `cargo ndk` 三 ABI 编 so → android/app/src/main/jniLibs/<abi>/libeasyssh_android.so
//! - uniffi-bindgen 生成 Kotlin（包名 easyssh_android）→ android/app/src/main/java/
//! - Kotlin 门面对象 SshBridge 在 cn.easyssh.app.bridge（System.loadLibrary("easyssh_android")）

mod fko_ffi;
mod knock;
mod keygen;
mod masterpw;
mod ppk;
mod spa;
mod ssh;
mod tunnel;
mod webdav;

/// 安卓 OTA 清单规范化签名/验签（纯数据；`src/bin/ota-sign.rs` 也编同一份文件）
#[path = "ota_canon.rs"]
pub mod ota_canon;
/// 安卓 OTA 客户端通道（清单拉取 + 验签 + APK 下载 + SHA-256 校验）
pub mod ota;

pub use ota::OtaProgressCallback;
pub use ssh::{last_host_fingerprint, sftp_download, sftp_download_dir, sftp_ls, sftp_mkdir, sftp_remove, sftp_rename, sftp_stat, sftp_upload, ssh_connect, SshSession};
/// C-01：流式 + 断点续传 + 进度 + 取消的 SFTP 通道（大文件走这套，旧 API 仅留小文件兼容）
pub use ssh::{sftp_download_resumable, sftp_upload_resumable, sftp_transfer_cancel,
    SftpProgressCallback, SftpTransferOutcome, SFTP_MAX_FILE_BYTES};
/// C-02：主密码（Argon2id wrap:v3 同源）+ PIN 同源派生
pub use masterpw::{
    masterpw_change, masterpw_export_dek, masterpw_import, masterpw_init, masterpw_is_unlocked,
    masterpw_lock, masterpw_unlock, masterpw_unlock_with, masterpw_wrap_with,
};
pub use tunnel::{ssh_connect_via_gateway, GatewayTunnel};

use std::io::Read;
use std::net::{TcpStream, ToSocketAddrs};
use std::time::Duration;

/// UniFFI scaffolding（namespace = easyssh_android）
uniffi::setup_scaffolding!();

/// UniFFI 错误类型：msg 透传给 Kotlin（SshException.Ssh(msg)）。
/// 字段名不用 message：uniffi Kotlin 生成层会与 Throwable.message 冲突（conflicting declarations）。
/// 错误文本保留 ohos 版分类前缀（HOST_KEY_MISMATCH / AUTH_PUBLICKEY_REJECTED /
/// KEY_DECODE / auth: / connect: / GW_*），Kotlin 侧按前缀驱动 UI 策略。
#[derive(Debug, uniffi::Error)]
pub enum SshError {
    Ssh { msg: String },
}

impl std::fmt::Display for SshError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            SshError::Ssh { msg } => write!(f, "{msg}"),
        }
    }
}

/// shell 下行回调接口（对齐 ohos ThreadsafeFunction，跨线程调用；
/// Kotlin 实现需自行调度到目标线程，SshBridge 内做 16ms 合帧后再 evaluateJavascript）。
#[uniffi::export(callback_interface)]
pub trait TerminalEventCallback: Send + Sync {
    fn on_event(&self, message: String);
}

/// POC-2 最小验证：返回构建/运行时信息。
/// 内部做一次 easyssh-core wrap/unwrap roundtrip，证明 core crate 已链入且在 Android 运行。
#[uniffi::export]
pub fn version() -> String {
    // easyssh-core 冒烟自检：DEK wrap/unwrap 往返
    let core_selftest = match run_core_selftest() {
        Ok(()) => "core=ok".to_string(),
        Err(e) => format!("core=FAIL:{e}"),
    };
    format!(
        "easyssh-android {} | russh 0.45 | uniffi | {}",
        env!("CARGO_PKG_VERSION"),
        core_selftest
    )
}

fn run_core_selftest() -> Result<(), String> {
    let dek = [0x51u8; 32];
    let wrapped = easyssh_core::crypto::wrap_dek(&dek, "poc-passphrase")?;
    // R-20261203-002/S-02：unwrap_dek 返回 Zeroizing<Vec<u8>>（drop 自动清零）
    let unwrapped = easyssh_core::crypto::unwrap_dek(&wrapped, "poc-passphrase")?;
    if unwrapped.as_slice() != dek {
        return Err("wrap/unwrap roundtrip mismatch".into());
    }
    Ok(())
}

/// POC-3：TCP 连接 + 读 SSH-2.0 横幅（同步阻塞实现）。
/// 返回 "OK|SSH-2.0-xxx" 或 "ERR|原因"。
#[uniffi::export]
pub fn ssh_probe(host: String, port: u32) -> String {
    let port16 = match u16::try_from(port) {
        Ok(p) => p,
        Err(_) => return "ERR|port out of range".into(),
    };
    let addrs = match (host.as_str(), port16).to_socket_addrs() {
        Ok(a) => a.collect::<Vec<_>>(),
        Err(e) => return format!("ERR|dns: {e}"),
    };
    if addrs.is_empty() {
        return "ERR|dns: no addresses".into();
    }
    let mut last_err = String::from("no attempt");
    for addr in addrs {
        match TcpStream::connect_timeout(&addr, Duration::from_secs(10)) {
            Ok(mut stream) => {
                let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
                let _ = stream.set_nodelay(true);
                let mut buf = [0u8; 256];
                let mut banner = Vec::new();
                // 读到第一个 \n 或 255 字节为止（SSH-2.0 版本交换行）
                match stream.read(&mut buf) {
                    Ok(0) => last_err = "EOF before banner".into(),
                    Ok(n) => {
                        banner.extend_from_slice(&buf[..n]);
                        let line = String::from_utf8_lossy(&banner);
                        let line = line.lines().next().unwrap_or("").trim_end().to_string();
                        if line.starts_with("SSH-") {
                            return format!("OK|{line}");
                        }
                        last_err = format!("no SSH- banner: {line:?}");
                    }
                    Err(e) => last_err = format!("read: {e}"),
                }
            }
            Err(e) => last_err = format!("connect {addr}: {e}"),
        }
    }
    format!("ERR|{last_err}")
}

/// POC-3 加分项：完整 russh 客户端握手（版本交换 + KEX，不做认证），
/// 跑在 uniffi 内置 tokio runtime 上，证明 russh 异步栈在 Android 真实可用。
#[uniffi::export(async_runtime = "tokio")]
pub async fn ssh_handshake(host: String, port: u32) -> Result<String, SshError> {
    let port16 = u16::try_from(port).map_err(|_| SshError::Ssh {
        msg: "port out of range".into(),
    })?;
    let config = std::sync::Arc::new(russh::client::Config {
        inactivity_timeout: Some(Duration::from_secs(20)),
        ..russh::client::Config::default()
    });
    // russh 0.45 无 connect 超时字段，外层用 tokio::time::timeout 兜底
    let handle = tokio::time::timeout(Duration::from_secs(10), async {
        russh::client::connect(config, (host.as_str(), port16), ProbeHandler).await
    })
    .await
    .map_err(|_| SshError::Ssh {
        msg: format!("handshake: connect timeout after 10s to {host}:{port16}"),
    })?
    .map_err(|e| SshError::Ssh {
        msg: format!("handshake: {e}"),
    })?;
    handle
        .disconnect(russh::Disconnect::ByApplication, "poc done", "en")
        .await
        .map_err(|e| SshError::Ssh {
            msg: format!("disconnect: {e}"),
        })?;
    Ok("HANDSHAKE_OK|version-exchange+kex completed".into())
}

struct ProbeHandler;

#[async_trait::async_trait]
impl russh::client::Handler for ProbeHandler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        _server_public_key: &russh_keys::key::PublicKey,
    ) -> Result<bool, Self::Error> {
        // POC：接受任意主机密钥（生产实现需录入 known_hosts 并校验）
        Ok(true)
    }
}

/// W1 known_hosts 顶层入口：最近一次握手采集到的 host key 指纹（"SHA256:xxxx"），无记录返回 None。
/// （W3 连接 / E4 SFTP / 2.3 网关隧道的顶层导出分别在 ssh.rs / tunnel.rs 内以
///  #[uniffi::export] 标注，Kotlin 侧名：sshConnect / sftpLs / sftpDownload / sftpUpload /
///  sftpMkdir / sftpRename / sftpRemove / sftpStat / sftpDownloadDir / sshConnectViaGateway。）
#[uniffi::export]
pub fn ssh_last_host_fingerprint() -> Option<String> {
    last_host_fingerprint()
}

// ===========================================================================
// E5：knockFire / keyGenerate / webdavPush / webdavPull
// （移植 crates/easyssh-ohos 同名入口，napi Error → SshError；错误文本保留
//  KNOCK_INVALID:/KNOCK_TIMEOUT:/KEYGEN|/WEBDAV_ARG|/WEBDAV_NET|/WEBDAV_IO|/ESSHBAK|
//  前缀供 Kotlin UI 分类提示。libfko 由 build.rs 静态编入本 cdylib。）
// ===========================================================================

/// SPA 单包授权 / knockd 序列敲门（ToolsScreen KnockScreen 一键敲门）。
/// 成功返回 JSON {ok,kind,host,sshPort,reachable,elapsedMs,windowSec}；
/// 失败 Err(KNOCK_INVALID:/KNOCK_TIMEOUT: 前缀文本)。
#[uniffi::export(async_runtime = "tokio")]
pub async fn knock_fire(cfg_json: String) -> Result<String, SshError> {
    knock::knock_fire(cfg_json).await.map_err(|e| SshError::Ssh { msg: e })
}

/// 生成 OpenSSH 可用密钥对（ed25519/rsa + PKCS#8 加密 PEM）。
/// 返回 JSON {algo,bits,encrypted,privateKeyPem,pubLine,fingerprint}。
#[uniffi::export(async_runtime = "tokio")]
pub async fn key_generate(
    algo: Option<String>,
    bits: Option<u32>,
    passphrase: Option<String>,
) -> Result<String, SshError> {
    keygen::key_generate(algo, bits, passphrase)
        .await
        .map_err(|e| SshError::Ssh { msg: e })
}

/// 配置打包 + WebDAV PUT（.esshbak 信封，与桌面版逐字节互通）。
/// 返回 JSON {ok,bytes,filename,urlRedacted}。
#[uniffi::export(async_runtime = "tokio")]
pub async fn webdav_push(cfg_json: String) -> Result<String, SshError> {
    webdav::webdav_push(cfg_json).await.map_err(|e| SshError::Ssh { msg: e })
}

/// WebDAV GET + 信封解密（.esshbak），返回 payload JSON 字符串。
#[uniffi::export(async_runtime = "tokio")]
pub async fn webdav_pull(cfg_json: String) -> Result<String, SshError> {
    webdav::webdav_pull(cfg_json).await.map_err(|e| SshError::Ssh { msg: e })
}

// ===========================================================================
// F-OTA：安卓自建 OTA（清单验签 + APK 下载校验）
// 参考桌面链路 src-tauri/src/updater.rs + easyssh-core/src/ota_sign.rs；安卓侧字段集
// 与公钥独立，规范化协议见 src/ota_canon.rs。错误文本保留前缀
// OTA_ARG/OTA_PUBKEY/OTA_NET/OTA_FORMAT/OTA_SIG/OTA_HASH/OTA_IO，供 Kotlin 分类提示。
// ===========================================================================

/// 检查更新（AboutScreen「检查更新」）：拉取 `manifestUrl` 指向的清单并做 Ed25519 验签，
/// **验签通过后**再做版本单调校验（清单版本必须严格高于 `currentVersionCode`/`currentVersion`）。
/// 返回 JSON {ok,version,versionCode,apkUrl,sha256,notes,releaseDate,signatureVerified,
/// pubkeyFingerprint,fetchedAt,currentVersion,currentVersionCode,versionIncreasing}。
/// 版本不增 → `OTA_VERSION|更新包版本不高于当前版本，已拒绝`（旧清单回放防线）。
///
/// `current_version` / `current_version_code`：Kotlin 传 `BuildConfig.VERSION_NAME` /
/// `BuildConfig.VERSION_CODE`（见 `SshBridge.otaCheck`）；Rust 侧不硬编码版本号。
///
/// ⚠ 改了本导出函数的**签名**后，必须跑 `android/build-rust.ps1` 重新生成 Kotlin 绑定
/// （`android/app/src/main/java/uniffi/easyssh_android/easyssh_android.kt`），
/// 否则 Kotlin 侧参数不匹配，且 uniffi 契约校验和会与 so 不一致（运行期 InternalException）。
#[uniffi::export(async_runtime = "tokio")]
pub async fn ota_check(
    manifest_url: String,
    current_version: String,
    current_version_code: i64,
) -> Result<String, SshError> {
    ota::check(manifest_url, current_version, current_version_code)
        .await
        .map_err(|e| SshError::Ssh { msg: e })
}

/// 下载 APK 到 `dest_dir` 并做 SHA-256 校验，返回本地绝对路径。
/// `on_progress`：下载进度回调（received/total 字节；不需要进度时传空实现）。
#[uniffi::export(async_runtime = "tokio")]
pub async fn ota_download(
    apk_url: String,
    sha256: String,
    dest_dir: String,
    on_progress: Box<dyn OtaProgressCallback>,
) -> Result<String, SshError> {
    ota::download_to(apk_url, sha256, dest_dir, on_progress)
        .await
        .map_err(|e| SshError::Ssh { msg: e })
}

/// 统一 mobile 清单检查（`easymobile-ota-v1` + 分离 `.sig` 原始字节验签）。
///
/// 参数：`manifest_url`、当前版本名/versionCode、`install_id`（仅用于灰度分桶，不回传）、
/// `channel`（`stable`/`beta`）、`supported_abis_csv`（按偏好顺序逗号分隔）、设备 `min_sdk`。
/// 成功返回 JSON（`updateAvailable:true` 或 `updateAvailable:false` / `rolloutExcluded:true`）；
/// 错误前缀：`OTA_ARG` / `OTA_PUBKEY` / `OTA_NET` / `OTA_FORMAT` / `OTA_SIG` / `OTA_VERSION`。
/// 同版/旧版与灰度排除均为成功返回，不抛 `OTA_VERSION`。
#[uniffi::export(async_runtime = "tokio")]
pub async fn ota_check_mobile(
    manifest_url: String,
    current_version: String,
    current_version_code: i64,
    install_id: String,
    channel: String,
    supported_abis_csv: String,
    min_sdk: u32,
) -> Result<String, SshError> {
    ota::check_mobile(
        manifest_url,
        current_version,
        current_version_code,
        install_id,
        channel,
        supported_abis_csv,
        min_sdk,
    )
    .await
    .map_err(|e| SshError::Ssh { msg: e })
}

/// 统一 mobile 下载：在旧 `ota_download` 流程上强制校验清单 `size`
/// （Content-Length / 实际字节数 / 最终文件长度必须等于 `size`；不匹配删除临时与最终文件并返回 `OTA_HASH|`）。
#[uniffi::export(async_runtime = "tokio")]
pub async fn ota_download_mobile(
    apk_url: String,
    sha256: String,
    size: i64,
    dest_dir: String,
    on_progress: Box<dyn OtaProgressCallback>,
) -> Result<String, SshError> {
    ota::download_to_with_size(apk_url, sha256, size, dest_dir, on_progress)
        .await
        .map_err(|e| SshError::Ssh { msg: e })
}
