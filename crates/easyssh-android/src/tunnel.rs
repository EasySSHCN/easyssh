//! 2.3 网关模式数据面（loopback 隧道，全部在 Rust uniffi crate 内部，Kotlin 零网络职责）。
//! 移植自 crates/easyssh-ohos/src/tunnel.rs（NAPI → UniFFI 改造）。
//!
//! 业务流：登录网关（长期 token → 600s 短期 JWT）→ WSS /tunnel/<resource_id> 升级
//! （Authorization: Bearer 头）→ 本地 TcpListener 127.0.0.1:<ephemeral> →
//! accept 后 TCP ↔ WSS Binary 双向泵（32KB 切块）。russh 流量经本地端口进隧道，
//! 网关侧按 resource_id 解析后端（注册表型资源为 direct TCP 透传，tunnel.rs 实读确认）。
//!
//! 协议实读依据（easyssh-gateway）：
//! - auth.rs login：token 直登校验已签发 JWT，无效/过期 → 401 {"code":"auth_placeholder_denied"}；
//!   成功 → {"token": <JWT>, "expires_in": 600}（重签短期会话，无需重复填写长期 token）。
//! - tunnel.rs /tunnel/:resource_id：auth_guard 仅认 Bearer 头；WS Binary 帧 = SSH 字节流
//!   透传（无分帧头）；Text 帧忽略；Close = 会话结束。
//!
//! 错误分类（错误消息固定前缀，供 Kotlin 驱动 2.1 生命周期策略）：
//!   GW_ARG / GW_TIMEOUT / GW_UNREACHABLE（有限重试 3 次）/ GW_AUTH_DENIED（立即停止重连）
//!   GW_OTP_REQUIRED / GW_RESOURCE / GW_BACKEND / GW_TLS（自签证书校验失败时明确上报）
//!
//! Windows 协议预检（2026-12-03）：POST https://easyssh.cn/api/auth/login 200 换 600s JWT ✔；
//! wss://easyssh.cn/tunnel/ssh-la01 升级 Open ✔；首帧 "SSH-2.0-OpenSSH_8.0" ✔。

use std::sync::{Arc, OnceLock};
use std::time::Duration;

use base64::Engine as _;
use futures_util::{SinkExt, StreamExt};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};

use crate::SshError;

const GW_UA: &str = "EasySSH-Android/5.21.0";
const LOGIN_HTTP_LIMIT: usize = 256 * 1024;
const PUMP_CHUNK: usize = 32 * 1024; // 16-64KB 切块规格取中值
const ACCEPT_WINDOW: Duration = Duration::from_secs(60); // russh 未连入则关隧道防泄漏

/// sshConnectViaGateway 返回：本地回环隧道端口 + 状态（Kotlin 记录对象）。
#[derive(uniffi::Record)]
pub struct GatewayTunnel {
    /// 127.0.0.1 上的本地端口，russh 以 sshConnect("127.0.0.1", localPort, ...) 接入。
    pub local_port: u32,
    /// "ready" / 失败前的阶段性状态（预留）。
    pub status: String,
}

struct GwBase {
    tls: bool,
    host: String,
    port: u16,
}

fn parse_gw_base(base: &str) -> Option<GwBase> {
    let s = base.trim();
    if s.is_empty() {
        return None;
    }
    let (tls, rest) = if let Some(r) = s.strip_prefix("https://") {
        (true, r)
    } else if let Some(r) = s.strip_prefix("http://") {
        (false, r)
    } else {
        (true, s)
    };
    let hostport = rest.split('/').next().unwrap_or("").trim();
    if hostport.is_empty() {
        return None;
    }
    let default_port: u16 = if tls { 443 } else { 80 };
    let (host, port) = if let Some(inner) = hostport.strip_prefix('[') {
        // [v6]:port
        let idx = inner.find(']')?;
        let h = &inner[..idx];
        let after = &inner[idx + 1..];
        let p = after
            .strip_prefix(':')
            .and_then(|x| x.parse::<u16>().ok())
            .unwrap_or(default_port);
        (h.to_string(), p)
    } else {
        match hostport.rfind(':') {
            Some(i) => match hostport[i + 1..].parse::<u16>() {
                Ok(p) => (hostport[..i].to_string(), p),
                Err(_) => (hostport.to_string(), default_port),
            },
            None => (hostport.to_string(), default_port),
        }
    };
    if host.is_empty() {
        return None;
    }
    Some(GwBase { tls, host, port })
}

fn gw_err(msg: impl Into<String>) -> SshError {
    SshError::Ssh { msg: msg.into() }
}

fn urlencode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char)
            }
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

// ---------------- TLS（rustls + webpki-roots，进程级单例，与 WSS 共用同一 ClientConfig） ----------------

static TLS_CONF: OnceLock<Arc<rustls::ClientConfig>> = OnceLock::new();

fn tls_conf() -> Arc<rustls::ClientConfig> {
    Arc::clone(TLS_CONF.get_or_init(|| {
        let provider = Arc::new(rustls::crypto::ring::default_provider());
        let builder = rustls::ClientConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .expect("rustls protocol versions");
        let mut roots = rustls::RootCertStore::empty();
        roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
        Arc::new(builder.with_root_certificates(roots).with_no_client_auth())
    }))
}

// ---------------- 网关登录（POST /api/auth/login，HTTP/1.1 手写，rustls 明文/加密双路） ----------------

fn find_sub(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len()).position(|w| w == needle)
}

fn decode_chunked(body: &[u8]) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let mut i = 0usize;
    loop {
        let line_end = find_sub(&body[i..], b"\r\n")? + i;
        let size_str = std::str::from_utf8(&body[i..line_end]).ok()?;
        let size =
            usize::from_str_radix(size_str.trim().split(';').next()?.trim(), 16).ok()?;
        i = line_end + 2;
        if size == 0 {
            return Some(out);
        }
        if i + size + 2 > body.len() {
            return None;
        }
        out.extend_from_slice(&body[i..i + size]);
        i += size + 2;
    }
}

/// 解析登录 HTTP 响应 → 短期 JWT 或 GW_* 分类错误。
fn parse_login_response(raw: &[u8]) -> Result<String, String> {
    let split = find_sub(raw, b"\r\n\r\n")
        .ok_or_else(|| "GW_HTTP|登录响应缺少头部分隔".to_string())?;
    let head = std::str::from_utf8(&raw[..split]).unwrap_or("");
    let body = &raw[split + 4..];
    let status = head
        .lines()
        .next()
        .and_then(|l| l.split_whitespace().nth(1))
        .and_then(|s| s.parse::<u16>().ok())
        .ok_or_else(|| "GW_HTTP|登录响应状态行无效".to_string())?;

    let lower_head = head.to_lowercase();
    let body: Vec<u8> = if lower_head.contains("transfer-encoding:") && lower_head.contains("chunked") {
        decode_chunked(body).ok_or_else(|| "GW_HTTP|chunked 登录响应不完整".to_string())?
    } else if let Some(cl_line) = head
        .lines()
        .find(|l| l.to_lowercase().starts_with("content-length:"))
    {
        let cl: usize = cl_line
            .split(':')
            .nth(1)
            .and_then(|v| v.trim().parse().ok())
            .unwrap_or(body.len());
        let cl = cl.min(body.len());
        body[..cl].to_vec()
    } else {
        body.to_vec()
    };

    let text = String::from_utf8_lossy(&body).to_string();
    let v: serde_json::Value =
        serde_json::from_str(&text).unwrap_or(serde_json::Value::Null);

    if status == 200 {
        if let Some(tok) = v.get("token").and_then(|t| t.as_str()) {
            if !tok.is_empty() {
                return Ok(tok.to_string());
            }
        }
        return Err("GW_HTTP|登录 200 但响应缺少 token 字段".into());
    }

    let code = v.get("code").and_then(|c| c.as_str()).unwrap_or("");
    let msg = v
        .get("message")
        .and_then(|m| m.as_str())
        .unwrap_or("")
        .to_string();
    match (status, code) {
        (401 | 403, "otp_required") => Err("GW_OTP_REQUIRED|网关要求 OTP 二次认证".into()),
        (401 | 403, _) => Err(format!(
            "GW_AUTH_DENIED|Token 无效或已过期{}{}",
            if msg.is_empty() { "" } else { "：" },
            msg
        )),
        (404, _) => Err(format!(
            "GW_RESOURCE|资源不存在{}{}",
            if msg.is_empty() { "" } else { "：" },
            msg
        )),
        (502 | 504, _) => Err(format!("GW_BACKEND|网关侧错误 HTTP {status}: {msg}")),
        (_, "resource_not_found") => Err("GW_RESOURCE|资源不存在（resource_not_found）".into()),
        _ => Err(format!("GW_HTTP|登录失败 HTTP {status}: {msg}")),
    }
}

async fn http_login_over<S>(mut io: S, hostport: &str, long_token: &str, resource_id: &str) -> Result<String, String>
where
    S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin,
{
    let payload = serde_json::json!({
        "token": long_token.trim(),
        "resource_id": resource_id.trim()
    })
    .to_string();
    let req = format!(
        "POST /api/auth/login HTTP/1.1\r\nHost: {hostport}\r\nContent-Type: application/json\r\nUser-Agent: {GW_UA}\r\nAccept: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
        payload.len(),
        payload
    );
    io.write_all(req.as_bytes())
        .await
        .map_err(|e| format!("GW_UNREACHABLE|发送登录请求失败: {e}"))?;
    let mut raw = Vec::with_capacity(4096);
    let mut buf = [0u8; 4096];
    loop {
        let n = io
            .read(&mut buf)
            .await
            .map_err(|e| format!("GW_HTTP|读取登录响应失败: {e}"))?;
        if n == 0 {
            break;
        }
        raw.extend_from_slice(&buf[..n]);
        if raw.len() > LOGIN_HTTP_LIMIT {
            return Err("GW_HTTP|登录响应过大".into());
        }
    }
    parse_login_response(&raw)
}

async fn gw_login(base: &GwBase, long_token: &str, resource_id: &str) -> Result<String, String> {
    let hostport = format!("{}:{}", base.host, base.port);
    let addr = tokio::net::lookup_host((base.host.as_str(), base.port))
        .await
        .map_err(|e| format!("GW_UNREACHABLE|DNS 解析 {hostport} 失败: {e}"))?
        .next()
        .ok_or_else(|| "GW_UNREACHABLE|DNS 无可用地址".to_string())?;
    let tcp = TcpStream::connect(addr)
        .await
        .map_err(|e| format!("GW_UNREACHABLE|TCP 连接 {addr} 失败: {e}"))?;
    let _ = tcp.set_nodelay(true);
    if !base.tls {
        return http_login_over(tcp, &hostport, long_token, resource_id).await;
    }
    let connector = tokio_rustls::TlsConnector::from(tls_conf());
    let server_name = rustls::pki_types::ServerName::try_from(base.host.clone())
        .map_err(|_| format!("GW_TLS|无效 TLS 主机名 {}", base.host))?;
    let tls = connector
        .connect(server_name, tcp)
        .await
        .map_err(|e| {
            let s = e.to_string();
            let ls = s.to_lowercase();
            if ls.contains("certificate") || ls.contains("alert") || ls.contains("tls") {
                format!("GW_TLS|TLS 校验失败（自签证书请在网关侧配置有效证书）: {s}")
            } else {
                format!("GW_UNREACHABLE|TLS 握手失败: {s}")
            }
        })?;
    http_login_over(tls, &hostport, long_token, resource_id).await
}

// ---------------- WSS 升级 + 双向泵 ----------------

fn classify_ws_error(e: &tokio_tungstenite::tungstenite::Error) -> String {
    use tokio_tungstenite::tungstenite::error::Error as WsError;
    match e {
        WsError::Http(resp) => {
            let st = resp.status().as_u16();
            match st {
                401 | 403 => {
                    "GW_AUTH_DENIED|WSS 升级被拒（短期 JWT 无效/过期或角色无权）".to_string()
                }
                404 => "GW_RESOURCE|资源不存在（HTTP 404）".to_string(),
                502 | 504 => format!("GW_BACKEND|网关连接后端失败（HTTP {st}）"),
                _ => format!("GW_TUNNEL|WSS 升级失败 HTTP {st}"),
            }
        }
        other => {
            let s = other.to_string();
            let ls = s.to_lowercase();
            if ls.contains("certificate") || ls.contains("alert") || ls.contains("tls") {
                format!("GW_TLS|TLS 校验失败: {s}")
            } else {
                format!("GW_UNREACHABLE|WSS 连接失败: {s}")
            }
        }
    }
}

async fn pump_tunnel(tcp: TcpStream, ws: WebSocketStream<MaybeTlsStream<TcpStream>>) {
    let (mut ws_tx, mut ws_rx) = ws.split();
    let (mut tcp_r, mut tcp_w) = tokio::io::split(tcp);

    // 下行：WSS Binary → TCP（SSH 字节流透传；Text 忽略；Close 结束）
    let down = async move {
        while let Some(msg) = ws_rx.next().await {
            match msg {
                Ok(Message::Binary(b)) => {
                    if tcp_w.write_all(&b).await.is_err() {
                        break;
                    }
                }
                Ok(Message::Close(_)) => break,
                Ok(_) => {}
                Err(_) => break,
            }
        }
        let _ = tcp_w.shutdown().await;
    };

    // 上行：TCP → WSS Binary（32KB 切块）
    let up = async move {
        let mut buf = vec![0u8; PUMP_CHUNK];
        loop {
            match tcp_r.read(&mut buf).await {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    if ws_tx.send(Message::Binary(buf[..n].to_vec())).await.is_err() {
                        break;
                    }
                }
            }
        }
        let _ = ws_tx.close().await;
    };

    tokio::join!(down, up);
}

/// 2.3 主入口：网关模式 loopback 隧道。
/// sshUser 必填；sshPassword/sshKey 至少一个非空（口令认证或私钥认证，由后续
/// sshConnect("127.0.0.1", localPort, ...) 阶段消费——隧道阶段仅做参数面校验）。
/// 成功返回 {localPort, status}；失败按 GW_* 前缀分类抛错。
#[uniffi::export]
pub async fn ssh_connect_via_gateway(
    gateway_base: String,
    long_token: String,
    resource_id: String,
    ssh_user: Option<String>,
    ssh_password: Option<String>,
    timeout_ms: Option<u32>,
    ssh_key: Option<String>,
) -> Result<GatewayTunnel, SshError> {
    // 参数面：ssh_user 必填；凭据 = 口令或私钥文本二选一（russh 认证在 SshSession 连接时进行）
    if ssh_user.map(|u| u.trim().is_empty()).unwrap_or(true) {
        return Err(gw_err("GW_ARG|sshUser 不能为空"));
    }
    let has_pass = ssh_password.as_deref().map(|p| !p.is_empty()).unwrap_or(false);
    let has_key = ssh_key.as_deref().map(|k| !k.trim().is_empty()).unwrap_or(false);
    if !has_pass && !has_key {
        return Err(gw_err("GW_ARG|sshPassword 与 sshKey 至少提供一个"));
    }
    let rid = resource_id.trim().to_string();
    if rid.is_empty() {
        return Err(gw_err("GW_ARG|resourceId 不能为空"));
    }
    let base = parse_gw_base(&gateway_base)
        .ok_or_else(|| gw_err("GW_ARG|网关地址无效（示例 https://easyssh.cn）"))?;
    let long_token_trim = long_token.trim().to_string();
    if long_token_trim.is_empty() {
        return Err(gw_err("GW_ARG|长期 Token 不能为空"));
    }
    let timeout = Duration::from_millis(timeout_ms.unwrap_or(20000) as u64);

    // ① 登录换短期 JWT
    let jwt = tokio::time::timeout(timeout, gw_login(&base, &long_token_trim, &rid))
        .await
        .map_err(|_| gw_err(format!("GW_TIMEOUT|登录网关超时（{}ms）", timeout.as_millis())))?
        .map_err(gw_err)?;

    // ② WSS 升级（Bearer 头）。注意：必须用 IntoClientRequest 从 URL 生成标准 WS 请求
    //    （自动补 Host/Connection/Upgrade/Sec-WebSocket-Version/Sec-WebSocket-Key），
    //    再叠加 Authorization；裸 http::Request 直传不会补 WS 头，握手必败（实测踩坑）。
    let scheme = if base.tls { "wss" } else { "ws" };
    let url = format!("{scheme}://{}:{}/tunnel/{}", base.host, base.port, urlencode(&rid));
    let mut req = url
        .into_client_request()
        .map_err(|e| gw_err(format!("GW_ARG|构造 WSS 请求失败: {e}")))?;
    {
        use tokio_tungstenite::tungstenite::http::HeaderValue;
        let headers = req.headers_mut();
        let auth = HeaderValue::from_str(&format!("Bearer {jwt}"))
            .map_err(|e| gw_err(format!("GW_ARG|Authorization 头非法: {e}")))?;
        headers.insert("Authorization", auth);
        let ua = HeaderValue::from_str(GW_UA)
            .map_err(|e| gw_err(format!("GW_ARG|User-Agent 头非法: {e}")))?;
        headers.insert("User-Agent", ua);
    }
    let connector = if base.tls {
        tokio_tungstenite::Connector::Rustls(tls_conf())
    } else {
        tokio_tungstenite::Connector::Plain
    };
    let ws_fut = tokio_tungstenite::connect_async_tls_with_config(req, None, false, Some(connector));
    let (ws, _resp) = tokio::time::timeout(timeout, ws_fut)
        .await
        .map_err(|_| gw_err(format!("GW_TIMEOUT|WSS 升级超时（{}ms）", timeout.as_millis())))?
        .map_err(|e| gw_err(classify_ws_error(&e)))?;

    // ③ 本地 listener（ephemeral 端口）
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
        .await
        .map_err(|e| gw_err(format!("GW_TUNNEL|本地监听失败: {e}")))?;
    let local_port = listener
        .local_addr()
        .map_err(|e| gw_err(format!("GW_TUNNEL|本地端口读取失败: {e}")))?
        .port();

    // ④ accept 一个连接后双向泵；60s 无 SSH 连入则关隧道防泄漏
    tokio::spawn(async move {
        let accept = tokio::time::timeout(ACCEPT_WINDOW, listener.accept()).await;
        match accept {
            Ok(Ok((tcp, _peer))) => {
                let _ = tcp.set_nodelay(true);
                pump_tunnel(tcp, ws).await;
            }
            _ => {
                // 超时/accept 失败：显式 Close 并释放
                let (mut tx, mut rx) = ws.split();
                let _ = tx.close().await;
                while let Some(m) = rx.next().await {
                    if m.is_err() || matches!(m, Ok(Message::Close(_))) {
                        break;
                    }
                }
            }
        }
    });

    // ⑤ 返回给 Kotlin
    Ok(GatewayTunnel {
        local_port: local_port as u32,
        status: "ready".to_string(),
    })
}

// B64 保留：与 SshSession 数据面同栈（如后续隧道层需要内联编码）。
#[allow(dead_code)]
fn _keep_b64(b: &[u8]) -> String {
    use base64::engine::general_purpose::STANDARD as B64;
    B64.encode(b)
}
