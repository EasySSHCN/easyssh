/* EasySSH v5.4/§1.2③ Phase 1：本机 SSH Agent（Windows OpenSSH 命名管道）公钥认证
 *
 * 设计稿：docs/design/ssh-agent-forward-design.md（§3.1 客户端 Agent 认证 / §5 Phase 1）
 * 范围：**只做本机 agent 的列 key + 签名认证**；agent 转发（auth-agent@openssh.com
 * 反向 channel → copy_bidirectional）属 Phase 2，本模块不含。
 *
 * 用到的 russh / russh-keys 0.45 API（均已对照本地 registry 源码核实，非凭印象）：
 * - russh-keys-0.45.0/src/agent/client.rs:15   struct AgentClient<S: AsyncRead + AsyncWrite>
 * - 同上 :21/:24   impl<S: AsyncRead + AsyncWrite + Unpin> AgentClient::connect(stream) -> Self
 * - 同上 :235      pub async fn request_identities(&mut self) -> Result<Vec<PublicKey>, Error>
 * - 同上 :252      `let _comment = r.read_string()?;`  ← **comment 被丢弃**
 *                  ⇒ 要拿 comment 必须自己再走一遍原始协议（见 raw_list_identities）
 * - 同上 :264      pub fn sign_request(self, &PublicKey, CryptoVec)
 *                  -> impl Future<Output = (Self, Result<CryptoVec, Error>)>
 *                  （返回的 CryptoVec 已是 SSH wire 的 `string signature`：u32 长度 + 类型串 + 签名字串）
 * - russh-0.45.0/src/client/mod.rs:378  pub async fn authenticate_future(user, key::PublicKey, S: auth::Signer)
 *                  -> (S, Result<bool, S::Error>)   ← 0.45 的"预签名/外部签名器"入口
 *                  （**0.45 没有 authenticate_publickey_from**，设计稿 §3.1 该名称在 0.45 不存在）
 * - russh-0.45.0/src/auth.rs:78  为 `AgentClient<R: AsyncRead+AsyncWrite+Unpin+Send+'static>`
 *                  提供 `Signer` 实现 ⇒ agent 客户端本身即可直接喂 authenticate_future
 * - russh-keys-0.45.0/src/key.rs:458  pub fn parse_public_key(blob, prefer_hash) -> Result<PublicKey, Error>
 * - russh-keys-0.45.0/src/key.rs:215  pub fn set_algorithm(&mut self, SignatureHash)（仅 RSA 生效，
 *                  其余类型是 no-op）
 * - russh-keys-0.45.0/src/lib.rs:251  PublicKeyBase64::public_key_bytes() -> Vec<u8>（完整 SSH wire 公钥 blob）
 * - tokio-1.54.1/src/net/windows/named_pipe.rs:2525
 *                  ClientOptions::open(addr) -> io::Result<NamedPipeClient>（同步；启用 tokio `net` feature 即可用，
 *                  本仓库 src-tauri/Cargo.toml 的 tokio 已含 `net`，**无需改 feature**）
 *
 * 协议常量：russh-keys 的 `agent::msg` 模块是私有的（agent/mod.rs:3 `mod msg;`），
 * 故此处按 draft-ietf-sshm-ssh-agent 自查一份常量（与 msg.rs:1-13 数值一致）。
 */
// 非 Windows（android/harmony）只保留桩函数，协议解析辅助会显得"未使用"——按平台收敛告警。
#![cfg_attr(not(windows), allow(dead_code))]

use std::fmt::Write as _;

#[cfg(windows)]
use russh_keys::key::SignatureHash;
#[cfg(windows)]
use russh_keys::PublicKeyBase64;

/// Windows OpenSSH agent 的命名管道路径（Win10 1809+ 系统自带，服务名 ssh-agent）
pub const PIPE_PATH: &str = r"\\.\pipe\openssh-ssh-agent";

// ---- agent 协议消息号（draft-ietf-sshm-ssh-agent；russh-keys msg.rs 私有，故本地定义）----
const MSG_FAILURE: u8 = 5;
const MSG_REQUEST_IDENTITIES: u8 = 11;
const MSG_IDENTITIES_ANSWER: u8 = 12;

/// agent 里的一条 identity：公钥 wire blob + 注释（comment 仅用于 UI/日志展示，不参与认证）
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AgentIdentity {
    /// SSH wire 格式公钥（即 `authorized_keys` 里 base64 解出来的那段字节）
    pub key_blob: Vec<u8>,
    /// agent 侧的 key 注释（可能为空串；非 UTF-8 时按 lossy 转换）
    pub comment: String,
}

impl AgentIdentity {
    /// 从"公钥 blob（密钥字符串的拼接）+ comment"直接构造（原始协议解析出的形态）。
    pub fn from_wire_parts(key_blob: &[u8], comment: &[u8]) -> Self {
        Self {
            key_blob: key_blob.to_vec(),
            comment: String::from_utf8_lossy(comment).into_owned(),
        }
    }
}

/// 最小 SSH-wire 读取器：只覆盖 agent 应答里出现的 u32 / string 两种元素。
struct WireReader<'a> {
    buf: &'a [u8],
    pos: usize,
}

impl<'a> WireReader<'a> {
    fn new(buf: &'a [u8]) -> Self {
        Self { buf, pos: 0 }
    }

    fn read_u8(&mut self) -> Result<u8, String> {
        let b = *self
            .buf
            .get(self.pos)
            .ok_or_else(|| format!("agent 应答被截断（偏移 {}，期望 1 字节）", self.pos))?;
        self.pos += 1;
        Ok(b)
    }

    fn read_u32(&mut self) -> Result<u32, String> {
        let end = self.pos + 4;
        let raw = self
            .buf
            .get(self.pos..end)
            .ok_or_else(|| format!("agent 应答被截断（偏移 {}，期望 4 字节）", self.pos))?;
        self.pos = end;
        Ok(u32::from_be_bytes([raw[0], raw[1], raw[2], raw[3]]))
    }

    fn read_string(&mut self) -> Result<&'a [u8], String> {
        let len = self.read_u32()? as usize;
        let end = self.pos + len;
        let s = self
            .buf
            .get(self.pos..end)
            .ok_or_else(|| format!("agent 应答被截断（偏移 {}，期望 {len} 字节）", self.pos))?;
        self.pos = end;
        Ok(s)
    }

    fn remaining(&self) -> usize {
        self.buf.len().saturating_sub(self.pos)
    }
}

/// 解析 `SSH_AGENT_IDENTITIES_ANSWER` 载荷（**不含外层 4 字节长度**）：
/// `byte 12 | uint32 nkeys | nkeys × (string key_blob, string comment)`
pub fn parse_identities_answer(payload: &[u8]) -> Result<Vec<AgentIdentity>, String> {
    let mut r = WireReader::new(payload);
    let typ = r.read_u8()?;
    match typ {
        MSG_IDENTITIES_ANSWER => {}
        MSG_FAILURE => return Err("agent 返回 SSH_AGENT_FAILURE（拒绝列举密钥）".into()),
        other => return Err(format!("未知 agent 应答类型 {other}（期望 {MSG_IDENTITIES_ANSWER}）")),
    }
    let n = r.read_u32()?;
    // 防御：key 数不可能超过剩余字节数（每条至少 8 字节 = 两个空 string 的长度前缀）
    if n as usize > r.remaining() / 8 {
        return Err(format!(
            "agent 应答声明的 key 数 {n} 与载荷长度不符（剩余 {} 字节）",
            r.remaining()
        ));
    }
    let mut out = Vec::with_capacity(n as usize);
    for i in 0..n {
        let blob = r.read_string().map_err(|e| format!("第 {i} 个 identity 的公钥: {e}"))?;
        let comment = r.read_string().map_err(|e| format!("第 {i} 个 identity 的注释: {e}"))?;
        out.push(AgentIdentity::from_wire_parts(blob, comment));
    }
    Ok(out)
}

/// 同一把 key 在 agent 里可能被加两次（注释不同）。按 key_blob 去重并保持 agent 顺序。
pub fn dedup_identities(ids: Vec<AgentIdentity>) -> Vec<AgentIdentity> {
    let mut out: Vec<AgentIdentity> = Vec::with_capacity(ids.len());
    for id in ids {
        if !out.iter().any(|e| e.key_blob == id.key_blob) {
            out.push(id);
        }
    }
    out
}

/// 把 identity 列表压成一行日志（**不打印 blob 内容**，只给类型 + 指纹，见设计稿 §4.5 日志脱敏）
#[cfg_attr(not(windows), allow(dead_code))]
fn summarize(ids: &[AgentIdentity]) -> String {
    let mut s = String::new();
    for (i, id) in ids.iter().enumerate() {
        if i > 0 {
            s.push_str(", ");
        }
        match russh_keys::key::parse_public_key(&id.key_blob, None) {
            Ok(k) => {
                let _ = write!(s, "{} SHA256:{}", k.name(), k.fingerprint());
            }
            Err(_) => s.push_str("<无法解析的公钥类型>"),
        }
    }
    s
}

// ============================ Windows 实现 ============================

#[cfg(windows)]
pub type LocalAgent =
    russh_keys::agent::client::AgentClient<tokio::net::windows::named_pipe::NamedPipeClient>;

/// 命名管道打开失败的统一文案（**必须带路径**，便于诊断"服务没起 / 名字不对"）。
fn pipe_open_error(path: &str, e: &std::io::Error) -> String {
    format!(
        "无法连接 SSH agent 命名管道 {path}: {e}；\
         请确认 Windows 服务 ssh-agent 已启动（管理员：sc config ssh-agent start=auto && sc start ssh-agent），\
         并用 ssh-add 载入私钥"
    )
}

/// 打开到 agent 命名管道的流（路径可注入，便于单测用不存在的管道验证错误文案）。
#[cfg(windows)]
pub(crate) fn open_agent_pipe(
    path: &str,
) -> Result<tokio::net::windows::named_pipe::NamedPipeClient, String> {
    use tokio::net::windows::named_pipe::ClientOptions;
    ClientOptions::new()
        .open(path)
        .map_err(|e| pipe_open_error(path, &e))
}

/// 打开到**指定** agent 命名管道的客户端（路径可注入：生产走 `PIPE_PATH`，单测走 mock 管道）。
/// 除路径外与 `connect_local_agent` 完全一致 ⇒ **生产行为不变**。
#[cfg(windows)]
pub fn connect_agent_at(path: &str) -> Result<LocalAgent, String> {
    let pipe = open_agent_pipe(path)?;
    Ok(russh_keys::agent::client::AgentClient::connect(pipe))
}

/// 连接本机 OpenSSH agent（默认管道 `PIPE_PATH`），返回可复用的 agent 客户端。
/// 底层是 tokio 命名管道流（实现 AsyncRead + AsyncWrite + Unpin + Send），
/// 直接满足 `AgentClient<S>` 与 `auth::Signer` 的 bound。
#[cfg(windows)]
pub async fn connect_local_agent() -> Result<LocalAgent, String> {
    connect_agent_at(PIPE_PATH)
}

/// 原始协议列举 identity（**为了拿 comment**：russh-keys 的 request_identities 丢弃了它，
/// 见 client.rs:252）。一请求一应答，无连接复用。
#[cfg(windows)]
async fn raw_list_identities_at(path: &str) -> Result<Vec<AgentIdentity>, String> {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let mut pipe = open_agent_pipe(path)?;
    // 请求帧：uint32 长度(=1) + byte 11
    let mut req = [0u8; 5];
    req[..4].copy_from_slice(&1u32.to_be_bytes());
    req[4] = MSG_REQUEST_IDENTITIES;
    pipe.write_all(&req)
        .await
        .map_err(|e| format!("向 agent 写入 REQUEST_IDENTITIES 失败: {e}"))?;
    pipe.flush()
        .await
        .map_err(|e| format!("向 agent 刷新写缓冲失败: {e}"))?;

    let mut len_buf = [0u8; 4];
    pipe.read_exact(&mut len_buf)
        .await
        .map_err(|e| format!("读取 agent 应答长度失败（管道 {path}）: {e}"))?;
    let len = u32::from_be_bytes(len_buf) as usize;
    if len == 0 || len > 1024 * 1024 {
        return Err(format!("agent 应答长度异常: {len} 字节（管道 {path}）"));
    }
    let mut payload = vec![0u8; len];
    pipe.read_exact(&mut payload)
        .await
        .map_err(|e| format!("读取 agent 应答正文失败（{len} 字节）: {e}"))?;
    parse_identities_answer(&payload)
}

/// 列举 identity 的**可注入版本**（`path` 决定走哪个命名管道）。
/// 两步：① 用 russh-keys 的类型化 `request_identities()` 校验 agent 能正常应答；
///       ② 再用原始协议补取 comment（russh-keys 0.45 丢弃 comment）。
#[cfg(windows)]
async fn list_identities_at(path: &str) -> Result<Vec<AgentIdentity>, String> {
    let mut client = connect_agent_at(path)?;
    let typed = client
        .request_identities()
        .await
        .map_err(|e| format!("agent 未返回可用密钥列表（管道 {path}）: {e}"))?;
    drop(client);

    let raw = match raw_list_identities_at(path).await {
        Ok(v) => v,
        Err(e) => {
            eprintln!("[agent] warn: 原始列举失败，comment 置空: {e}");
            typed
                .iter()
                .map(|k| AgentIdentity {
                    key_blob: k.public_key_bytes(),
                    comment: String::new(),
                })
                .collect()
        }
    };
    if !raw.is_empty() && raw.len() != typed.len() {
        eprintln!(
            "[agent] warn: 两次列举数量不一致（原始 {} / 类型化 {}），以原始为准",
            raw.len(),
            typed.len()
        );
    }
    let ids = dedup_identities(raw);
    eprintln!("[agent] {} 个 identity: {}", ids.len(), summarize(&ids));
    Ok(ids)
}

/// 列举本机 agent 里的 identity（公钥 blob + comment），走默认管道 `PIPE_PATH`。
#[cfg(windows)]
pub async fn list_identities() -> Result<Vec<AgentIdentity>, String> {
    list_identities_at(PIPE_PATH).await
}

/// `sign_with_agent` 的可注入版本（`path` 决定走哪个命名管道）。
/// 返回形态见 `sign_with_agent` 的文档（**含传入的 data 前缀**）。
#[cfg(windows)]
async fn sign_with_agent_at(path: &str, key_blob: &[u8], data: &[u8]) -> Result<Vec<u8>, String> {
    // 先解析再连管道：无效 blob 不产生无谓的 agent 往返
    let pubkey = russh_keys::key::parse_public_key(key_blob, None)
        .map_err(|e| format!("agent 公钥解析失败（{} 字节）: {e}", key_blob.len()))?;
    let client = connect_agent_at(path)?;
    let (_, res) = client
        .sign_request(&pubkey, russh::CryptoVec::from_slice(data))
        .await;
    let sig = res.map_err(|e| format!("agent 签名失败（管道 {path}）: {e}"))?;
    Ok(sig.to_vec())
}

/// 用本机 agent（默认管道 `PIPE_PATH`）对 `data` 签名。
///
/// **返回形态（实测修正，2026-12-14 mock 管道测试得出）**：
/// `data ++ u32 长度 ++ string 签名类型 ++ string 签名` —— 即**待签数据原样在前**，
/// 后面才是 SSH wire 的 `string signature`。要用签名必须从 `data.len()` 起切片。
/// 依据：russh-keys 0.45 `AgentClient::sign_request(public, mut data)` 返回的是**同一个
/// `data` 缓冲**，`write_signature()` 在其尾部追加（client.rs:286 / :321-331），
/// 而 `:327` 的 `push_u32_be(...)` 只给"追加的那段"补外层长度。
/// ⚠ 本文件旧注释写成"只返回签名"，与实测不符，已按 mock 管道实测结果更正；
/// 函数行为沿用 russh-keys 原样未改（避免动 Phase 2 可能依赖的形态）。
///
/// 说明：认证主路径不走这里（走 `authenticate_with_agent` → `authenticate_future`，
/// 由 russh 负责拼 session_id 与 USERAUTH_REQUEST）；本函数留给 Phase 2/诊断与单测使用。
#[cfg(windows)]
#[allow(dead_code)] // Phase 2（转发/诊断）与单测使用；Phase 1 认证路径不调用
pub async fn sign_with_agent(key_blob: &[u8], data: &[u8]) -> Result<Vec<u8>, String> {
    sign_with_agent_at(PIPE_PATH, key_blob, data).await
}

/// 用本机 agent 完成一次 publickey 认证：列 key → 逐把交给 `authenticate_future`（russh 侧
/// 在收到服务器的 sign 请求时回调 AgentClient），任一把成功即返回 Ok(true)。
///
/// 返回 Err 表示"agent 这条路走不通"（连不上/没 key/协议错），调用方应**降级**到原有认证流程；
/// 返回 Ok(false) 表示"agent 可用，但服务器拒绝了全部 key"。
#[cfg(windows)]
pub async fn authenticate_with_agent<H: russh::client::Handler>(
    handle: &mut russh::client::Handle<H>,
    user: &str,
) -> Result<bool, String> {
    let mut client = connect_local_agent().await?;
    let keys = client
        .request_identities()
        .await
        .map_err(|e| format!("agent 未返回可用密钥列表（管道 {PIPE_PATH}）: {e}"))?;
    if keys.is_empty() {
        return Err(format!(
            "agent 中没有任何密钥（管道 {PIPE_PATH}），请先 ssh-add 载入私钥"
        ));
    }
    eprintln!("[agent] 尝试用 {} 把 agent 公钥认证用户 {user}", keys.len());

    let mut last_err: Option<String> = None;
    for key in keys {
        // RSA 默认用 rsa-sha2-256（兼容面最大：OpenSSH ≥8.2 与 dropbear 均支持；
        // agent 列举给的是 SHA2_512，见 client.rs:255）。非 RSA 类型此调用为 no-op（key.rs:215）。
        let mut key = key;
        key.set_algorithm(SignatureHash::SHA2_256);
        let fp = format!("{} SHA256:{}", key.name(), key.fingerprint());
        let (c, res) = handle
            .authenticate_future(user.to_string(), key, client)
            .await;
        client = c;
        match res {
            Ok(true) => {
                eprintln!("[agent] 认证成功: {fp}");
                return Ok(true);
            }
            Ok(false) => eprintln!("[agent] 服务器拒绝该公钥: {fp}"),
            Err(e) => {
                // 单把 key 签名失败不应中断后续 key（如 agent 对某把 key 要求确认）
                eprintln!("[agent] 签名/认证失败: {fp}: {e}");
                last_err = Some(format!("{fp}: {e}"));
            }
        }
    }
    match last_err {
        Some(e) => Err(format!("agent 认证失败（签名错误）：{e}")),
        None => Ok(false),
    }
}

// ============================ 非 Windows 桩 ============================
// 移动端（android/harmony）没有 Windows agent；保持 API 形状一致，编译期零分支。
// 说明：agent 认证是桌面特性（设计稿 §6.4），移动端调用只会得到"不可用"并降级。

/// 非 Windows 平台没有 OpenSSH 命名管道；调用方按 Err 降级。
#[cfg(not(windows))]
fn unsupported() -> String {
    "本机 SSH agent 仅支持 Windows（OpenSSH 命名管道 openssh-ssh-agent），当前平台不可用".to_string()
}

#[cfg(not(windows))]
pub async fn list_identities() -> Result<Vec<AgentIdentity>, String> {
    Err(unsupported())
}

#[cfg(not(windows))]
#[allow(dead_code)] // 与 Windows 版本保持同一 API 面；Phase 1 认证路径不调用
pub async fn sign_with_agent(_key_blob: &[u8], _data: &[u8]) -> Result<Vec<u8>, String> {
    Err(unsupported())
}

#[cfg(not(windows))]
pub async fn authenticate_with_agent<H: russh::client::Handler>(
    _handle: &mut russh::client::Handle<H>,
    _user: &str,
) -> Result<bool, String> {
    Err(unsupported())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 造一条 "uint32 len + bytes" 的 SSH string
    fn ssh_string(b: &[u8]) -> Vec<u8> {
        let mut v = (b.len() as u32).to_be_bytes().to_vec();
        v.extend_from_slice(b);
        v
    }

    /// ① 从原始 blob（IDENTITIES_ANSWER 载荷）解析出 comment
    #[test]
    fn parses_comment_from_identities_answer_wire() {
        let blob = b"\x00\x00\x00\x0bssh-ed25519\x00\x00\x00\x04FAKE";
        let mut payload = vec![MSG_IDENTITIES_ANSWER];
        payload.extend_from_slice(&1u32.to_be_bytes());
        payload.extend_from_slice(&ssh_string(blob));
        payload.extend_from_slice(&ssh_string(b"work@laptop"));

        let ids = parse_identities_answer(&payload).expect("应答应可解析");
        assert_eq!(ids.len(), 1, "应解析出 1 条 identity");
        assert_eq!(ids[0].key_blob, blob.to_vec(), "key_blob 应逐字节保留");
        assert_eq!(ids[0].comment, "work@laptop", "comment 应解出（russh-keys 0.45 会丢弃）");

        // 空 comment（agent 里很常见）与截断都必须行为明确
        let mut payload_empty = vec![MSG_IDENTITIES_ANSWER];
        payload_empty.extend_from_slice(&1u32.to_be_bytes());
        payload_empty.extend_from_slice(&ssh_string(blob));
        payload_empty.extend_from_slice(&ssh_string(b""));
        let ids2 = parse_identities_answer(&payload_empty).expect("空 comment 应可解析");
        assert_eq!(ids2[0].comment, "");

        // 截断：comment 长度声明 20 但只有 3 字节
        let mut trunc = vec![MSG_IDENTITIES_ANSWER];
        trunc.extend_from_slice(&1u32.to_be_bytes());
        trunc.extend_from_slice(&ssh_string(blob));
        trunc.extend_from_slice(&20u32.to_be_bytes());
        trunc.extend_from_slice(b"abc");
        let err = parse_identities_answer(&trunc).expect_err("截断必须报错");
        assert!(err.contains("截断"), "错误应说明截断: {err}");

        // SSH_AGENT_FAILURE（5）不能被当成成功
        assert!(parse_identities_answer(&[MSG_FAILURE]).is_err());
    }

    /// ② ConnectOpts 缺 use_agent 字段时按 false（旧配置/旧渲染端兼容）
    #[test]
    fn connect_opts_use_agent_defaults_to_false() {
        let o: crate::types::ConnectOpts =
            serde_json::from_str(r#"{"host":"192.168.200.27","user":"root"}"#)
                .expect("最小字段应可反序列化");
        assert!(!o.use_agent, "缺字段时 use_agent 必须默认 false");

        let o2: crate::types::ConnectOpts =
            serde_json::from_str(r#"{"host":"h","user":"u","useAgent":true}"#)
                .expect("camelCase 字段应可反序列化");
        assert!(o2.use_agent, "显式 useAgent:true 应生效");
    }

    /// ③ 连接失败的错误信息必须含管道路径（便于诊断"服务没起"）
    #[cfg(windows)]
    #[test]
    fn pipe_open_failure_mentions_pipe_path() {
        let bogus = format!(r"\\.\pipe\easyssh-no-such-agent-{}", std::process::id());
        let err = open_agent_pipe(&bogus).expect_err("不存在的管道必须打开失败");
        // 诊断留痕：--nocapture 时可直接看到用户会得到的原文
        println!("[diag] 管道不存在时的报错原文: {err}");
        assert!(err.contains(&bogus), "错误必须含管道名 {bogus}: {err}");
        assert!(err.contains("ssh-agent"), "错误必须提示 ssh-agent 服务: {err}");
        // 生产路径的常量同样出现在文案里（避免改名后文案失联）
        assert!(pipe_open_error(PIPE_PATH, &std::io::Error::other("x")).contains(PIPE_PATH));
    }

    /// ④ 纯逻辑：同一把 key 被 agent 加了两次（注释不同）时按 blob 去重且保持顺序
    #[test]
    fn dedup_identities_keeps_first_and_order() {
        fn blob_view(id: &AgentIdentity) -> String {
            String::from_utf8_lossy(&id.key_blob).into_owned()
        }
        let mk = |blob: &[u8], c: &str| AgentIdentity::from_wire_parts(blob, c.as_bytes());
        let ids = vec![
            mk(b"keyA", "a@one"),
            mk(b"keyB", "b@two"),
            mk(b"keyA", "a@dup"),
        ];
        let out = dedup_identities(ids);
        assert_eq!(out.len(), 2, "重复 blob 应被去掉: {out:?}");
        assert_eq!(blob_view(&out[0]), "keyA");
        assert_eq!(out[0].comment, "a@one", "保留首次出现的那条");
        assert_eq!(blob_view(&out[1]), "keyB");
    }

    /// ⑤ 无效 key_blob 在连管道之前就报错（顺序保证：解析先于 IO，不产生 agent 往返）
    #[cfg(windows)]
    #[test]
    fn sign_with_agent_rejects_bad_blob_before_connecting() {
        let err = block_on(sign_with_agent(b"not-a-valid-key-blob", b"data"))
            .expect_err("无效 blob 必须报错");
        assert!(err.contains("公钥解析失败"), "错误应说明解析失败: {err}");
        assert!(!err.contains(PIPE_PATH), "解析失败不应触发管道连接: {err}");
    }

    // ==========================================================================
    // ⑥ mock agent 命名管道：**成功路径**端到端（本机 ssh-agent 服务 Stopped/Disabled，
    //    `\\.\pipe\openssh-ssh-agent` 不存在 ⇒ 成功路径此前从未跑过，只验过失败降级）
    //
    // 做法：自建命名管道 mock 服务端实现最小 SSH agent 协议，**不启动系统 ssh-agent、
    //       不改任何系统配置、不占真机通道、不启动 EasySSH 可执行文件**。
    //
    // 【本测试的证明边界（只验"结构"不验"密码学/兼容性"）】
    //   - 验：客户端能连上、能发 REQUEST_IDENTITIES/SIGN_REQUEST、能把应答**解析**出来，
    //         且 comment 取到的是原始协议里的第二个 string（russh-keys 0.45 会丢弃 comment）。
    //   - 不验：签名有效性 —— mock 返回的 64 字节是常量 0xA5 填充，**密码学上无效**，
    //           测试不做验签（真实验签需要私钥，agent 私钥不导出）。
    //   - 不验：真实 OpenSSH agent 兼容性 —— 只覆盖这两种应答的 wire 结构，
    //           不覆盖 ssh-agent 的其它消息/约束/确认弹窗行为。
    //   - 不验：userauth 全链路（那是 ssh.rs → authenticate_with_agent 的事，需要真实 SSH 服务器）。
    // ==========================================================================
    #[cfg(windows)]
    mod mock_agent {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::windows::named_pipe::{NamedPipeServer, ServerOptions};

        /// draft-miller-ssh-agent 的消息号。这里**独立再写一份**（不复用模块里的 `MSG_*`），
        /// 避免"客户端常量写错、服务端跟着错"的自我印证式假绿。
        pub const REQUEST_IDENTITIES: u8 = 11;
        pub const IDENTITIES_ANSWER: u8 = 12;
        pub const SIGN_REQUEST: u8 = 13;
        pub const SIGN_RESPONSE: u8 = 14;
        pub const FAILURE: u8 = 5;

        /// mock 的 key 注释：断言"comment 确实来自原始协议"的唯一标识
        pub const COMMENT: &[u8] = b"mock-agent-key-1";

        /// mock 签名（64 字节常量填充；**结构合法、密码学无效**，测试不验签）
        pub const FAKE_SIG: [u8; 64] = [0xA5; 64];

        /// mock 用的 ed25519 公钥（32 字节）。
        ///
        /// **为什么不用 brief 里写的 `0x01..0x20`**：russh-keys 0.45 的 ed25519 解码会走
        /// `ed25519_dalek::VerifyingKey::from_bytes`（src/format/openssh.rs:86），该函数要求
        /// **压缩点可解压**。`0x01..0x20` 作为 y 坐标在 Ed25519 曲线上无解
        /// （实测：QR 判定 False），`parse_public_key` 会直接报错 ⇒ 连 IDENTITIES_ANSWER 都
        /// 解析不出来，测试会退化成"验失败路径"。改用 Ed25519 **基点**的规范压缩字节
        /// `58 66 66 … 66`：同样 32 字节、同样是手写常量，但它**确实是合法公钥**；
        /// 下面的测试会先断言 `parse_public_key` 能解析它，当场自证这一点。
        pub const MOCK_ED25519_PUB: [u8; 32] = [
            0x58, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66,
            0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66, 0x66,
            0x66, 0x66, 0x66, 0x66,
        ];

        /// SSH wire 公钥 blob：`string "ssh-ed25519"` + `string 32 字节公钥`
        /// （即 authorized_keys 里 base64 解出来的那段）
        pub fn key_blob() -> Vec<u8> {
            let mut v = super::ssh_string(b"ssh-ed25519");
            v.extend_from_slice(&super::ssh_string(&MOCK_ED25519_PUB));
            v
        }

        /// 应答①：`byte 12 (IDENTITIES_ANSWER) | u32 1 | string key_blob | string comment`
        fn identities_answer_payload() -> Vec<u8> {
            let mut p = vec![IDENTITIES_ANSWER];
            p.extend_from_slice(&1u32.to_be_bytes());
            p.extend_from_slice(&super::ssh_string(&key_blob()));
            p.extend_from_slice(&super::ssh_string(COMMENT));
            p
        }

        /// 应答②：`byte 14 (SIGN_RESPONSE) | string( string "ssh-ed25519" | string 64 字节签名 )`
        /// —— 正是 draft 要求的"签名整体再套一层 string"。
        fn sign_response_payload() -> Vec<u8> {
            let mut inner = super::ssh_string(b"ssh-ed25519");
            inner.extend_from_slice(&super::ssh_string(&FAKE_SIG));
            let mut p = vec![SIGN_RESPONSE];
            p.extend_from_slice(&super::ssh_string(&inner));
            p
        }

        /// 唯一管道名 `\\.\pipe\easyssh-test-agent-<pid>-<nanos>`：
        /// 带 pid + 纳秒时间戳 ⇒ 与真实 `openssh-ssh-agent` 以及并发测试实例都不撞名。
        pub fn pipe_name() -> String {
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_nanos())
                .unwrap_or(0);
            format!(
                r"\\.\pipe\easyssh-test-agent-{}-{}",
                std::process::id(),
                nanos
            )
        }

        /// 在**独立 task** 里跑 mock 服务端（必须在 tokio runtime 内调用）。
        /// 返回 JoinHandle，调用方在测试结束时 `abort()` + drop 关闭。
        pub fn spawn_server(pipe_name: String) -> tokio::task::JoinHandle<()> {
            // 同步建出第一个实例 ⇒ 返回时管道已存在，客户端不依赖 task 调度时机就能连上
            let mut server = ServerOptions::new()
                .first_pipe_instance(true)
                .create(&pipe_name)
                .expect("创建 mock agent 命名管道实例失败");

            tokio::spawn(async move {
                loop {
                    if server.connect().await.is_err() {
                        break;
                    }
                    let connected = server;
                    // 立刻补下一个实例。两行之间**没有 await** ⇒ current_thread runtime 下
                    // 客户端不可能插进这个空窗，不会出现 ERROR_PIPE_BUSY 抖动。
                    match ServerOptions::new().create(&pipe_name) {
                        Ok(next) => server = next,
                        Err(e) => {
                            eprintln!("[mock-agent] 创建下一个管道实例失败，退出: {e}");
                            break;
                        }
                    }
                    tokio::spawn(serve_one(connected));
                }
            })
        }

        /// 处理单个客户端连接：按 `u32 长度前缀 + 载荷` 读请求帧，按消息号回包；EOF 即退出。
        /// list_identities 会连 2 次（类型化 + 原始）、sign 再连 1 次，故必须支持多连接。
        async fn serve_one(mut pipe: NamedPipeServer) {
            loop {
                let mut len_buf = [0u8; 4];
                if pipe.read_exact(&mut len_buf).await.is_err() {
                    return; // 客户端关闭（正常结束）
                }
                let len = u32::from_be_bytes(len_buf) as usize;
                if len == 0 || len > 1024 * 1024 {
                    eprintln!("[mock-agent] 请求长度异常 {len}，丢弃连接");
                    return;
                }
                let mut req = vec![0u8; len];
                if pipe.read_exact(&mut req).await.is_err() {
                    return;
                }
                let reply = match req[0] {
                    REQUEST_IDENTITIES => identities_answer_payload(),
                    SIGN_REQUEST => sign_response_payload(),
                    other => {
                        eprintln!("[mock-agent] 未预期的消息号 {other} ⇒ 回 SSH_AGENT_FAILURE");
                        vec![FAILURE]
                    }
                };
                let mut out = (reply.len() as u32).to_be_bytes().to_vec();
                out.extend_from_slice(&reply);
                if pipe.write_all(&out).await.is_err() || pipe.flush().await.is_err() {
                    return;
                }
            }
        }

        /// 解析 `sign_with_agent` 的返回串：`[skip 字节待签 data] ++ u32 外层长度 ++ 内层 blob`，
        /// 内层 blob = `string 签名类型 ++ string 签名`（**它自己没有第二层长度前缀**，
        /// 外层那 4 字节就是它的长度）。
        ///
        /// `skip` 就是送进去的 data 长度——**这是 mock 管道实测出来的形态**：
        /// russh-keys 把签名追加在传入的 data 之后返回（client.rs:286/321-331）。
        pub fn split_wire_signature(wire: &[u8], skip: usize) -> Result<(Vec<u8>, Vec<u8>), String> {
            let rest = wire
                .get(skip..)
                .ok_or_else(|| format!("返回串 {} 字节，不足跳过前缀 {skip} 字节", wire.len()))?;
            let mut r = super::WireReader::new(rest);
            let outer_len = r.read_u32()? as usize;
            if outer_len + 4 != rest.len() {
                return Err(format!(
                    "外层长度 {outer_len} 与签名段长度 {} 不符",
                    rest.len()
                ));
            }
            // 外层长度之后**直接**是内层 blob（不再有 u32 长度前缀）
            let mut inner = super::WireReader::new(&rest[4..]);
            let t = inner.read_string()?.to_vec();
            let s = inner.read_string()?.to_vec();
            if t.len() + s.len() + 8 != outer_len {
                return Err(format!(
                    "内层字段（类型 {} 字节 + 签名 {} 字节）与声明的 {outer_len} 不符",
                    t.len(),
                    s.len()
                ));
            }
            Ok((t, s))
        }
    }

    /// ⑥ mock 管道端到端：拉 key（含 comment）+ 签名 + 日志脱敏
    #[cfg(windows)]
    #[test]
    fn mock_pipe_success_path_lists_identity_and_signs() {
        use base64::Engine as _;
        use std::time::Duration;

        /// 所有 await 的统一超时：**测试宁失败不挂死**
        const TO: Duration = Duration::from_secs(5);

        /// 待签数据（同时用于校验返回串的"数据前缀"部分）
        const DATA: &[u8] = b"easyssh-mock-userauth";

        // 前置自检：mock 的 wire 公钥必须真的能被 russh-keys 解析（否则下面测的就不是成功路径）
        russh_keys::key::parse_public_key(&mock_agent::key_blob(), None)
            .expect("mock 的 ed25519 wire 公钥必须可被 parse_public_key 解析");

        let (name, ids, sig) = block_on(async {
            let name = mock_agent::pipe_name();
            println!("[diag] mock agent 管道: {name}");
            let server = mock_agent::spawn_server(name.clone());

            // ① 列 identity（内部 2 次连接：类型化 request_identities + 原始协议补 comment）
            let ids = tokio::time::timeout(TO, list_identities_at(&name))
                .await
                .expect("list_identities_at 超时 5s（mock 服务端未应答）")
                .expect("list_identities_at 走 mock 管道应成功");

            // ② 签名（第 3 次连接）
            let blob = mock_agent::key_blob();
            let sig = tokio::time::timeout(TO, sign_with_agent_at(&name, &blob, DATA))
                .await
                .expect("sign_with_agent_at 超时 5s（mock 服务端未应答）")
                .expect("sign_with_agent_at 走 mock 管道应成功");

            // 测试结束：abort 掉 acceptor task（其持有的最后一个管道实例随之关闭；
            // 已 spawn 的 serve_one 在客户端断开后 read_exact 返回 EOF 自行退出）
            server.abort();
            (name, ids, sig)
        });

        // ---- 断言①：1 条 identity，comment 来自原始协议（证明"补 comment"那条逻辑真的工作）
        assert_eq!(ids.len(), 1, "应返回 1 条 identity: {ids:?}");
        assert_eq!(
            ids[0].comment, "mock-agent-key-1",
            "comment 必须取自 IDENTITIES_ANSWER 的第二个 string（russh-keys 0.45 会丢弃它）"
        );
        assert_eq!(
            ids[0].key_blob,
            mock_agent::key_blob(),
            "key_blob 必须逐字节等于 mock 注入的 wire 公钥"
        );

        // ---- 断言②：签名非空，且能取出 64 字节签名段（不验签名有效性，见模块头边界说明）
        assert!(!sig.is_empty(), "签名结果不应为空");
        println!(
            "[diag] sign 返回串 {} 字节: {}",
            sig.len(),
            sig.iter().map(|b| format!("{b:02x}")).collect::<String>()
        );
        assert_eq!(
            sig.get(..DATA.len()),
            Some(DATA),
            "返回串前缀必须原样等于待签 data（russh-keys 把签名追加在 data 之后）"
        );
        let (sig_type, sig_bytes) = mock_agent::split_wire_signature(&sig, DATA.len())
            .expect("签名串应能按 SSH wire 解析");
        assert_eq!(
            sig_type,
            b"ssh-ed25519".to_vec(),
            "签名类型串应为 ssh-ed25519"
        );
        assert_eq!(sig_bytes.len(), 64, "ed25519 签名段应为 64 字节");
        assert_eq!(
            sig_bytes,
            mock_agent::FAKE_SIG.to_vec(),
            "应原样取出 mock 注入的 64 字节（结构正确即达标，密码学无效）"
        );

        // ---- 断言③：日志脱敏 —— 与 `eprintln!("[agent] {} 个 identity: {}", ids.len(), summarize(&ids))`
        //      逐字同构的那一行里，不得出现 blob 内容（base64 / hex 两种最常见泄露形态）
        let log_line = format!("[agent] {} 个 identity: {}", ids.len(), summarize(&ids));
        let blob_b64 = base64::engine::general_purpose::STANDARD.encode(ids[0].key_blob.clone());
        let blob_hex: String = ids[0]
            .key_blob
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        assert!(
            !log_line.contains(&blob_b64),
            "日志不得含 blob 的 base64: {log_line}"
        );
        assert!(
            !log_line.contains(&blob_hex),
            "日志不得含 blob 的 hex: {log_line}"
        );
        assert!(
            log_line.contains("ssh-ed25519 SHA256:"),
            "日志应为「类型 + 指纹」的可读形态: {log_line}"
        );
        println!("[diag] 管道 {name} 的日志行（脱敏验证对象）: {log_line}");
    }

    /// 极简 block_on：不引入 tokio test 宏（避免 runtime 线程数影响 CI），
    /// 只用当前线程 runtime 跑一个 future。
    fn block_on<F: std::future::Future>(f: F) -> F::Output {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("current-thread runtime")
            .block_on(f)
    }
}
