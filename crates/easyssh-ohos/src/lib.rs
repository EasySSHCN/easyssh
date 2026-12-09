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
const SFTP_DEFAULT_MAX: u64 = 16 * 1024 * 1024; // 16MB 上限（移动端内存安全）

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
