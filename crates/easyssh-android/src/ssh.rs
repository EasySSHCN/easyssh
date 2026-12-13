//! EasySSH Android — SshSession 数据面（移植自 crates/easyssh-ohos/src/lib.rs W3/W1 + E4 段，
//! NAPI → UniFFI 绑定层改造：ThreadsafeFunction → callback interface，napi Error → SshError）。
//!
//! 线程模型（与 ohos 版同构，见 docs/H2-NATIVE-BRIDGE-DESIGN.md §3.3）：
//! - russh/tokio 跑在 uniffi 内置 tokio multi-thread runtime；
//! - 下行（SSH → Kotlin）：reader task 聚合（16KB / 30ms）→ base64 字符串 →
//!   TerminalEventCallback.on_event 投递 Kotlin（Kotlin 侧自行切主线程 + 16ms 合帧）；
//! - 上行（键盘 → SSH）：Kotlin write() → 无锁 mpsc → writer task → channel.data()。
//! 回调消息协议（String，与 harmony ArkTS 侧完全一致）：
//!   "d:<base64>"          终端输出字节（base64，字节无损）
//!   "s:open"              pty+shell 已建立
//!   "s:exit:<code>"       远端 exit status
//!   "s:error:<原因>"       通道级错误
//!   "s:closed:<原因>"      通道/连接关闭（reader task 退出前最后一条）

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine as _;
use russh::client::{Handle, Msg};
use russh::{client, Channel, ChannelMsg, Disconnect};
use russh_sftp::client::SftpSession;

use crate::{SshError, TerminalEventCallback};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const FLUSH_BYTES: usize = 16 * 1024;
const FLUSH_INTERVAL: Duration = Duration::from_millis(30);
const DEFAULT_COLS: u32 = 80;
const DEFAULT_ROWS: u32 = 24;

/// 下行字节计数（取证日志用）
static DL_BYTES: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

// SFTP 常量（对齐 ohos E4）
const SFTP_STAGE_TIMEOUT: Duration = Duration::from_secs(15);
const SFTP_IO_TIMEOUT: Duration = Duration::from_secs(30);
const SFTP_READ_CHUNK: usize = 64 * 1024;
const SFTP_DEFAULT_MAX: u64 = 16 * 1024 * 1024; // 16MB 上限（旧「全缓冲」单发 API 的内存安全基线）

// ---------------------------------------------------------------------------
// C-01：大文件流式传输 + 断点续传 + 进度 + 取消（docs/mobile-spec-compliance-audit.md C-01）
// 方案的 M2 验收要求「100MB 断点续传」，旧 API 全缓冲 + 16MB 硬上限无法满足；
// 这里新增流式 resumable 通道：64KB 分块读写、.part 半成品、seek 续传、进度回调、可取消。
// ---------------------------------------------------------------------------

/// 流式传输单文件上限（8 GiB）：流式读写不整文件缓冲，仅作防御性上限。
pub const SFTP_MAX_FILE_BYTES: u64 = 8 * 1024 * 1024 * 1024;
/// 下载半成品后缀（存在即为可续传状态）
const SFTP_PART_SUFFIX: &str = ".part";
/// 进度回调最小字节间隔：512KB 一报，避免跨语言回调过密拖慢传输
const SFTP_PROGRESS_STEP: u64 = 512 * 1024;
/// 取消时返回的错误前缀（Kotlin 侧据此判定「用户暂停」而非失败）
const TRANSFER_CANCELED: &str = "TRANSFER_CANCELED";

/// 传输进度回调（UniFFI callback interface → Kotlin `SftpProgressCallback`）。
#[uniffi::export(callback_interface)]
pub trait SftpProgressCallback: Send + Sync {
    /// transmitted=已传字节（含续传起点），total=文件总大小（0=未知）
    fn on_progress(&self, transmitted: u64, total: u64);
}

/// 传输结果（Kotlin: `SftpTransferOutcome`）。
#[derive(uniffi::Record)]
pub struct SftpTransferOutcome {
    /// 本次实际写入字节（续传时为增量）
    pub bytes: u64,
    /// 文件总大小（远端/本地原文件）
    pub total: u64,
    /// 续传起点（0=全新传输）
    pub resumed_from: u64,
    /// 最终落地路径（下载=本地绝对路径；上传=远端路径）
    pub path: String,
}

/// 取消旗标注册表（transfer_id → flag）：暂停/取消 = 置位，传输循环下个 chunk 退出并保留 `.part`。
fn cancel_registry() -> &'static std::sync::Mutex<std::collections::HashMap<String, Arc<AtomicBool>>>
{
    static REG: std::sync::OnceLock<
        std::sync::Mutex<std::collections::HashMap<String, Arc<AtomicBool>>>,
    > = std::sync::OnceLock::new();
    REG.get_or_init(|| std::sync::Mutex::new(std::collections::HashMap::new()))
}

/// 取消旗标守卫：Drop 时从注册表摘除，任何返回/出错路径都不泄漏表项。
struct CancelGuard {
    id: String,
    flag: Arc<AtomicBool>,
}

impl Drop for CancelGuard {
    fn drop(&mut self) {
        if let Ok(mut m) = cancel_registry().lock() {
            m.remove(&self.id);
        }
    }
}

fn register_cancel(id: &str) -> CancelGuard {
    let flag = Arc::new(AtomicBool::new(false));
    if let Ok(mut m) = cancel_registry().lock() {
        m.insert(id.to_string(), Arc::clone(&flag));
    }
    CancelGuard {
        id: id.to_string(),
        flag,
    }
}

/// 置位取消旗标（Kotlin: `sftpTransferCancel(id)`）。返回是否命中在途传输。
/// 语义：下载保留 `.part`（可续传）；上传保留远端已写部分（可续传）。
#[uniffi::export]
pub fn sftp_transfer_cancel(transfer_id: String) -> bool {
    if let Ok(m) = cancel_registry().lock() {
        if let Some(f) = m.get(&transfer_id) {
            f.store(true, Ordering::SeqCst);
            return true;
        }
    }
    false
}

fn err(msg: impl Into<String>) -> SshError {
    // 字段名 msg（不用 message）：避开 uniffi Kotlin 生成层与 Throwable.message 的冲突
    SshError::Ssh { msg: msg.into() }
}

/// 真机取证：Android 走 logcat（tag easyssh-ssh），host 退化 eprintln。
/// 直连 liblog（bionic/NDK 保证 __android_log_write 可用，build.rs 链 -llog）。
#[cfg(target_os = "android")]
pub fn alog(msg: &str) {
    use std::ffi::CString;
    let tag = CString::new("easyssh-ssh").ok();
    let text = CString::new(msg.replace('\n', " ")).ok();
    unsafe extern "C" {
        fn __android_log_write(prio: i32, tag: *const std::os::raw::c_char, text: *const std::os::raw::c_char) -> i32;
    }
    if let (Some(tag), Some(text)) = (tag, text) {
        // priority 3 = ANDROID_LOG_INFO
        unsafe { __android_log_write(3, tag.as_ptr(), text.as_ptr()) };
    }
}

#[cfg(not(target_os = "android"))]
pub fn alog(msg: &str) {
    println!("[EasySSH][I] {msg}");
}

fn cb_send(cb: &dyn TerminalEventCallback, msg: String) {
    // callback interface 跨线程投递；Kotlin 侧实现需自行调度到目标线程/协程。
    cb.on_event(msg);
}

/// 把聚合缓冲以 base64 经回调发出并清空。
fn flush_buf(buf: &mut Vec<u8>, cb: &dyn TerminalEventCallback) {
    if buf.is_empty() {
        return;
    }
    let encoded = B64.encode(&buf[..]);
    buf.clear();
    cb_send(cb, format!("d:{encoded}"));
}

// ---------------------------------------------------------------------------
// known_hosts：最近一次握手记录的服务器 host key 指纹（SHA256 base64 nopad，OpenSSH 口径）。
// Kotlin 侧首连成功后采集落 EncryptedSharedPreferences（kh.<host:port>），后续连接传入复验。
// ---------------------------------------------------------------------------
pub static LAST_HOST_FP: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

/// 最近一次握手采集到的 host key 指纹（"SHA256:xxxx"），无记录返回 None。
pub fn last_host_fingerprint() -> Option<String> {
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
            // 首次连接：信任并采集（Kotlin 侧负责落 known_hosts EncryptedSharedPreferences）
            None => Ok(true),
        }
    }
}

/// reader task 独占 Channel（wait() 需 &mut），控制面经命令队列由 reader
/// select! 消费，避免控制操作被空闲的 wait() 阻塞。
enum SessionCmd {
    /// 键盘上行（reader 独占 channel 后用 channel.data() 直写；
    /// make_writer 路径在 russh 0.45 + paramiko dev server 实测上行静默丢失，弃用）
    Write { data: Vec<u8> },
    Resize { cols: u32, rows: u32 },
    CloseChannel { reason: String },
}

struct SessionInner {
    // Handle 非 Clone；disconnect 任务里 take() 后显式 disconnect。
    handle: Arc<tokio::sync::Mutex<Option<Handle<SessionHandler>>>>,
    // Channel 唯一实例；shell() 的 reader task take() 后独占。
    channel_slot: Arc<tokio::sync::Mutex<Option<Channel<Msg>>>>,
    // 控制命令队列（write / resize / close）；接收端存槽位，shell 启动时被 reader 取走。
    // write 未启动 shell 时在此缓冲，reader 启动后按序消费。
    cmd_tx: tokio::sync::mpsc::UnboundedSender<SessionCmd>,
    cmd_rx_slot: Arc<tokio::sync::Mutex<Option<tokio::sync::mpsc::UnboundedReceiver<SessionCmd>>>>,
    // 连接时捕获的 tokio runtime Handle：shell()/disconnect() 是同步方法，
    // 其内部 spawn 必须显式走本 runtime（uniffi 同步方法运行在调用线程、
    // 无 reactor context——"there is no reactor running" 缺陷修复）。
    rt: tokio::runtime::Handle,
    closed: AtomicBool,
    shell_started: AtomicBool,
}

/// W3 主入口：host key 指纹校验（known_hosts）+ 口令/私钥/PPK 认证 + 打开会话通道。
/// - hostFingerprint：可选 "SHA256:xxxx"（OpenSSH 口径）；留空=首次连接采集并信任，
///   指纹可用 sshLastHostFingerprint() 读取（Kotlin 落 EncryptedSharedPreferences 后续传入复验）。
/// - privateKeyText：可选私钥文本——OpenSSH PEM（ed25519/rsa，passphrase 可选）
///   或 PuTTY PPK v2/v3 文本（自动识别）；非空则走公钥认证（口令仅作回退不再使用）。
/// 返回 SshSession；随后调用 shell(cols, rows, callback) 建立交互终端。
/// 错误分类前缀：HOST_KEY_MISMATCH / AUTH_PUBLICKEY_REJECTED / KEY_DECODE / auth: / connect:。
#[uniffi::export(async_runtime = "tokio")]
pub async fn ssh_connect(
    host: String,
    port: Option<u32>,
    username: String,
    password: String,
    timeout_ms: Option<u32>,
    host_fingerprint: Option<String>,
    private_key_text: Option<String>,
    key_passphrase: Option<String>,
) -> Result<Arc<SshSession>, SshError> {
    let port = port.unwrap_or(22);
    let port16 =
        u16::try_from(port).map_err(|_| err("port out of range"))?;
    let timeout = Duration::from_millis(timeout_ms.unwrap_or(15000) as u64);
    let expected_fp = host_fingerprint.as_deref().and_then(normalize_fingerprint);

    let config = Arc::new(russh::client::Config {
        inactivity_timeout: None, // 交互式 shell 可能长时间静默
        keepalive_interval: Some(Duration::from_secs(15)),
        keepalive_max: 3,
        ..russh::client::Config::default()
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
            russh::client::connect(config, (host.as_str(), port16), handler).await
        })
        .await
        .map_err(|_| {
            err(format!(
                "connect: timeout after {} ms to {host}:{port16}",
                timeout.as_millis()
            ))
        })?
        .map_err(|e| {
            // known_hosts 校验：指纹不符 → HOST_KEY_MISMATCH 分类（Kotlin 红字 MITM 警示）
            if matches!(e, russh::Error::UnknownKey) && mismatched.load(Ordering::SeqCst) {
                let got = got_fp
                    .lock()
                    .ok()
                    .and_then(|s| s.clone())
                    .unwrap_or_else(|| "unknown".to_string());
                let exp = expected_fp.unwrap_or_default();
                return err(format!(
                    "HOST_KEY_MISMATCH|主机指纹不符（疑似中间人/主机变更）: 期望 SHA256:{exp} 实际 SHA256:{got}"
                ));
            }
            err(format!("connect: {e}"))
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
        let kp = if crate::ppk::looks_like_ppk(&kt) {
            // 加密 PPK（v2/v3 aes256-cbc）：keyPassphrase 作为解密口令传入
            crate::ppk::parse_to_keypair(&kt, pass.as_deref())
        } else {
            russh_keys::decode_secret_key(&kt, pass.as_deref())
                .map_err(|e| format!("KEY_DECODE|私钥解析失败: {e}"))
        }
        .map_err(err)?;
        let ok = tokio::time::timeout(
            timeout,
            handle.authenticate_publickey(username.clone(), Arc::new(kp)),
        )
        .await
        .map_err(|_| {
            err(format!(
                "auth: publickey timeout after {} ms (user '{username}')",
                timeout.as_millis()
            ))
        })?
        .map_err(|e| err(format!("auth: publickey: {e}")))?;
        if !ok {
            return Err(err(format!(
                "AUTH_PUBLICKEY_REJECTED|服务器拒绝了私钥认证（user '{username}'）"
            )));
        }
        true
    } else {
        tokio::time::timeout(
            timeout,
            handle.authenticate_password(username.clone(), password.clone()),
        )
        .await
        .map_err(|_| {
            err(format!(
                "auth: timeout after {} ms (user '{username}')",
                timeout.as_millis()
            ))
        })?
        .map_err(|e| err(format!("auth: {e}")))?
    };
    if !authed {
        return Err(err(format!(
            "auth: authentication failed for user '{username}'"
        )));
    }

    let channel = handle
        .channel_open_session()
        .await
        .map_err(|e| err(format!("channel_open_session: {e}")))?;

    let (cmd_tx, cmd_rx) = tokio::sync::mpsc::unbounded_channel::<SessionCmd>();

    Ok(Arc::new(SshSession {
        inner: Arc::new(SessionInner {
            handle: Arc::new(tokio::sync::Mutex::new(Some(handle))),
            channel_slot: Arc::new(tokio::sync::Mutex::new(Some(channel))),
            cmd_tx,
            cmd_rx_slot: Arc::new(tokio::sync::Mutex::new(Some(cmd_rx))),
            rt: tokio::runtime::Handle::current(),
            closed: AtomicBool::new(false),
            shell_started: AtomicBool::new(false),
        }),
    }))
}

#[derive(uniffi::Object)]
pub struct SshSession {
    inner: Arc<SessionInner>,
}

#[uniffi::export]
impl SshSession {
    /// W3：request_pty + request_shell，随后在 tokio 上启动 reader task
    /// （独占 Channel，select! 同时消费输出与控制命令），把通道输出聚合后经
    /// TerminalEventCallback 回调 Kotlin（on_event）。同步方法；建立结果经 "s:open"/"s:error" 上报。
    #[uniffi::method(name = "shell")]
    pub fn shell(
        &self,
        cols: Option<u32>,
        rows: Option<u32>,
        on_event: Box<dyn TerminalEventCallback>,
    ) -> Result<(), SshError> {
        if self.inner.shell_started.swap(true, Ordering::SeqCst) {
            return Err(err("shell: already started"));
        }
        if self.inner.closed.load(Ordering::SeqCst) {
            return Err(err("shell: session closed"));
        }
        let cols = cols.unwrap_or(DEFAULT_COLS);
        let rows = rows.unwrap_or(DEFAULT_ROWS);
        let channel_slot = Arc::clone(&self.inner.channel_slot);
        let cmd_rx_slot = Arc::clone(&self.inner.cmd_rx_slot);
        let rt = self.inner.rt.clone();

        // 同步方法内显式走连接时捕获的 runtime（调用线程无 reactor context）
        rt.spawn(async move {
            // 独占 Channel 与命令队列
            let mut channel = {
                let mut slot = channel_slot.lock().await;
                match slot.take() {
                    Some(c) => c,
                    None => {
                        cb_send(on_event.as_ref(), "s:error:shell: channel unavailable".into());
                        return;
                    }
                }
            };
            let mut cmd_rx = {
                let mut slot = cmd_rx_slot.lock().await;
                match slot.take() {
                    Some(r) => r,
                    None => {
                        cb_send(on_event.as_ref(), "s:error:shell: cmd queue unavailable".into());
                        return;
                    }
                }
            };

            // want_reply=true：Success/Failure 经 reader 循环观察
            if let Err(e) = channel
                .request_pty(true, "xterm-256color", cols, rows, 0, 0, &[])
                .await
            {
                cb_send(on_event.as_ref(), format!("s:error:request_pty: {e}"));
                return;
            }
            if let Err(e) = channel.request_shell(true).await {
                cb_send(on_event.as_ref(), format!("s:error:request_shell: {e}"));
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
                            flush_buf(&mut buf, on_event.as_ref());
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
                    SessionEvent::Cmd(Some(SessionCmd::Write { data })) => {
                        // 键盘上行：reader 独占 channel 直写（make_writer 路径已弃用）
                        alog(&format!("reader writing {} bytes to channel", data.len()));
                        let r = channel.data(&data[..]).await;
                        match r {
                            Ok(()) => alog("reader channel.data OK"),
                            Err(e) => alog(&format!("reader channel.data FAILED: {e}")),
                        }
                    }
                    SessionEvent::Cmd(Some(SessionCmd::Resize { cols, rows })) => {
                        let _ = channel.window_change(cols, rows, 0, 0).await;
                    }
                    SessionEvent::Cmd(Some(SessionCmd::CloseChannel { reason })) => {
                        flush_buf(&mut buf, on_event.as_ref());
                        if !closed_sent {
                            closed_sent = true;
                            cb_send(on_event.as_ref(), format!("s:closed:{reason}"));
                        }
                        break;
                    }
                    SessionEvent::Cmd(None) => {
                        // 命令队列关闭（不应发生），按关闭处理
                        flush_buf(&mut buf, on_event.as_ref());
                        if !closed_sent {
                            closed_sent = true;
                            cb_send(on_event.as_ref(), "s:closed:cmd queue closed".into());
                        }
                        break;
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Data { data }))
                    | SessionEvent::Msg(Some(ChannelMsg::ExtendedData { data, .. })) => {
                        DL_BYTES.fetch_add(data.len() as u64, Ordering::Relaxed);
                        let tot = DL_BYTES.load(Ordering::Relaxed);
                        if tot - data.len() as u64 == 0 || tot / 4096 != (tot - data.len() as u64) / 4096 {
                            alog(&format!("downlink bytes total={tot}"));
                        }
                        buf.extend_from_slice(&data);
                        if buf.len() >= FLUSH_BYTES {
                            flush_buf(&mut buf, on_event.as_ref());
                            flush_deadline = None;
                        } else if flush_deadline.is_none() {
                            flush_deadline = Some(tokio::time::Instant::now() + FLUSH_INTERVAL);
                        }
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Success)) => {
                        // pty 与 shell 请求各回一个 Success，只上报一次
                        if !opened_sent {
                            opened_sent = true;
                            cb_send(on_event.as_ref(), "s:open".into());
                        }
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Failure)) => {
                        cb_send(
                            on_event.as_ref(),
                            "s:error:server rejected pty/shell request".into(),
                        );
                    }
                    SessionEvent::Msg(Some(ChannelMsg::ExitStatus { exit_status })) => {
                        cb_send(on_event.as_ref(), format!("s:exit:{exit_status}"));
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Eof)) => {
                        flush_buf(&mut buf, on_event.as_ref());
                    }
                    SessionEvent::Msg(Some(ChannelMsg::Close)) | SessionEvent::Msg(None) => {
                        flush_buf(&mut buf, on_event.as_ref());
                        if !closed_sent {
                            closed_sent = true;
                            cb_send(on_event.as_ref(), "s:closed:channel closed".into());
                        }
                        break;
                    }
                    SessionEvent::Msg(Some(_)) => {}
                }
            }
        });
        Ok(())
    }

    /// W3：键盘输入上行（UTF-8 文本 → 字节入命令队列 → reader 用独占 channel 写 SSH）。
    /// 同步、无锁（mpsc unbounded）；shell 未启动时在队列缓冲，reader 启动后按序消费。
    #[uniffi::method(name = "write")]
    pub fn write(&self, data: String) {
        let n = data.len();
        let ok = self
            .inner
            .cmd_tx
            .send(SessionCmd::Write { data: data.into_bytes() })
            .is_ok();
        alog(&format!("write() {} bytes queued_ok={ok}", n));
    }

    /// W3：window-change（经命令队列由 reader 执行；shell 未启动前暂存）。
    #[uniffi::method(name = "resize")]
    pub fn resize(&self, cols: u32, rows: u32) {
        if self.inner.closed.load(Ordering::SeqCst) {
            return;
        }
        let _ = self
            .inner
            .cmd_tx
            .send(SessionCmd::Resize { cols, rows });
    }

    /// W4（最小版）：请求 reader 关闭通道，并断开 SSH 连接；reader 收到
    /// Close/None 后回调 "s:closed"。重复调用幂等。
    #[uniffi::method(name = "disconnect")]
    pub fn disconnect(&self, reason: Option<String>) {
        if self.inner.closed.swap(true, Ordering::SeqCst) {
            return;
        }
        let why = reason.unwrap_or_else(|| "user disconnect".to_string());
        // 通知 reader 关闭通道（若已启动）
        let _ = self
            .inner
            .cmd_tx
            .send(SessionCmd::CloseChannel { reason: why.clone() });
        // 断开整条连接（handle.take + disconnect），reader 的 wait() 会因
        // 连接断开返回 None 兜底。同步方法内显式走捕获的 runtime。
        let handle_slot = Arc::clone(&self.inner.handle);
        let rt = self.inner.rt.clone();
        rt.spawn(async move {
            let mut slot = handle_slot.lock().await;
            if let Some(h) = slot.take() {
                let _ = h.disconnect(Disconnect::ByApplication, &why, "en").await;
            }
        });
    }
}

/// reader 循环的统一事件（通道消息或控制命令），供 select! 分支归类。
enum SessionEvent {
    Msg(Option<ChannelMsg>),
    Cmd(Option<SessionCmd>),
}

// ===========================================================================
// E4 SFTP：复用会话 Handle 开独立通道 + request_subsystem("sftp") +
// russh-sftp 2.x SftpSession（桌面版 src-tauri/src/sftp.rs 同栈同用法）。
// - sftp_ls(path)：列目录 → JSON 数组字符串 [{name,isDir,size,mtime}]（目录优先+按名排序）
// - sftp_download(remote, local, maxBytes)：远端文件流式读出 → std::fs::write 落地
//   app filesDir，返回写入字节数
// 线程模型：async 导出函数跑 uniffi 内置 tokio runtime；handle 锁跨 await 持有
// （tokio Mutex guard Send），SFTP 进行中 disconnect 会等待锁——操作有界（timeout）。
// ===========================================================================

impl SshSession {
    /// 为本会话打开独立 SFTP 子系统通道（handle 锁内完成开通道三步）。
    pub(crate) async fn open_sftp_channel(&self) -> Result<SftpSession, SshError> {
        crate::ssh::alog("sftp: opening sftp channel");
        let handle_slot = Arc::clone(&self.inner.handle);
        let mut slot = handle_slot.lock().await;
        let h = slot
            .as_mut()
            .ok_or_else(|| {
                crate::ssh::alog("sftp: session closed (handle taken)");
                err("sftp: session closed")
            })?;
        let chan = tokio::time::timeout(SFTP_STAGE_TIMEOUT, h.channel_open_session())
            .await
            .map_err(|_| err("sftp: channel_open_session timeout"))?
            .map_err(|e| err(format!("sftp: channel_open_session: {e}")))?;
        tokio::time::timeout(SFTP_STAGE_TIMEOUT, chan.request_subsystem(true, "sftp"))
            .await
            .map_err(|_| err("sftp: request_subsystem timeout"))?
            .map_err(|e| err(format!("sftp: request_subsystem: {e}")))?;
        let sftp = tokio::time::timeout(SFTP_STAGE_TIMEOUT, SftpSession::new(chan.into_stream()))
            .await
            .map_err(|_| err("sftp: init timeout"))?
            .map_err(|e| err(format!("sftp: init: {e}")))?;
        Ok(sftp)
    }

    /// E4：列远端目录。返回 JSON 数组文本 [{name,isDir,size,mtime}]（目录优先，同名按字典序）。
    pub async fn sftp_ls(&self, remote_path: String) -> Result<String, SshError> {
        let sftp = self.open_sftp_channel().await?;
        let entries = tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.read_dir(&remote_path))
            .await
            .map_err(|_| err(format!("sftp: read_dir {remote_path} timeout")))?;
        let entries = match entries {
            Ok(v) => v,
            Err(e) => {
                return Err(err(format!("sftp: read_dir {remote_path}: {e}")));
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
        crate::ssh::alog(&format!(
            "sftp: read_dir {remote_path} -> {} entries",
            items.len()
        ));
        Ok(serde_json::to_string(&items).unwrap_or_else(|_| "[]".to_string()))
    }

    /// E4：下载远端文件到本地路径（流式读出，maxBytes 上限防内存失控，默认 16MB）。
    /// 返回写入字节数。localPath 用 Kotlin 侧 context.filesDir 下的绝对路径。
    pub async fn sftp_download(
        &self,
        remote_path: String,
        local_path: String,
        max_bytes: Option<u64>,
    ) -> Result<u64, SshError> {
        let limit = max_bytes.filter(|v| *v >= 1).unwrap_or(SFTP_DEFAULT_MAX);
        let sftp = self.open_sftp_channel().await?;
        let mut file = tokio::time::timeout(SFTP_STAGE_TIMEOUT, sftp.open(&remote_path))
            .await
            .map_err(|_| err(format!("sftp: open {remote_path} timeout")))?
            .map_err(|e| err(format!("sftp: open {remote_path}: {e}")))?;
        use tokio::io::AsyncReadExt;
        let mut buf: Vec<u8> = Vec::new();
        let mut chunk = vec![0u8; SFTP_READ_CHUNK];
        loop {
            let n = tokio::time::timeout(SFTP_IO_TIMEOUT, file.read(&mut chunk))
                .await
                .map_err(|_| err(format!("sftp: read {remote_path} timeout")))?
                .map_err(|e| err(format!("sftp: read: {e}")))?;
            if n == 0 {
                break;
            }
            if buf.len() as u64 + n as u64 > limit {
                return Err(err(format!(
                    "sftp: {remote_path} 超过大小上限 {} 字节",
                    limit
                )));
            }
            buf.extend_from_slice(&chunk[..n]);
        }
        std::fs::write(&local_path, &buf).map_err(|e| {
            err(format!("sftp: 写本地 {} 失败: {e}", local_path))
        })?;
        Ok(buf.len() as u64)
    }

    /// E4：上传本地文件到远端路径（对称 sftp_download：本地读出 → 流式写入，
    /// maxBytes 上限默认 16MB，读前先查文件大小防止内存失控）。返回上传字节数。
    /// localPath 用 Kotlin 侧绝对路径。
    pub async fn sftp_upload(
        &self,
        remote_path: String,
        local_path: String,
        max_bytes: Option<u64>,
    ) -> Result<u64, SshError> {
        let limit = max_bytes.filter(|v| *v >= 1).unwrap_or(SFTP_DEFAULT_MAX);
        let md = std::fs::metadata(&local_path)
            .map_err(|e| err(format!("sftp: 读本地 {} 失败: {e}", local_path)))?;
        if md.is_dir() {
            return Err(err(format!(
                "sftp: 本地 {local_path} 是目录（仅支持单文件上传）"
            )));
        }
        if md.len() > limit {
            return Err(err(format!(
                "sftp: {local_path} 大小 {}B 超过上传上限 {} 字节",
                md.len(),
                limit
            )));
        }
        let data = std::fs::read(&local_path)
            .map_err(|e| err(format!("sftp: 读本地 {} 失败: {e}", local_path)))?;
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
        .map_err(|_| err(format!("sftp: open {remote_path} timeout")))?
        .map_err(|e| err(format!("sftp: open {remote_path}: {e}")))?;
        use tokio::io::AsyncWriteExt;
        // 64KB 分块写入（对齐下载读取块长，避免单包超大）
        for chunk in data.chunks(SFTP_READ_CHUNK) {
            tokio::time::timeout(SFTP_IO_TIMEOUT, file.write_all(chunk))
                .await
                .map_err(|_| err(format!("sftp: write {remote_path} timeout")))?
                .map_err(|e| err(format!("sftp: write: {e}")))?;
        }
        tokio::time::timeout(SFTP_IO_TIMEOUT, file.flush())
            .await
            .map_err(|_| err(format!("sftp: flush {remote_path} timeout")))?
            .map_err(|e| err(format!("sftp: flush: {e}")))?;
        Ok(data.len() as u64)
    }

    // ------------------------------------------------------------------
    // C-01：流式下载/上传（可续传 + 进度 + 取消）
    // ------------------------------------------------------------------

    /// 远端文件大小；stat 失败返回 None（大小未知不阻断传输，只是进度条退化为不确定）
    async fn remote_size(sftp: &SftpSession, path: &str) -> Option<u64> {
        match tokio::time::timeout(SFTP_STAGE_TIMEOUT, sftp.metadata(path)).await {
            Ok(Ok(md)) => md.size,
            _ => None,
        }
    }

    /// 流式下载到 `<local>.part`，完成后原子改名落 `local`。
    /// `resume=true` 时按 `.part` 现有长度 seek 续传；`transfer_id` 用于[sftp_transfer_cancel]。
    #[allow(clippy::too_many_arguments)]
    pub async fn sftp_download_resumable(
        &self,
        transfer_id: String,
        remote_path: String,
        local_path: String,
        max_bytes: Option<u64>,
        resume: bool,
        progress: &dyn SftpProgressCallback,
    ) -> Result<SftpTransferOutcome, SshError> {
        use easyssh_mobile_core::sftp_xfer::{self, XferOpts};
        let limit = max_bytes
            .filter(|v| *v >= 1)
            .unwrap_or(sftp_xfer::MAX_FILE_BYTES);
        let part = format!("{local_path}{}", sftp_xfer::PART_SUFFIX);
        let guard = register_cancel(&transfer_id);
        let sftp = self.open_sftp_channel().await?;
        let total = sftp_xfer::remote_size(&sftp, &remote_path, SFTP_STAGE_TIMEOUT)
            .await
            .unwrap_or(0);
        let offset = sftp_xfer::resume_offset(&part, total, resume);
        if total > 0 && offset == total {
            // 半成品已完整（上次改名失败）：直接收尾
            std::fs::rename(&part, &local_path)
                .map_err(|e| err(format!("sftp: 改名 {part} → {local_path} 失败: {e}")))?;
            progress.on_progress(total, total);
            drop(guard);
            return Ok(SftpTransferOutcome {
                bytes: 0,
                total,
                resumed_from: offset,
                path: local_path,
            });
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
        let sink = |got: u64, tot: u64| progress.on_progress(got, tot);
        let r = sftp_xfer::download(&sftp, &remote_path, opts, SFTP_STAGE_TIMEOUT, &sink)
            .await
            .map_err(err)?;
        drop(guard);
        alog(&format!(
            "sftp: download {remote_path} bytes={} resume_from={}",
            r.bytes, r.resumed_from
        ));
        Ok(SftpTransferOutcome {
            bytes: r.bytes,
            total: r.total,
            resumed_from: r.resumed_from,
            path: r.path,
        })
    }

    /// 流式上传（可续传）：远端已有大小 < 本地大小时从该偏移 seek 续写，否则从头写。
    #[allow(clippy::too_many_arguments)]
    pub async fn sftp_upload_resumable(
        &self,
        transfer_id: String,
        remote_path: String,
        local_path: String,
        max_bytes: Option<u64>,
        resume: bool,
        progress: &dyn SftpProgressCallback,
    ) -> Result<SftpTransferOutcome, SshError> {
        use easyssh_mobile_core::sftp_xfer::{self, XferOpts};
        let limit = max_bytes
            .filter(|v| *v >= 1)
            .unwrap_or(sftp_xfer::MAX_FILE_BYTES);
        let md = std::fs::metadata(&local_path)
            .map_err(|e| err(format!("sftp: 读本地 {local_path} 失败: {e}")))?;
        if md.is_dir() {
            return Err(err(format!(
                "sftp: 本地 {local_path} 是目录（单文件上传请先打包或用整目录上传）"
            )));
        }
        let total = md.len();
        if total > limit {
            return Err(err(format!(
                "sftp: {local_path} 大小 {total}B 超过上传上限 {limit}B"
            )));
        }
        let guard = register_cancel(&transfer_id);
        let sftp = self.open_sftp_channel().await?;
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
            progress.on_progress(total, total);
            drop(guard);
            return Ok(SftpTransferOutcome {
                bytes: 0,
                total,
                resumed_from: offset,
                path: remote_path,
            });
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
        let sink = |got: u64, tot: u64| progress.on_progress(got, tot);
        let r = sftp_xfer::upload(
            &sftp,
            &remote_path,
            &local_path,
            opts,
            SFTP_STAGE_TIMEOUT,
            &sink,
        )
        .await
        .map_err(err)?;
        drop(guard);
        alog(&format!(
            "sftp: upload {local_path} -> {remote_path} bytes={} resume_from={}",
            r.bytes, r.resumed_from
        ));
        Ok(SftpTransferOutcome {
            bytes: r.bytes,
            total: r.total,
            resumed_from: r.resumed_from,
            path: r.path,
        })
    }
    // ------------------------------------------------------------------
    // E5 SFTP 补齐：mkdir/rename/remove/stat/download_dir
    // （移植 crates/easyssh-ohos/src/lib.rs 同名逻辑 ← 桌面版 src-tauri/src/sftp.rs；
    //   与上面 ls/download/upload 同一模型：每次操作 open_sftp_channel()，
    //   SFTP 协议调用全部 SFTP_*_TIMEOUT 超时包裹。）
    // ------------------------------------------------------------------

    /// E5：新建远端目录（sftp mkdir，父目录须已存在——同桌面版 mkdir 语义）。
    pub async fn sftp_mkdir(&self, path: String) -> Result<(), SshError> {
        let sftp = self.open_sftp_channel().await?;
        tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.create_dir(&path))
            .await
            .map_err(|_| err(format!("sftp: mkdir {path} 超时({SFTP_IO_TIMEOUT:?})")))?
            .map_err(|e| err(format!("sftp: 新建目录失败: {e}")))?;
        Ok(())
    }

    /// E5：远端重命名（sftp rename；oldPath/newPath 均为远端绝对或相对路径）。
    pub async fn sftp_rename(&self, old_path: String, new_path: String) -> Result<(), SshError> {
        let sftp = self.open_sftp_channel().await?;
        tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.rename(&old_path, &new_path))
            .await
            .map_err(|_| err(format!("sftp: rename {old_path}→{new_path} 超时({SFTP_IO_TIMEOUT:?})")))?
            .map_err(|e| err(format!("sftp: 重命名失败: {e}")))?;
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

    /// E5：统一删除入口（Kotlin: sftpRemove(session, path, recursive?)）。
    /// - 文件 → remove_file；
    /// - 目录 → recursive=true 时深度优先递归删除（桌面版 sftp:remove 语义）；
    ///   recursive 缺省/false 时仅删空目录（非空返回明确错误）。
    pub async fn sftp_remove(&self, path: String, recursive: Option<bool>) -> Result<(), SshError> {
        let sftp = self.open_sftp_channel().await?;
        let md = tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.metadata(&path))
            .await
            .map_err(|_| err(format!("sftp: stat {path} 超时")))?
            .map_err(|e| err(format!("sftp: 读取信息失败: {e}")))?;
        if md.is_dir() {
            if recursive.unwrap_or(false) {
                Self::remove_recursive(&sftp, &path)
                    .await
                    .map_err(|e| err(e))?;
                return Ok(());
            }
            // 非空判定：read_dir 过滤 ./.. 后有残留即非空（ReadDir 为流式迭代器，
            // 消费式 for 遍历，非空即提前退出）
            let entries = tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.read_dir(&path))
                .await
                .map_err(|_| err(format!("sftp: read_dir {path} 超时")))?
                .map_err(|e| err(format!("sftp: 读取目录失败: {e}")))?;
            let mut has_children = false;
            for e in entries {
                let name = e.file_name();
                if name != "." && name != ".." {
                    has_children = true;
                    break;
                }
            }
            if has_children {
                return Err(err(format!(
                    "sftp: 目录 {path} 非空（recursive=true 可递归删除）"
                )));
            }
            tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.remove_dir(&path))
                .await
                .map_err(|_| err(format!("sftp: rmdir {path} 超时")))?
                .map_err(|e| err(format!("sftp: 删除目录失败: {e}")))?;
            Ok(())
        } else {
            tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.remove_file(&path))
                .await
                .map_err(|_| err(format!("sftp: remove {path} 超时")))?
                .map_err(|e| err(format!("sftp: 删除失败: {e}")))?;
            Ok(())
        }
    }

    /// E5：远端 stat（Kotlin: sftpStat(session, path)）。
    /// 返回 JSON {path,isDir,isSymlink,size,mtime,atime,perms,permsOctal,uid,gid}；
    /// perms 为 u32 十进制，permsOctal 为 "0o100644" 风格字符串（UI 直接展示 rwx 需自行换算）。
    pub async fn sftp_stat(&self, path: String) -> Result<String, SshError> {
        let sftp = self.open_sftp_channel().await?;
        let md = tokio::time::timeout(SFTP_IO_TIMEOUT, sftp.metadata(&path))
            .await
            .map_err(|_| err(format!("sftp: stat {path} 超时")))?
            .map_err(|e| err(format!("sftp: 读取信息失败: {e}")))?;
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

    /// E5：整目录递归下载（Kotlin: sftpDownloadDir(session, remoteDir, localDir, maxFileBytes?)）。
    /// 显式栈遍历远端目录（防递归失控：深度>40 停止下钻、总条目>20000 截断并
    /// 标记 truncated），逐文件复用单文件流式读通道（同一 SftpSession，64KB 块，
    /// maxFileBytes 默认 16MB/文件），本地按远端相对层级 create_dir_all+write 落盘。
    /// 单文件失败不中断整体（记入 failed 数组）。
    /// 返回 JSON {remoteDir,localDir,files,dirs,bytes,failed:[{path,error}],truncated}。
    pub async fn sftp_download_dir(
        &self,
        remote_dir: String,
        local_dir: String,
        max_file_bytes: Option<u64>,
    ) -> Result<String, SshError> {
        const MAX_DEPTH: u32 = 40;
        const MAX_ENTRIES: u64 = 20_000;
        let limit = max_file_bytes.filter(|v| *v >= 1).unwrap_or(SFTP_DEFAULT_MAX);

        let sftp = self.open_sftp_channel().await?;
        std::fs::create_dir_all(&local_dir)
            .map_err(|e| err(format!("sftp: 创建本地目录 {local_dir} 失败: {e}")))?;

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
                // 单文件下载（复用流式读 + 上限模式）
                match download_file_stream(&sftp, &child_remote, &child_local, limit).await {
                    Ok(n) => {
                        files += 1;
                        bytes_total += n;
                    }
                    Err(e) => {
                        failed.push(serde_json::json!({"path": child_remote, "error": e}));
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

/// E4 顶层入口（Kotlin: sftpLs(session, path)）
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_ls(session: Arc<SshSession>, remote_path: String) -> Result<String, SshError> {
    session.sftp_ls(remote_path).await
}

/// E4 顶层入口（Kotlin: sftpDownload(session, remote, local, maxBytes)）
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_download(
    session: Arc<SshSession>,
    remote_path: String,
    local_path: String,
    max_bytes: Option<u64>,
) -> Result<u64, SshError> {
    session
        .sftp_download(remote_path, local_path, max_bytes)
        .await
}

/// T1 顶层入口（Kotlin: sftpUpload(session, remote, local, maxBytes)）
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_upload(
    session: Arc<SshSession>,
    remote_path: String,
    local_path: String,
    max_bytes: Option<u64>,
) -> Result<u64, SshError> {
    session
        .sftp_upload(remote_path, local_path, max_bytes)
        .await
}

/// C-01 顶层入口（Kotlin: `sftpDownloadResumable(transferId, session, remote, local, maxBytes?, resume, cb)`）
/// 流式 + 断点续传 + 进度；`transferId` 供 `sftpTransferCancel` 暂停（保留 `.part`）。
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_download_resumable(
    transfer_id: String,
    session: Arc<SshSession>,
    remote_path: String,
    local_path: String,
    max_bytes: Option<u64>,
    resume: bool,
    on_progress: Box<dyn SftpProgressCallback>,
) -> Result<SftpTransferOutcome, SshError> {
    session
        .sftp_download_resumable(
            transfer_id,
            remote_path,
            local_path,
            max_bytes,
            resume,
            on_progress.as_ref(),
        )
        .await
}

/// C-01 顶层入口（Kotlin: `sftpUploadResumable(...)`）：流式 + 续传 + 进度。
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_upload_resumable(
    transfer_id: String,
    session: Arc<SshSession>,
    remote_path: String,
    local_path: String,
    max_bytes: Option<u64>,
    resume: bool,
    on_progress: Box<dyn SftpProgressCallback>,
) -> Result<SftpTransferOutcome, SshError> {
    session
        .sftp_upload_resumable(
            transfer_id,
            remote_path,
            local_path,
            max_bytes,
            resume,
            on_progress.as_ref(),
        )
        .await
}

/// E5 顶层入口（Kotlin: sftpMkdir(session, path)）
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_mkdir(session: Arc<SshSession>, path: String) -> Result<(), SshError> {
    session.sftp_mkdir(path).await
}

/// E5 顶层入口（Kotlin: sftpRename(session, oldPath, newPath)）
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_rename(
    session: Arc<SshSession>,
    old_path: String,
    new_path: String,
) -> Result<(), SshError> {
    session.sftp_rename(old_path, new_path).await
}

/// E5 顶层入口（Kotlin: sftpRemove(session, path, recursive?)；
/// 目录缺省只删空目录，recursive=true 递归删除）
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_remove(
    session: Arc<SshSession>,
    path: String,
    recursive: Option<bool>,
) -> Result<(), SshError> {
    session.sftp_remove(path, recursive).await
}

/// E5 顶层入口（Kotlin: sftpStat(session, path)）→ JSON 文本
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_stat(session: Arc<SshSession>, path: String) -> Result<String, SshError> {
    session.sftp_stat(path).await
}

/// E5 顶层入口（Kotlin: sftpDownloadDir(session, remoteDir, localDir, maxFileBytes?)）
/// → JSON 文本 {remoteDir,localDir,files,dirs,bytes,failed,truncated}
#[uniffi::export(async_runtime = "tokio")]
pub async fn sftp_download_dir(
    session: Arc<SshSession>,
    remote_dir: String,
    local_dir: String,
    max_file_bytes: Option<u64>,
) -> Result<String, SshError> {
    session
        .sftp_download_dir(remote_dir, local_dir, max_file_bytes)
        .await
}
