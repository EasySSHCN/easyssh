//! EasySSH HarmonyOS (H2) 原生桥 POC
//! 产物: libeasyssh_napi.so  (aarch64-unknown-linux-ohos 真机 / x86_64-unknown-linux-ohos 模拟器)
//! ArkTS: import bridge from 'libeasyssh_napi.so'

use std::io::Read;
use std::net::{TcpStream, ToSocketAddrs};
use std::time::Duration;

use napi_derive_ohos::napi;
use russh::client;
use russh::Disconnect;

/// 2.3 网关模式：登录网关 + WSS 隧道 + 本地回环端口（loopback 隧道，ArkTS 零网络职责）
mod tunnel;

/// W2 私钥认证：PuTTY PPK v2/v3（未加密）→ russh KeyPair（桌面版 ppk.rs 逻辑复用）
mod ppk;

// E5 新增（移动端 NAPI 缺口补齐，桌面版对应文件见各模块头注释）：
mod logx;   // hilog 封装（ohos→hilog / host→eprintln!，统一错误出口）
mod fko_ffi; // libfko (fwknop 2.6.10) 最小 FFI（build.rs 静态编入 vendor-libfko）
mod spa;     // fwknop SPA 包构造（fwknopd 原生线格式）
mod knock;   // knockFire：knockd 序列敲门 + SPA 单包授权 + 可达性轮询
mod keygen;  // keyGenerate：ed25519/rsa 密钥对 → PKCS#8 PEM + 公钥行
mod webdav;  // webdavPush/webdavPull：.esshbak 信封 + WebDAV PUT/GET
mod masterpw; // C-02：主密码（Argon2id wrap:v3 同源）+ PIN 同源派生（与安卓逐函数同构）
mod ota;     // otaCheck/otaDownload：鸿蒙自建 OTA（清单 Ed25519 验签 + HAP 下载校验，
             // 清单格式与安卓 ad-ota 同构，见文件头规范化消息契约）

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const IO_TIMEOUT: Duration = Duration::from_secs(10);

/// POC-2 最小验证：返回构建/运行时信息。
/// 内部做一次 easyssh-core wrap/unwrap roundtrip，证明 core crate 已链入且在 OHOS 运行。
#[napi]
pub fn version() -> String {
    // easyssh-core 冒烟自检：DEK wrap/unwrap 往返
    let core_selftest = match run_core_selftest() {
        Ok(()) => "core=ok".to_string(),
        Err(e) => format!("core=FAIL:{e}"),
    };
    format!(
        "easyssh-ohos {} | russh 0.45 | napi-ohos | {}",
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

/// POC-3 主验证：TCP 连接 + 读 SSH-2.0 横幅（同步阻塞实现）。
/// 返回 "OK|SSH-2.0-xxx" 或 "ERR|原因"。
#[napi]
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
        match TcpStream::connect_timeout(&addr, CONNECT_TIMEOUT) {
            Ok(mut stream) => {
                let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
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

/// POC-3 加分项：完整 russh 客户端握手（版本交换 + KEX，不做认证），跑在 napi-ohos 内置
/// tokio runtime 上（tokio_rt feature），证明 russh 异步栈在 OHOS 上真实可用。
#[napi]
pub async fn ssh_handshake(host: String, port: u32) -> napi_ohos::Result<String> {
    let port16 = u16::try_from(port)
        .map_err(|_| napi_ohos::Error::from_reason("port out of range"))?;
    let config = std::sync::Arc::new(client::Config {
        inactivity_timeout: Some(Duration::from_secs(20)),
        ..client::Config::default()
    });
    // russh 0.45 无 connect 超时字段，外层用 tokio::time::timeout 兜底
    let handle = tokio::time::timeout(CONNECT_TIMEOUT, async {
        client::connect(config, (host.as_str(), port16), ProbeHandler).await
    })
    .await
    .map_err(|_| napi_ohos::Error::from_reason(format!("handshake: connect timeout after {CONNECT_TIMEOUT:?}")))?
    .map_err(|e| napi_ohos::Error::from_reason(format!("handshake: {e}")))?;
    handle
        .disconnect(Disconnect::ByApplication, "poc done", "en")
        .await
        .map_err(|e| napi_ohos::Error::from_reason(format!("disconnect: {e}")))?;
    Ok("HANDSHAKE_OK|version-exchange+kex completed".into())
}

struct ProbeHandler;

#[async_trait::async_trait]
impl client::Handler for ProbeHandler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        _server_public_key: &russh_keys::key::PublicKey,
    ) -> Result<bool, Self::Error> {
        // POC：接受任意主机密钥（生产实现需录入 known_hosts 并校验）
        Ok(true)
    }
}

// ============================================================================
// W3/W1：SshSession —— 最小可交互 SSH 终端数据面
// connect(password auth) → shell(pty+shell + TSFN onData) → write/resize/disconnect
//
// 线程模型（见 docs/H2-NATIVE-BRIDGE-DESIGN.md §3.3）：
// - russh/tokio 跑在 napi-ohos 内置 tokio_rt；
// - 下行（SSH → ArkTS）：reader task 聚合（16KB / 30ms）→ base64 字符串 →
//   ThreadsafeFunction 投递 ArkTS 主线程；
// - 上行（键盘 → SSH）：ArkTS write() → 无锁 mpsc → writer task → channel.data()。
// TSFN 消息协议（String）：
//   "d:<base64>"          终端输出字节（base64，字节无损）
//   "s:open"              pty+shell 已建立
//   "s:exit:<code>"       远端 exit status
//   "s:error:<原因>"       通道级错误
//   "s:closed:<原因>"      通道/连接关闭（reader task 退出前最后一条）
// ============================================================================

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine as _;
// napi-ohos 内置 tokio runtime 的 spawn：同步 napi fn（JS 主线程）里也能安全投递，
// std/tokio::spawn 在主线程没有 runtime 上下文会 panic（POC→H2 实测踩坑）。
use napi_ohos::bindgen_prelude::spawn as rt_spawn;
use napi_ohos::threadsafe_function::{ThreadsafeFunction, ThreadsafeFunctionCallMode};
use russh::client::{Handle, Msg};
use russh::{Channel, ChannelMsg};

const FLUSH_BYTES: usize = 16 * 1024;
const FLUSH_INTERVAL: Duration = Duration::from_millis(30);
const DEFAULT_COLS: u32 = 80;
const DEFAULT_ROWS: u32 = 24;

// W1 known_hosts：最近一次握手记录的服务器 host key 指纹（SHA256 base64 nopad，OpenSSH 口径）。
// 供 ArkTS 首次连接成功后采集并落 preferences（kh.<host:port>）。
static LAST_HOST_FP: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

/// 最近一次握手采集到的 host key 指纹（"SHA256:xxxx"），无记录返回 null。
#[napi]
pub fn ssh_last_host_fingerprint() -> Option<String> {
    LAST_HOST_FP
        .lock()
        .ok()
        .and_then(|slot| slot.clone())
        .map(|fp| format!("SHA256:{fp}"))
}

/// 把用户输入的指纹参数归一为裸 base64（去 "SHA256:" 前缀与空白）。
fn normalize_fingerprint(input: &str) -> Option<String> {
    let t = input.trim();
    if t.is_empty() {
        return None;
    }
    let bare = t.strip_prefix("SHA256:").unwrap_or(t);
    let bare = bare.trim();
    if bare.is_empty() {
        return None;
    }
    Some(bare.to_string())
}

struct SessionHandler {
    /// 用户指定/known_hosts 记录的期望指纹（裸 base64）。None=首次连接（信任并采集）。
    expected_fp: Option<String>,
    /// 本次握手实际记录的指纹槽位（connect 失败时供错误消息读取）。
    got_fp: Arc<std::sync::Mutex<Option<String>>>,
    /// 期望指纹存在且不符 = true（connect 报 UnknownKey 时据此分类 HOST_KEY_MISMATCH）。
    mismatched: Arc<AtomicBool>,
}

#[async_trait::async_trait]
impl client::Handler for SessionHandler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        server_public_key: &russh_keys::key::PublicKey,
    ) -> Result<bool, Self::Error> {
        // SHA256 指纹（OpenSSH `SHA256:xxxx` 口径，fingerprint() 返回裸 base64 nopad）
        let fp = server_public_key.fingerprint();
        if let Ok(mut slot) = LAST_HOST_FP.lock() {
            *slot = Some(fp.clone());
        }
        if let Ok(mut slot) = self.got_fp.lock() {
            *slot = Some(fp.clone());
        }
        match &self.expected_fp {
            Some(exp) if *exp == fp => Ok(true),
            Some(_exp) => {
                // 指纹不符：拒绝连接（russh 层将报 Error::UnknownKey）
                self.mismatched.store(true, Ordering::SeqCst);
                Ok(false)
            }
            // 首次连接：信任并采集（ArkTS 侧负责落 known_hosts preferences）
            None => Ok(true),
        }
    }
}

/// reader task 独占 Channel（wait() 需 &mut），控制面经命令队列由 reader
/// select! 消费，避免控制操作被空闲的 wait() 阻塞。
enum SessionCmd {
    Resize { cols: u32, rows: u32 },
    CloseChannel { reason: String },
}

struct SessionInner {
    // Handle 非 Clone；disconnect 任务里 take() 后显式 disconnect。
    handle: Arc<tokio::sync::Mutex<Option<Handle<SessionHandler>>>>,
    // Channel 唯一实例；shell() 的 reader task take() 后独占。
    channel_slot: Arc<tokio::sync::Mutex<Option<Channel<Msg>>>>,
    // 键盘输入队列：ArkTS write() 同步入队，writer task 出队写 channel。
    tx: tokio::sync::mpsc::UnboundedSender<Vec<u8>>,
    // 控制命令队列（resize / close）；接收端存槽位，shell 启动时被 reader 取走。
    cmd_tx: tokio::sync::mpsc::UnboundedSender<SessionCmd>,
    cmd_rx_slot: Arc<tokio::sync::Mutex<Option<tokio::sync::mpsc::UnboundedReceiver<SessionCmd>>>>,
    closed: AtomicBool,
    shell_started: AtomicBool,
}

fn tsfn_send(tsfn: &ThreadsafeFunction<String>, msg: String) {
    // CalleeHandled 模式：JS 回调收到 (null, msg)
    let _ = tsfn.call(Ok(msg), ThreadsafeFunctionCallMode::NonBlocking);
}

/// 把聚合缓冲以 base64 经 TSFN 发出并清空。
fn flush_buf(buf: &mut Vec<u8>, tsfn: &ThreadsafeFunction<String>) {
    if buf.is_empty() {
        return;
    }
    let encoded = B64.encode(&buf[..]);
    buf.clear();
    tsfn_send(tsfn, format!("d:{encoded}"));
}

/// W3 主入口：host key 指纹校验（known_hosts）+ 口令/私钥/PPK 认证 + 打开会话通道。
/// - hostFingerprint：可选 "SHA256:xxxx"（OpenSSH 口径）；留空=首次连接采集并信任，
///   指纹可用 sshLastHostFingerprint() 读取（ArkTS 落 preferences 后续连接传入复验）。
/// - privateKeyText：可选私钥文本——OpenSSH PEM（ed25519/rsa，passphrase 可选）
///   或 PuTTY PPK v2/v3 文本（自动识别）；非空则走公钥认证（口令仅作回退不再使用）。
/// 返回 SshSession；随后调用 shell(cols, rows, onData) 建立交互终端。
/// 错误分类前缀：HOST_KEY_MISMATCH / AUTH_PUBLICKEY_REJECTED / KEY_DECODE / auth: / connect:。
#[napi]
pub async fn ssh_connect(
    host: String,
    port: Option<u32>,
    username: String,
    password: String,
    timeout_ms: Option<u32>,
    host_fingerprint: Option<String>,
    private_key_text: Option<String>,
    key_passphrase: Option<String>,
) -> napi_ohos::Result<SshSession> {
    let port = port.unwrap_or(22);
    let port16 = u16::try_from(port)
        .map_err(|_| napi_ohos::Error::from_reason("port out of range"))?;
    let timeout = Duration::from_millis(timeout_ms.unwrap_or(15000) as u64);
    let expected_fp = host_fingerprint
        .as_deref()
        .and_then(normalize_fingerprint);

    let config = Arc::new(client::Config {
        inactivity_timeout: None, // 交互式 shell 可能长时间静默
        keepalive_interval: Some(Duration::from_secs(15)),
        keepalive_max: 3,
        ..client::Config::default()
    });

    let got_fp: Arc<std::sync::Mutex<Option<String>>> = Arc::new(std::sync::Mutex::new(None));
    let mismatched = Arc::new(AtomicBool::new(false));
    let handler = SessionHandler {
        expected_fp: expected_fp.clone(),
        got_fp: Arc::clone(&got_fp),
        mismatched: Arc::clone(&mismatched),
    };

    // russh 0.45 无 connect 超时，tokio::time::timeout 外层兜底（POC 结论）
    let mut handle: Handle<SessionHandler> =
        tokio::time::timeout(timeout, async {
            client::connect(config, (host.as_str(), port16), handler).await
        })
        .await
        .map_err(|_| {
            napi_ohos::Error::from_reason(format!(
                "connect: timeout after {} ms to {host}:{port16}",
                timeout.as_millis()
            ))
        })?
        .map_err(|e| {
            // known_hosts 校验：指纹不符 → HOST_KEY_MISMATCH 分类（ArkTS 红字 MITM 警示）
            if matches!(e, russh::Error::UnknownKey) && mismatched.load(Ordering::SeqCst) {
                let got = got_fp
                    .lock()
                    .ok()
                    .and_then(|s| s.clone())
                    .unwrap_or_else(|| "unknown".to_string());
                let exp = expected_fp.unwrap_or_default();
                return napi_ohos::Error::from_reason(format!(
                    "HOST_KEY_MISMATCH|主机指纹不符（疑似中间人/主机变更）: 期望 SHA256:{exp} 实际 SHA256:{got}"
                ));
            }
            napi_ohos::Error::from_reason(format!("connect: {e}"))
        })?;

    // W2 认证：私钥文本非空 → 公钥认证（OpenSSH PEM / PPK 自动识别）；否则口令认证。
    let key_text = private_key_text
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let authed = if let Some(kt) = key_text {
        let pass = key_passphrase
            .as_deref()
            .filter(|p| !p.is_empty())
            .map(str::to_string);
        let kp = if ppk::looks_like_ppk(&kt) {
            // 加密 PPK（v2/v3 aes256-cbc）：keyPassphrase 作为解密口令传入
            ppk::parse_to_keypair(&kt, pass.as_deref())
        } else {
            russh_keys::decode_secret_key(&kt, pass.as_deref())
                .map_err(|e| format!("KEY_DECODE|私钥解析失败: {e}"))
        }
        .map_err(napi_ohos::Error::from_reason)?;
        let ok = tokio::time::timeout(
            timeout,
            handle.authenticate_publickey(username.clone(), Arc::new(kp)),
        )
        .await
        .map_err(|_| {
            napi_ohos::Error::from_reason(format!(
                "auth: publickey timeout after {} ms (user '{username}')",
                timeout.as_millis()
            ))
        })?
        .map_err(|e| napi_ohos::Error::from_reason(format!("auth: publickey: {e}")))?;
        if !ok {
            return Err(napi_ohos::Error::from_reason(format!(
                "AUTH_PUBLICKEY_REJECTED|服务器拒绝了私钥认证（user '{username}'）"
            )));
        }
        true
    } else {
        tokio::time::timeout(timeout, handle.authenticate_password(username.clone(), password.clone()))
            .await
            .map_err(|_| {
                napi_ohos::Error::from_reason(format!(
                    "auth: timeout after {} ms (user '{username}')",
                    timeout.as_millis()
                ))
            })?
            .map_err(|e| napi_ohos::Error::from_reason(format!("auth: {e}")))?
    };
    if !authed {
        return Err(napi_ohos::Error::from_reason(format!(
            "auth: authentication failed for user '{username}'"
        )));
    }

    let channel = handle
        .channel_open_session()
        .await
        .map_err(|e| napi_ohos::Error::from_reason(format!("channel_open_session: {e}")))?;

    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<Vec<u8>>();
    // 上行 writer task：键盘字节 → 独立 ChannelTx（make_writer，内部处理流控窗口）。
    let mut writer = channel.make_writer();
    rt_spawn(async move {
        use tokio::io::AsyncWriteExt;
        while let Some(bytes) = rx.recv().await {
            if writer.write_all(&bytes).await.is_err() {
                break;
            }
        }
        let _ = writer.shutdown().await;
    });

    let (cmd_tx, cmd_rx) = tokio::sync::mpsc::unbounded_channel::<SessionCmd>();

    Ok(SshSession {
        inner: Arc::new(SessionInner {
            handle: Arc::new(tokio::sync::Mutex::new(Some(handle))),
            channel_slot: Arc::new(tokio::sync::Mutex::new(Some(channel))),
            tx,
            cmd_tx,
            cmd_rx_slot: Arc::new(tokio::sync::Mutex::new(Some(cmd_rx))),
            closed: AtomicBool::new(false),
            shell_started: AtomicBool::new(false),
        }),
    })
}

#[napi]
pub struct SshSession {
    inner: Arc<SessionInner>,
}

#[napi]
impl SshSession {
    /// W3：request_pty + request_shell，随后在 tokio 上启动 reader task
    /// （独占 Channel，select! 同时消费输出与控制命令），把通道输出聚合后经
    /// TSFN 回调 ArkTS（onData）。同步方法；建立结果经 "s:open"/"s:error" 上报。
    #[napi]
    pub fn shell(
        &self,
        cols: Option<u32>,
        rows: Option<u32>,
        on_data: Arc<ThreadsafeFunction<String>>,
    ) -> napi_ohos::Result<()> {
        if self.inner.shell_started.swap(true, Ordering::SeqCst) {
            return Err(napi_ohos::Error::from_reason("shell: already started"));
        }
        if self.inner.closed.load(Ordering::SeqCst) {
            return Err(napi_ohos::Error::from_reason("shell: session closed"));
        }
        let cols = cols.unwrap_or(DEFAULT_COLS);
        let rows = rows.unwrap_or(DEFAULT_ROWS);
        let channel_slot = Arc::clone(&self.inner.channel_slot);
        let cmd_rx_slot = Arc::clone(&self.inner.cmd_rx_slot);

        rt_spawn(async move {
            // 独占 Channel 与命令队列
            let mut channel = {
                let mut slot = channel_slot.lock().await;
                match slot.take() {
                    Some(c) => c,
                    None => {
                        tsfn_send(&on_data, "s:error:shell: channel unavailable".into());
                        return;
                    }
                }
            };
            let mut cmd_rx = {
                let mut slot = cmd_rx_slot.lock().await;
                match slot.take() {
                    Some(r) => r,
                    None => {
                        tsfn_send(&on_data, "s:error:shell: cmd queue unavailable".into());
                        return;
                    }
                }
            };

            // want_reply=true：Success/Failure 经 reader 循环观察
            if let Err(e) = channel
                .request_pty(true, "xterm-256color", cols, rows, 0, 0, &[])
                .await
            {
                tsfn_send(&on_data, format!("s:error:request_pty: {e}"));
                return;
            }
            if let Err(e) = channel.request_shell(true).await {
                tsfn_send(&on_data, format!("s:error:request_shell: {e}"));
                return;
            }

            let mut buf: Vec<u8> = Vec::with_capacity(FLUSH_BYTES);
            let mut flush_deadline: Option<tokio::time::Instant> = None;
            let mut closed_sent = false;
            let mut opened_sent = false;
            loop {
                let wait_fut = channel.wait();
                let event = if let Some(dl) = flush_deadline {
                    tokio::select! {
                        m = wait_fut => SessionEvent::Msg(m),
                        cmd = cmd_rx.recv() => SessionEvent::Cmd(cmd),
                        _ = tokio::time::sleep_until(dl) => {
                            flush_buf(&mut buf, &on_data);
                            flush_deadline = None;
                            continue;
                        }
                    }
                } else {
                    tokio::select! {
                        m = wait_fut => SessionEvent::Msg(m),
                        cmd = cmd_rx.recv() => SessionEvent::Cmd(cmd),
                    }
                };

                match event {
                    SessionEvent::Cmd(Some(SessionCmd::Resize { cols, rows })) => {
                        let _ = channel.window_change(cols, rows, 0, 0).await;
                    }
                    SessionEvent::Cmd(Some(SessionCmd::CloseChannel { reason })) => {
                        flush_buf(&mut buf, &on_data);
                        if !closed_sent {
                            closed_sent = true;
                            tsfn_send(&on_data, format!("s:closed:{reason}"));
                        }
                        break;
                    }
                    SessionEvent::Cmd(None) => {
                        // 命令队列关闭（不应发生），按关闭处理
                        flush_buf(&mut buf, &on_data);
                        if !closed_sent {
                            closed_sent = true;
                            tsfn_send(&on_data, "s:closed:cmd queue closed".into());
                        }
                        break;
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Data { data }))
                    | SessionEvent::Msg(Some(ChannelMsg::ExtendedData { data, .. })) => {
                        buf.extend_from_slice(&data);
                        if buf.len() >= FLUSH_BYTES {
                            flush_buf(&mut buf, &on_data);
                            flush_deadline = None;
                        } else if flush_deadline.is_none() {
                            flush_deadline = Some(tokio::time::Instant::now() + FLUSH_INTERVAL);
                        }
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Success)) => {
                        // pty 与 shell 请求各回一个 Success，只上报一次
                        if !opened_sent {
                            opened_sent = true;
                            tsfn_send(&on_data, "s:open".into());
                        }
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Failure)) => {
                        tsfn_send(
                            &on_data,
                            "s:error:server rejected pty/shell request".into(),
                        );
                    }
                    SessionEvent::Msg(Some(ChannelMsg::ExitStatus { exit_status })) => {
                        tsfn_send(&on_data, format!("s:exit:{exit_status}"));
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Eof)) => {
                        flush_buf(&mut buf, &on_data);
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Close)) | SessionEvent::Msg(None) => {
                        flush_buf(&mut buf, &on_data);
                        if !closed_sent {
                            closed_sent = true;
                            tsfn_send(&on_data, "s:closed:channel closed".into());
                        }
                        break;
                    }
                    SessionEvent::Msg(Some(_)) => {}
                }
            }
        });
        Ok(())
    }

    /// W3：键盘输入上行（UTF-8 文本 → 字节入队 → writer task → SSH channel）。
    /// 同步、无锁（mpsc unbounded）。
    #[napi]
    pub fn write(&self, data: String) -> napi_ohos::Result<()> {
        let _ = self.inner.tx.send(data.into_bytes());
        Ok(())
    }

    /// W3：window-change（经命令队列由 reader 执行；shell 未启动前暂存）。
    #[napi]
    pub fn resize(&self, cols: u32, rows: u32) -> napi_ohos::Result<()> {
        if self.inner.closed.load(Ordering::SeqCst) {
            return Ok(());
        }
        let _ = self
            .inner
            .cmd_tx
            .send(SessionCmd::Resize { cols, rows });
        Ok(())
    }

    /// W4（最小版）：请求 reader 关闭通道，并断开 SSH 连接；reader 收到
    /// Close/None 后回调 "s:closed"。重复调用幂等。
    #[napi]
    pub fn disconnect(&self, reason: Option<String>) -> napi_ohos::Result<()> {
        if self.inner.closed.swap(true, Ordering::SeqCst) {
            return Ok(());
        }
        let why = reason.unwrap_or_else(|| "user disconnect".to_string());
        // 通知 reader 关闭通道（若已启动）
        let _ = self
            .inner
            .cmd_tx
            .send(SessionCmd::CloseChannel { reason: why.clone() });
        // 断开整条连接（handle.take + disconnect），reader 的 wait() 会因
        // 连接断开返回 None 兜底。
        let handle_slot = Arc::clone(&self.inner.handle);
        rt_spawn(async move {
            let mut slot = handle_slot.lock().await;
            if let Some(h) = slot.take() {
                let _ = h.disconnect(Disconnect::ByApplication, &why, "en").await;
            }
        });
        Ok(())
    }
}

/// reader 循环的统一事件（通道消息或控制命令），供 select! 分支归类。
enum SessionEvent {
    Msg(Option<ChannelMsg>),
    Cmd(Option<SessionCmd>),
}

// ============================================================================
// E4 SFTP：复用会话 Handle 开独立通道 + request_subsystem("sftp") +
// russh-sftp 2.x SftpSession（桌面版 src-tauri/src/sftp.rs 同栈同用法）。
// - sftpLs(path)：列目录 → JSON 数组字符串 [{name,isDir,size,mtime}]（目录优先+按名排序）
// - sftpDownload(remote, local, maxBytes)：远端文件流式读出 → std::fs::write 落地
//   ArkTS filesDir（验收经 hdc file recv 拉回比对），返回写入字节数
// 线程模型：async napi 方法跑 napi-ohos 内置 tokio_rt；handle 锁跨 await 持有
// （tokio Mutex guard Send），SFTP 进行中 disconnect 会等待锁——操作有界（timeout）。
// ============================================================================

use russh_sftp::client::SftpSession;

const SFTP_STAGE_TIMEOUT: Duration = Duration::from_secs(15);
const SFTP_IO_TIMEOUT: Duration = Duration::from_secs(30);
const SFTP_READ_CHUNK: usize = 64 * 1024;
const SFTP_DEFAULT_MAX: u64 = 16 * 1024 * 1024; // 16MB 上限（旧「全缓冲」单发 API 的内存安全基线）

// ---------------------------------------------------------------------------
// C-01：大文件流式传输 + 断点续传 + 进度(TSFN) + 取消
// 方案 M2 验收要求「100MB 断点续传」；旧 API 全缓冲 + 16MB 硬上限不满足。
// 本通道：64KB 分块读写、`.part` 半成品、seek 续传、进度 TSFN（"p:<transferred>:<total>"）、
// sftp_transfer_cancel 置位旗标后下个 chunk 退出并保留 .part 供续传。
// ---------------------------------------------------------------------------

/// 流式传输单文件上限（8 GiB）：流式读写不整文件缓冲，仅作防御性上限。
pub const SFTP_MAX_FILE_BYTES: u64 = 8 * 1024 * 1024 * 1024;
/// 下载半成品后缀（存在即为可续传状态）
const SFTP_PART_SUFFIX: &str = ".part";
/// 进度回调最小字节间隔：512KB 一报，避免 TSFN 投递过密拖慢传输
const SFTP_PROGRESS_STEP: u64 = 512 * 1024;
/// 取消时返回的错误前缀（ArkTS 侧据此判定「用户暂停」而非失败）
const TRANSFER_CANCELED: &str = "TRANSFER_CANCELED";

/// 进度闭包（本 crate 内部类型；顶层 `#[napi]` 入口把它适配成 TSFN 投递）。
type ProgressSink<'a> = &'a (dyn Fn(u64, u64) + Send + Sync);

/// 取消旗标注册表（transferId → flag）。
fn cancel_registry(
) -> &'static std::sync::Mutex<std::collections::HashMap<String, Arc<std::sync::atomic::AtomicBool>>>
{
    static REG: std::sync::OnceLock<
        std::sync::Mutex<std::collections::HashMap<String, Arc<std::sync::atomic::AtomicBool>>>,
    > = std::sync::OnceLock::new();
    REG.get_or_init(|| std::sync::Mutex::new(std::collections::HashMap::new()))
}

/// 取消旗标守卫：Drop 自动摘除注册表项（任何返回路径都不泄漏）。
struct CancelGuard {
    id: String,
    flag: Arc<std::sync::atomic::AtomicBool>,
}

impl Drop for CancelGuard {
    fn drop(&mut self) {
        if let Ok(mut m) = cancel_registry().lock() {
            m.remove(&self.id);
        }
    }
}

fn register_cancel(id: &str) -> CancelGuard {
    let flag = Arc::new(std::sync::atomic::AtomicBool::new(false));
    if let Ok(mut m) = cancel_registry().lock() {
        m.insert(id.to_string(), Arc::clone(&flag));
    }
    CancelGuard {
        id: id.to_string(),
        flag,
    }
}

/// C-01：传输结果 → JSON（ArkTS 侧直接 JSON.parse）
fn json_outcome(bytes: u64, total: u64, resumed_from: u64, path: &str) -> String {
    format!(
        "{{\"bytes\":{bytes},\"total\":{total},\"resumedFrom\":{resumed_from},\"path\":{}}}",
        serde_json::to_string(path).unwrap_or_else(|_| "\"\"".into())
    )
}
/// C-01（ArkTS: sftpTransferCancel(transferId)）：置位取消旗标。
/// 下载保留 `.part`、上传保留远端已写部分，二者均可续传。
#[napi]
pub fn sftp_transfer_cancel(transfer_id: String) -> bool {
    if let Ok(m) = cancel_registry().lock() {
        if let Some(f) = m.get(&transfer_id) {
            f.store(true, std::sync::atomic::Ordering::SeqCst);
            return true;
        }
    }
    false
}

impl SshSession {
    /// 为本会话打开独立 SFTP 子系统通道（handle 锁内完成开通道三步）。
    /// 注意：napi_derive_ohos 1.x 不注册类上的 async 方法（实测 "is not callable"），
    /// 故 SFTP 入口用下方顶层 #[napi] async fn 包装，session 作为 class 引用参数传入。
    async fn open_sftp_channel(&self) -> napi_ohos::Result<SftpSession> {
        let handle_slot = Arc::clone(&self.inner.handle);
        let mut slot = handle_slot.lock().await;
        let h = slot
            .as_mut()
            .ok_or_else(|| napi_ohos::Error::from_reason("sftp: session closed"))?;
        let chan = tokio::time::timeout(SFTP_STAGE_TIMEOUT, h.channel_open_session())
            .await
            .map_err(|_| napi_ohos::Error::from_reason("sftp: channel_open_session timeout"))?
            .map_err(|e| napi_ohos::Error::from_reason(format!("sftp: channel_open_session: {e}")))?;
        tokio::time::timeout(SFTP_STAGE_TIMEOUT, chan.request_subsystem(true, "sftp"))
            .await
            .map_err(|_| napi_ohos::Error::from_reason("sftp: request_subsystem timeout"))?
            .map_err(|e| napi_ohos::Error::from_reason(format!("sftp: request_subsystem: {e}")))?;
        let sftp = tokio::time::timeout(SFTP_STAGE_TIMEOUT, SftpSession::new(chan.into_stream()))
            .await
            .map_err(|_| napi_ohos::Error::from_reason("sftp: init timeout"))?
            .map_err(|e| napi_ohos::Error::from_reason(format!("sftp: init: {e}")))?;
        Ok(sftp)
    }

    /// E4：列远端目录。返回 JSON 数组文本 [{name,isDir,size,mtime}]（目录优先，同名按字典序）。
    pub async fn sftp_ls(&self, remote_path: String) -> napi_ohos::Result<String> {
        let sftp = self.open_sftp_channel().await?;
        let entries = tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.read_dir(&remote_path))
            .await
            .map_err(|_| napi_ohos::Error::from_reason(format!("sftp: read_dir {remote_path} timeout")))?;
        let entries = match entries {
            Ok(v) => v,
            Err(e) => {
                return Err(napi_ohos::Error::from_reason(format!(
                    "sftp: read_dir {remote_path}: {e}"
                )));
            }
        };
        let mut items: Vec<serde_json::Value> = Vec::new();
        for e in entries {
            let name = e.file_name();
            if name == "." || name == ".." {
                continue;
            }
            let md = e.metadata();
            items.push(serde_json::json!({
                "name": name,
                "isDir": md.is_dir(),
                "size": md.size.unwrap_or(0),
                "mtime": md.mtime.unwrap_or(0),
            }));
        }
        items.sort_by(|a, b| {
            let da = a["isDir"].as_bool().unwrap_or(false);
            let db = b["isDir"].as_bool().unwrap_or(false);
            db.cmp(&da).then_with(|| {
                a["name"]
                    .as_str()
                    .unwrap_or("")
                    .cmp(b["name"].as_str().unwrap_or(""))
            })
        });
        Ok(serde_json::to_string(&items).unwrap_or_else(|_| "[]".to_string()))
    }

    /// E4：下载远端文件到本地路径（流式读出，maxBytes 上限防内存失控，默认 16MB）。
    /// 返回写入字节数。localPath 用 ArkTS 侧 context.filesDir 下的绝对路径。
    pub async fn sftp_download(
        &self,
        remote_path: String,
        local_path: String,
        max_bytes: Option<f64>,
    ) -> napi_ohos::Result<f64> {
        let limit = max_bytes
            .map(|v| if v < 1.0 { 1.0 } else { v })
            .map(|v| v as u64)
            .unwrap_or(SFTP_DEFAULT_MAX);
        let sftp = self.open_sftp_channel().await?;
        let mut file = tokio::time::timeout(SFTP_STAGE_TIMEOUT, sftp.open(&remote_path))
            .await
            .map_err(|_| napi_ohos::Error::from_reason(format!("sftp: open {remote_path} timeout")))?
            .map_err(|e| napi_ohos::Error::from_reason(format!("sftp: open {remote_path}: {e}")))?;
        use tokio::io::AsyncReadExt;
        let mut buf: Vec<u8> = Vec::new();
        let mut chunk = vec![0u8; SFTP_READ_CHUNK];
        loop {
            let n = tokio::time::timeout(SFTP_IO_TIMEOUT, file.read(&mut chunk))
                .await
                .map_err(|_| napi_ohos::Error::from_reason(format!("sftp: read {remote_path} timeout")))?
                .map_err(|e| napi_ohos::Error::from_reason(format!("sftp: read: {e}")))?;
            if n == 0 {
                break;
            }
            if buf.len() as u64 + n as u64 > limit {
                return Err(napi_ohos::Error::from_reason(format!(
                    "sftp: {remote_path} 超过大小上限 {} 字节",
                    limit
                )));
            }
            buf.extend_from_slice(&chunk[..n]);
        }
        std::fs::write(&local_path, &buf).map_err(|e| {
            napi_ohos::Error::from_reason(format!("sftp: 写本地 {} 失败: {e}", local_path))
        })?;
        Ok(buf.len() as f64)
    }
    /// E4：上传本地文件到远端路径（对称 sftp_download：本地读出 → 流式写入，
    /// maxBytes 上限默认 16MB，读前先查文件大小防止内存失控）。返回上传字节数。
    /// localPath 用 ArkTS 侧 context.filesDir 下的绝对路径。
    pub async fn sftp_upload(
        &self,
        remote_path: String,
        local_path: String,
        max_bytes: Option<f64>,
    ) -> napi_ohos::Result<f64> {
        let limit = max_bytes
            .map(|v| if v < 1.0 { 1.0 } else { v })
            .map(|v| v as u64)
            .unwrap_or(SFTP_DEFAULT_MAX);
        let md = std::fs::metadata(&local_path).map_err(|e| {
            napi_ohos::Error::from_reason(format!("sftp: 读本地 {} 失败: {e}", local_path))
        })?;
        if md.is_dir() {
            return Err(napi_ohos::Error::from_reason(format!(
                "sftp: 本地 {local_path} 是目录（仅支持单文件上传）"
            )));
        }
        if md.len() > limit {
            return Err(napi_ohos::Error::from_reason(format!(
                "sftp: {local_path} 大小 {}B 超过上传上限 {} 字节",
                md.len(),
                limit
            )));
        }
        let data = std::fs::read(&local_path).map_err(|e| {
            napi_ohos::Error::from_reason(format!("sftp: 读本地 {} 失败: {e}", local_path))
        })?;
        let sftp = self.open_sftp_channel().await?;
        use russh_sftp::protocol::OpenFlags;
        let mut file = tokio::time::timeout(
            SFTP_STAGE_TIMEOUT,
            sftp.open_with_flags(
                &remote_path,
                OpenFlags::CREATE | OpenFlags::WRITE | OpenFlags::TRUNCATE,
            ),
        )
        .await
        .map_err(|_| napi_ohos::Error::from_reason(format!("sftp: open {remote_path} timeout")))?
        .map_err(|e| napi_ohos::Error::from_reason(format!("sftp: open {remote_path}: {e}")))?;
        use tokio::io::AsyncWriteExt;
        // 64KB 分块写入（对齐下载读取块长，避免单包超大）
        for chunk in data.chunks(SFTP_READ_CHUNK) {
            tokio::time::timeout(SFTP_IO_TIMEOUT, file.write_all(chunk))
                .await
                .map_err(|_| napi_ohos::Error::from_reason(format!("sftp: write {remote_path} timeout")))?
                .map_err(|e| napi_ohos::Error::from_reason(format!("sftp: write: {e}")))?;
        }
        tokio::time::timeout(SFTP_IO_TIMEOUT, file.flush())
            .await
            .map_err(|_| napi_ohos::Error::from_reason(format!("sftp: flush {remote_path} timeout")))?
            .map_err(|e| napi_ohos::Error::from_reason(format!("sftp: flush: {e}")))?;
        Ok(data.len() as f64)
    }

    // ------------------------------------------------------------------
    // E5 SFTP 补齐：mkdir/rename/remove/stat/download_dir
    // （移植桌面版 src-tauri/src/sftp.rs 同名逻辑；与上面 ls/download/upload
    //  同一模型：每次操作 open_sftp_channel()，SFTP 协议调用全部 SFTP_*_TIMEOUT
    //  超时包裹。内部返回 Result<_, String>，顶层 #[napi] 入口统一 logx::napi_err
    //  记 hilog 并转 napi Error——错误文本即 ArkTS toast 内容，hilog 同步可查。）
    // ------------------------------------------------------------------

    // ------------------------------------------------------------------
    // C-01：流式下载/上传（可续传 + 进度 + 取消）
    // ------------------------------------------------------------------

    /// 远端文件大小；stat 失败返回 None（大小未知不阻断传输，进度退化为不确定）。
    async fn remote_size(sftp: &SftpSession, path: &str) -> Option<u64> {
        match tokio::time::timeout(SFTP_STAGE_TIMEOUT, sftp.metadata(path)).await {
            Ok(Ok(md)) => md.size,
            _ => None,
        }
    }

    /// 流式下载到 `<local>.part`，完成后原子改名落 `local`。
    /// `resume=true` 时按 `.part` 现有长度 seek 续传；返回 JSON
    /// `{bytes,total,resumedFrom,path}`。
    pub async fn sftp_download_resumable(
        &self,
        transfer_id: String,
        remote_path: String,
        local_path: String,
        max_bytes: Option<u64>,
        resume: bool,
        progress: ProgressSink<'_>,
    ) -> Result<String, String> {
        use easyssh_mobile_core::sftp_xfer::{self, XferOpts};
        let limit = max_bytes
            .filter(|v| *v >= 1)
            .unwrap_or(sftp_xfer::MAX_FILE_BYTES);
        let part = format!("{local_path}{}", sftp_xfer::PART_SUFFIX);
        let guard = register_cancel(&transfer_id);
        let sftp = self.open_sftp_channel().await.map_err(|e| e.to_string())?;
        let total = sftp_xfer::remote_size(&sftp, &remote_path, SFTP_STAGE_TIMEOUT)
            .await
            .unwrap_or(0);
        let offset = sftp_xfer::resume_offset(&part, total, resume);
        if total > 0 && offset == total {
            // 半成品已完整（上次改名失败）：直接收尾
            std::fs::rename(&part, &local_path)
                .map_err(|e| format!("sftp: 改名 {part} → {local_path} 失败: {e}"))?;
            progress(total, total);
            drop(guard);
            return Ok(json_outcome(0, total, offset, &local_path));
        }
        let opts = XferOpts {
            part_path: part,
            final_path: local_path,
            offset,
            total,
            limit,
            cancel: &guard.flag,
            io_timeout: SFTP_IO_TIMEOUT,
        };
        let r = sftp_xfer::download(&sftp, &remote_path, opts, SFTP_STAGE_TIMEOUT, progress).await?;
        drop(guard);
        crate::logx::info(&format!(
            "sftp: download {remote_path} bytes={} resume_from={}",
            r.bytes, r.resumed_from
        ));
        Ok(json_outcome(r.bytes, r.total, r.resumed_from, &r.path))
    }
    /// 流式上传（可续传）：远端已有大小 < 本地大小时从该偏移 seek 续写，否则从头写。
    pub async fn sftp_upload_resumable(
        &self,
        transfer_id: String,
        remote_path: String,
        local_path: String,
        max_bytes: Option<u64>,
        resume: bool,
        progress: ProgressSink<'_>,
    ) -> Result<String, String> {
        use easyssh_mobile_core::sftp_xfer::{self, XferOpts};
        let limit = max_bytes
            .filter(|v| *v >= 1)
            .unwrap_or(sftp_xfer::MAX_FILE_BYTES);
        let md = std::fs::metadata(&local_path)
            .map_err(|e| format!("sftp: 读本地 {local_path} 失败: {e}"))?;
        if md.is_dir() {
            return Err(format!(
                "sftp: 本地 {local_path} 是目录（单文件上传请先打包或用整目录上传）"
            ));
        }
        let total = md.len();
        if total > limit {
            return Err(format!("sftp: {local_path} 大小 {total}B 超过上传上限 {limit}B"));
        }
        let guard = register_cancel(&transfer_id);
        let sftp = self.open_sftp_channel().await.map_err(|e| e.to_string())?;
        // 续传：远端已有长度 <= 本地大小才续写，否则从头写
        let mut offset: u64 = 0;
        if resume {
            if let Some(rs) = sftp_xfer::remote_size(&sftp, &remote_path, SFTP_STAGE_TIMEOUT).await {
                if rs <= total {
                    offset = rs;
                }
            }
        }
        if total > 0 && offset == total {
            progress(total, total);
            drop(guard);
            return Ok(json_outcome(0, total, offset, &remote_path));
        }
        let opts = XferOpts {
            part_path: String::new(),
            final_path: remote_path.clone(),
            offset,
            total,
            limit,
            cancel: &guard.flag,
            io_timeout: SFTP_IO_TIMEOUT,
        };
        let r = sftp_xfer::upload(&sftp, &remote_path, &local_path, opts, SFTP_STAGE_TIMEOUT, progress)
            .await?;
        drop(guard);
        crate::logx::info(&format!(
            "sftp: upload {local_path} -> {remote_path} bytes={} resume_from={}",
            r.bytes, r.resumed_from
        ));
        Ok(json_outcome(r.bytes, r.total, r.resumed_from, &r.path))
    }
    /// E5：新建远端目录（sftp mkdir，父目录须已存在——同桌面版 mkdir 语义）。
    pub async fn sftp_mkdir(&self, path: String) -> Result<(), String> {
        let sftp = self.open_sftp_channel().await.map_err(|e| e.to_string())?;
        tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.create_dir(&path))
            .await
            .map_err(|_| format!("sftp: mkdir {path} 超时({SFTP_IO_TIMEOUT:?})"))?
            .map_err(|e| format!("sftp: 新建目录失败: {e}"))?;
        Ok(())
    }

    /// E5：远端重命名（sftp rename；oldPath/newPath 均为远端绝对或相对路径）。
    pub async fn sftp_rename(&self, old_path: String, new_path: String) -> Result<(), String> {
        let sftp = self.open_sftp_channel().await.map_err(|e| e.to_string())?;
        tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.rename(&old_path, &new_path))
            .await
            .map_err(|_| format!("sftp: rename {old_path}→{new_path} 超时({SFTP_IO_TIMEOUT:?})"))?
            .map_err(|e| format!("sftp: 重命名失败: {e}"))?;
        Ok(())
    }

    /// E5：删除远端文件（remove_file）。目录删除走 sftp_remove。
    pub async fn sftp_remove_file(&self, path: String) -> Result<(), String> {
        let sftp = self.open_sftp_channel().await.map_err(|e| e.to_string())?;
        tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.remove_file(&path))
            .await
            .map_err(|_| format!("sftp: remove {path} 超时({SFTP_IO_TIMEOUT:?})"))?
            .map_err(|e| format!("sftp: 删除失败: {e}"))?;
        Ok(())
    }

    /// E5：删除远端空目录（remove_dir；非空目录返回错误，递归删除用 sftp_remove(recursive=true)）。
    pub async fn sftp_remove_dir_only(&self, path: String) -> Result<(), String> {
        let sftp = self.open_sftp_channel().await.map_err(|e| e.to_string())?;
        tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.remove_dir(&path))
            .await
            .map_err(|_| format!("sftp: rmdir {path} 超时({SFTP_IO_TIMEOUT:?})"))?
            .map_err(|e| format!("sftp: 删除目录失败: {e}"))?;
        Ok(())
    }

    /// 深度优先递归删除（移植桌面版 sftp.rs::remove_recursive，Box::pin 防递归
    /// 展开成无限大 future）：文件直接删；目录先删内容再 rmdir。
    fn remove_recursive<'a>(
        sftp: &'a SftpSession,
        path: &'a str,
    ) -> std::pin::Pin<Box<dyn std::future::Future<Output = Result<(), String>> + Send + 'a>> {
        Box::pin(async move {
            // 先试按文件删（多数情况一步到位）；失败则按目录递归
            if tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.remove_file(path))
                .await
                .map_err(|_| format!("sftp: remove {path} 超时"))?
                .is_ok()
            {
                return Ok(());
            }
            let entries = tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.read_dir(path))
                .await
                .map_err(|_| format!("sftp: read_dir {path} 超时"))?
                .map_err(|e| format!("sftp: 删除失败(读目录): {e}"))?;
            for e in entries {
                let name = e.file_name();
                if name == "." || name == ".." {
                    continue;
                }
                let child = format!("{}/{}", path.trim_end_matches('/'), name);
                Self::remove_recursive(sftp, &child).await?;
            }
            tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.remove_dir(path))
                .await
                .map_err(|_| format!("sftp: rmdir {path} 超时"))?
                .map_err(|e| format!("sftp: 删除目录失败: {e}"))?;
            Ok(())
        })
    }

    /// E5：统一删除入口（ArkTS: sftpRemove(session, path, recursive?)）。
    /// - 文件 → remove_file；
    /// - 目录 → recursive=true 时深度优先递归删除（桌面版 sftp:remove 语义）；
    ///   recursive 缺省/false 时仅删空目录（非空返回明确错误）。
    pub async fn sftp_remove(&self, path: String, recursive: Option<bool>) -> Result<(), String> {
        let sftp = self.open_sftp_channel().await.map_err(|e| e.to_string())?;
        let md = tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.metadata(&path))
            .await
            .map_err(|_| format!("sftp: stat {path} 超时"))?
            .map_err(|e| format!("sftp: 读取信息失败: {e}"))?;
        if md.is_dir() {
            if recursive.unwrap_or(false) {
                Self::remove_recursive(&sftp, &path).await
            } else {
                // 非空判定：read_dir 过滤 ./.. 后有残留即非空（ReadDir 为流式迭代器，
                // 消费式 for 遍历，非空即提前退出）
                let entries = tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.read_dir(&path))
                    .await
                    .map_err(|_| format!("sftp: read_dir {path} 超时"))?
                    .map_err(|e| format!("sftp: 读取目录失败: {e}"))?;
                let mut has_children = false;
                for e in entries {
                    let name = e.file_name();
                    if name != "." && name != ".." {
                        has_children = true;
                        break;
                    }
                }
                if has_children {
                    return Err(format!(
                        "sftp: 目录 {path} 非空（recursive=true 可递归删除）"
                    ));
                }
                tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.remove_dir(&path))
                    .await
                    .map_err(|_| format!("sftp: rmdir {path} 超时"))?
                    .map_err(|e| format!("sftp: 删除目录失败: {e}"))?;
                Ok(())
            }
        } else {
            tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.remove_file(&path))
                .await
                .map_err(|_| format!("sftp: remove {path} 超时"))?
                .map_err(|e| format!("sftp: 删除失败: {e}"))?;
            Ok(())
        }
    }

    /// E5：远端 stat（ArkTS: sftpStat(session, path)）。
    /// 返回 JSON {isDir,isSymlink,size,mtime,atime,perms,permsOctal,uid,gid}；
    /// perms 为 u32 十进制，permsOctal 为 "0o100644" 风格字符串（UI 直接展示 rwx 需自行换算）。
    pub async fn sftp_stat(&self, path: String) -> Result<String, String> {
        let sftp = self.open_sftp_channel().await.map_err(|e| e.to_string())?;
        let md = tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.metadata(&path))
            .await
            .map_err(|_| format!("sftp: stat {path} 超时"))?
            .map_err(|e| format!("sftp: 读取信息失败: {e}"))?;
        Ok(serde_json::json!({
            "path": path,
            "isDir": md.is_dir(),
            "isSymlink": md.is_symlink(),
            "size": md.size.unwrap_or(0),
            "mtime": md.mtime.unwrap_or(0),
            "atime": md.atime.unwrap_or(0),
            "perms": md.permissions.unwrap_or(0),
            "permsOctal": format!("{:#o}", md.permissions.unwrap_or(0)),
            "uid": md.uid.unwrap_or(0),
            "gid": md.gid.unwrap_or(0),
        })
        .to_string())
    }

    /// E5：整目录递归下载（ArkTS: sftpDownloadDir(session, remoteDir, localDir, maxFileBytes?)）。
    /// 显式栈遍历远端目录（防递归失控：深度>40 停止下钻、总条目>20000 截断并
    /// 标记 truncated），逐文件复用 sftpDownload 的单文件流式读通道（同一
    /// SftpSession，64KB 块，maxFileBytes 默认 16MB/文件），本地按远端相对层级
    /// create_dir_all+write 落盘。单文件失败不中断整体（记入 failed 数组）。
    /// 返回 JSON {remoteDir,localDir,files,dirs,bytes,failed:[{path,error}],truncated}。
    pub async fn sftp_download_dir(
        &self,
        remote_dir: String,
        local_dir: String,
        max_file_bytes: Option<f64>,
    ) -> Result<String, String> {
        const MAX_DEPTH: u32 = 40;
        const MAX_ENTRIES: u64 = 20_000;
        let limit = max_file_bytes
            .map(|v| if v < 1.0 { 1.0 } else { v })
            .map(|v| v as u64)
            .unwrap_or(SFTP_DEFAULT_MAX);

        let sftp = self.open_sftp_channel().await.map_err(|e| e.to_string())?;
        std::fs::create_dir_all(&local_dir)
            .map_err(|e| format!("sftp: 创建本地目录 {local_dir} 失败: {e}"))?;

        let mut stack: Vec<(String, String, u32)> = vec![(remote_dir.clone(), local_dir.clone(), 0)];
        let mut files: u64 = 0;
        let mut dirs: u64 = 0;
        let mut bytes_total: u64 = 0;
        let mut failed: Vec<serde_json::Value> = Vec::new();
        let mut visited: u64 = 0;
        let mut truncated = false;

        while let Some((rp, lp, depth)) = stack.pop() {
            visited += 1;
            if visited > MAX_ENTRIES {
                truncated = true;
                break;
            }
            let entries = match tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.read_dir(&rp)).await {
                Ok(Ok(v)) => v,
                Ok(Err(e)) => {
                    failed.push(serde_json::json!({"path": rp, "error": format!("read_dir: {e}")}));
                    continue;
                }
                Err(_) => {
                    failed.push(serde_json::json!({"path": rp, "error": "read_dir timeout"}));
                    continue;
                }
            };
            dirs += 1;
            if depth >= MAX_DEPTH {
                truncated = true;
                continue;
            }
            for e in entries {
                let name = e.file_name();
                if name == "." || name == ".." {
                    continue;
                }
                let child_remote = format!("{}/{}", rp.trim_end_matches('/'), name);
                let child_local = join_local(&lp, &name);
                let md = e.metadata();
                if md.is_dir() {
                    if let Err(e) = std::fs::create_dir_all(&child_local) {
                        failed.push(serde_json::json!({
                            "path": child_remote,
                            "error": format!("mkdir {child_local}: {e}")
                        }));
                        continue;
                    }
                    stack.push((child_remote, child_local, depth + 1));
                    continue;
                }
                // 单文件下载（复用 sftpDownload 的流式读 + 上限模式）
                match download_file_stream(&sftp, &child_remote, &child_local, limit).await {
                    Ok(n) => {
                        files += 1;
                        bytes_total += n;
                    }
                    Err(err) => {
                        failed.push(serde_json::json!({"path": child_remote, "error": err}));
                    }
                }
            }
        }

        Ok(serde_json::json!({
            "remoteDir": remote_dir,
            "localDir": local_dir,
            "files": files,
            "dirs": dirs,
            "bytes": bytes_total,
            "failed": failed,
            "truncated": truncated,
        })
        .to_string())
    }
}

/// 本地路径拼接（download_dir 内部用；name 来自远端条目，过滤路径分隔符防穿越）
fn join_local(dir: &str, name: &str) -> String {
    let safe = name.replace(['/', '\\', ':'], "_");
    let dir = dir.trim_end_matches(['/', '\\']);
    format!("{dir}/{safe}")
}

/// 单文件流式下载（与 SshSession::sftp_download 同一通道模式，但复用调用方
/// 已打开的 SftpSession——目录遍历时不逐文件重开 SSH 通道）。
/// 成功返回写入字节数；失败返回错误文本（download_dir 记入 failed 数组继续）。
async fn download_file_stream(
    sftp: &SftpSession,
    remote_path: &str,
    local_path: &str,
    limit: u64,
) -> Result<u64, String> {
    use tokio::io::AsyncReadExt;
    let mut file = tokio::time::timeout(SFTP_STAGE_TIMEOUT, sftp.open(remote_path))
        .await
        .map_err(|_| format!("open {remote_path} 超时"))?
        .map_err(|e| format!("open: {e}"))?;
    let mut buf: Vec<u8> = Vec::new();
    let mut chunk = vec![0u8; SFTP_READ_CHUNK];
    loop {
        let n = tokio::time::timeout(SFTP_IO_TIMEOUT, file.read(&mut chunk))
            .await
            .map_err(|_| format!("read {remote_path} 超时"))?
            .map_err(|e| format!("read: {e}"))?;
        if n == 0 {
            break;
        }
        if buf.len() as u64 + n as u64 > limit {
            return Err(format!(
                "{remote_path} 超过单文件上限 {limit} 字节（maxFileBytes 可调）"
            ));
        }
        buf.extend_from_slice(&chunk[..n]);
    }
    std::fs::write(local_path, &buf)
        .map_err(|e| format!("写本地 {local_path} 失败: {e}"))?;
    Ok(buf.len() as u64)
}

/// E4 顶层入口（napi 类不支持 async 方法，session 以 class 引用传入；ArkTS: sftpLs(session, path)）
#[napi]
pub async fn sftp_ls(session: &SshSession, remote_path: String) -> napi_ohos::Result<String> {
    session.sftp_ls(remote_path).await
}

/// E4 顶层入口（ArkTS: sftpDownload(session, remote, local, maxBytes)）
#[napi]
pub async fn sftp_download(
    session: &SshSession,
    remote_path: String,
    local_path: String,
    max_bytes: Option<f64>,
) -> napi_ohos::Result<f64> {
    session.sftp_download(remote_path, local_path, max_bytes).await
}

/// T1 顶层入口（ArkTS: sftpUpload(session, remote, local, maxBytes)）
#[napi]
pub async fn sftp_upload(
    session: &SshSession,
    remote_path: String,
    local_path: String,
    max_bytes: Option<f64>,
) -> napi_ohos::Result<f64> {
    session.sftp_upload(remote_path, local_path, max_bytes).await
}

/// C-01（ArkTS: sftpDownloadResumable(session, transferId, remote, local, maxBytes?, resume?, onProgress)）
/// 流式下载 + 断点续传 + 进度。`onProgress` 收 `"p:<transferred>:<total>"`；
/// 返回 JSON `{bytes,total,resumedFrom,path}`；取消（sftpTransferCancel）后抛
/// `TRANSFER_CANCELED:` 前缀错误且 `.part` 保留待续传。
#[napi]
pub async fn sftp_download_resumable(
    session: &SshSession,
    transfer_id: String,
    remote_path: String,
    local_path: String,
    max_bytes: Option<f64>,
    resume: Option<bool>,
    on_progress: Arc<ThreadsafeFunction<String>>,
) -> napi_ohos::Result<String> {
    let limit = max_bytes.map(|v| v.max(0.0) as u64);
    let sink = |transferred: u64, total: u64| {
        tsfn_send(&on_progress, format!("p:{transferred}:{total}"));
    };
    session
        .sftp_download_resumable(
            transfer_id,
            remote_path,
            local_path,
            limit,
            resume.unwrap_or(false),
            &sink,
        )
        .await
        .map_err(|e| logx::napi_err("sftpDownloadResumable", e))
}

/// C-01（ArkTS: sftpUploadResumable(...)）：流式上传 + 续传 + 进度（协议同下载）。
#[napi]
pub async fn sftp_upload_resumable(
    session: &SshSession,
    transfer_id: String,
    remote_path: String,
    local_path: String,
    max_bytes: Option<f64>,
    resume: Option<bool>,
    on_progress: Arc<ThreadsafeFunction<String>>,
) -> napi_ohos::Result<String> {
    let limit = max_bytes.map(|v| v.max(0.0) as u64);
    let sink = |transferred: u64, total: u64| {
        tsfn_send(&on_progress, format!("p:{transferred}:{total}"));
    };
    session
        .sftp_upload_resumable(
            transfer_id,
            remote_path,
            local_path,
            limit,
            resume.unwrap_or(false),
            &sink,
        )
        .await
        .map_err(|e| logx::napi_err("sftpUploadResumable", e))
}

// ============================================================================
// E5 顶层入口：SFTP 文件管理补齐（mkdir/rename/remove/stat/downloadDir）
// 命名与 UI 桩一致（SftpBrowse.ets NAPI-GAP 注释：sftpMkdir/sftpRename/
// sftpRemove/sftpStat/sftpDownloadDir，均以 SshSession 实例为首参，同 sftpLs 模式）。
// 错误统一走 logx::napi_err：hilog([EasySSH][E]) + napi reason 同文，UI toast 可直接展示。
// ============================================================================

/// E5（ArkTS: sftpMkdir(session, path)）：新建远端目录（父目录须已存在）。
#[napi]
pub async fn sftp_mkdir(session: &SshSession, path: String) -> napi_ohos::Result<()> {
    session
        .sftp_mkdir(path)
        .await
        .map_err(|e| logx::napi_err("sftpMkdir", e))
}

/// E5（ArkTS: sftpRename(session, oldPath, newPath)）：远端重命名。
#[napi]
pub async fn sftp_rename(
    session: &SshSession,
    old_path: String,
    new_path: String,
) -> napi_ohos::Result<()> {
    session
        .sftp_rename(old_path, new_path)
        .await
        .map_err(|e| logx::napi_err("sftpRename", e))
}

/// E5（ArkTS: sftpRemove(session, path, recursive?)）：统一删除入口。
/// 文件直接删；目录 recursive=true 深度优先递归删除（含全部子内容），
/// 缺省/false 仅删空目录（非空报错，UI 可据此二次确认）。
#[napi]
pub async fn sftp_remove(
    session: &SshSession,
    path: String,
    recursive: Option<bool>,
) -> napi_ohos::Result<()> {
    session
        .sftp_remove(path, recursive)
        .await
        .map_err(|e| logx::napi_err("sftpRemove", e))
}

/// E5（ArkTS: sftpStat(session, path)）：远端 stat。
/// 返回 JSON {path,isDir,isSymlink,size,mtime,atime,perms,permsOctal,uid,gid}。
#[napi]
pub async fn sftp_stat(session: &SshSession, path: String) -> napi_ohos::Result<String> {
    session
        .sftp_stat(path)
        .await
        .map_err(|e| logx::napi_err("sftpStat", e))
}

/// E5（ArkTS: sftpDownloadDir(session, remoteDir, localDir, maxFileBytes?)）：
/// 整目录递归下载（深度 40 / 条目 20000 防护，单文件 16MB 默认上限，
/// 单文件失败不断链）。返回 JSON
/// {remoteDir,localDir,files,dirs,bytes,failed:[{path,error}],truncated}。
#[napi]
pub async fn sftp_download_dir(
    session: &SshSession,
    remote_dir: String,
    local_dir: String,
    max_file_bytes: Option<f64>,
) -> napi_ohos::Result<String> {
    session
        .sftp_download_dir(remote_dir, local_dir, max_file_bytes)
        .await
        .map_err(|e| logx::napi_err("sftpDownloadDir", e))
}

// ============================================================================
// 本期明确不做（接口预留，ArkTS/UI 契约定型后再进）：
//
// - xfer 传输进度/暂停/恢复/取消系统：
//   桌面版参照 src-tauri/src/xfer.rs + xfer_core.rs（TransferMap + tsfn 进度事件
//   "xfer:<id>:<state>:<bytes>:<total>"）。移动端接入形态：sftpDownload/sftpUpload
//   增加 xferId 参数 + registerTransferListener(tsfn)，Rust 侧 TransferState
//   {Paused/Cancelled} 原子标记在读循环逐块检查。sftp_download_dir 天然可按
//   文件粒度拆多任务入队（对齐 SftpBrowse.ets TransferHub.enqueue 模式）。
//
// - 端口转发隧道（本地/远程/动态转发）：
//   桌面版参照 src-tauri/src/pf.rs（ForwardMap + russh channel_open_direct_tcpip
//   / channel_open_forwarded_tcpip + per-forward pump task）。移动端接入形态：
//   sshForward(session, kind, listenHost, listenPort, targetHost, targetPort)
//   → 返回 forwardId，pfStop(forwardId) 收尾；napi-ohos tokio_rt 上 per-forward
//   spawn 泵任务，与 tunnel.rs 的 loopback 泵同构。
//
// - SPA 密钥生成辅助（fwknop --key-gen 等价，32B base64）：
//   knockFire 的 key/hmacKey 由 UI 生成/保管（Me.ets SPA 默认参数页），如需
//   Rust 侧生成可加 spa::gen_key 导出（spa.rs 已保留实现）。
// ============================================================================
