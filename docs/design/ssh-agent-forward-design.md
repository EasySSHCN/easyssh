# §1.2③ SSH Agent 转发 / Pageant 对接 — 实现设计稿

> 版本：v1（设计稿，纯文档，无产品代码）｜日期：2026-12-14
> 对应方案：`docs/v4-升级设计方案.md` §1.2③「Agent 转发（agent forwarding）与 SSH Agent（Pageant/OpenSSH agent）对接，减少私钥常驻」
> 结论先行：**russh 0.45 能力足够，两阶段都能做，无需等 0.5x**（依据见 §5）。

---

## 1. 协议现状调研

### 1.1 SSH Agent 协议（draft-miller-ssh-agent，已并入 IETF sshm 工作组 draft-ietf-sshm-ssh-agent）

Agent 协议是 SSH 连接协议**之外**的独立请求-响应协议，客户端与 agent 之间用一条流式通道（Unix socket / Windows 命名管道 / 转发 channel）承载，消息统一为 `uint32 长度 + byte 类型 + 载荷`：

**认证所需的两条核心消息**（[draft-ietf-sshm-ssh-agent-14 §3](https://datatracker.ietf.org/doc/html/draft-ietf-sshm-ssh-agent-14#2)、[draft-miller-ssh-agent-09](https://www.ietf.org/archive/id/draft-miller-ssh-agent-09.html#2)）：

```
SSH_AGENTC_REQUEST_IDENTITIES = 11
  → agent 回 SSH_AGENT_IDENTITIES_ANSWER = 12：uint32 nkeys + N×(string key_blob, string comment)

SSH_AGENTC_SIGN_REQUEST = 13：string key_blob, string data, uint32 flags
  → agent 回 SSH_AGENT_SIGN_RESPONSE = 14：string signature
```

关键点：**agent 只持有私钥，客户端拿公钥做 userauth "publickey" 的第二段**——先用空签名试探服务器接受哪个公钥，再对 `session_id + SSH_MSG_USERAUTH_REQUEST` 报文请求 agent 签名，组装签名回包。全程私钥不出 agent。

**Agent 转发**（[draft-miller §4.1](https://www.ietf.org/archive/id/draft-miller-ssh-agent-09.html#2)、[Simon Tatham 在 sshm 邮件列表的说明](https://mailarchive.ietf.org/arch/browse/ssh/?index=_9C1nB3TXY_vR-Ay6f-jtPUwWyw#2)）：

- 机制与 X11 转发同型（RFC 4254 §6.3）：客户端在 session channel 上发 **channel request `auth-agent-req@openssh.com`**；
- 远端进程访问 agent 时，**远端 sshd 主动向客户端开一条 `auth-agent@openssh.com` channel**（服务器→客户端方向的反向 channel），其上的字节流就是标准 agent 协议——远端 `ssh-add -l`、`git pull` 等的 agent 请求都从这条 channel 回流到本机 agent；
- 远端可通过 SSH_MSG_EXT_INFO 的 `agent-forward` 扩展声明支持（多数实现不声明，客户端不应依赖）。

### 1.2 russh 0.45 的 agent 支持（本地源码核实）

本地 crate：`C:\Users\ZhenAn\.cargo\registry\src\rsproxy.cn-e3de039b2554c837\russh-keys-0.45.0` 与 `russh-0.45.0`（`src-tauri/Cargo.toml`：`russh = "0.45"`、`russh-keys = "0.45"`）。

**russh-keys 0.45 自带完整 agent client + server**：

| 能力 | 位置 | 结论 |
|---|---|---|
| 泛型 agent 客户端 `AgentClient<S: AsyncRead+AsyncWrite>`，`connect(stream)` 接受任意流 | `russh-keys-0.45.0\src\agent\client.rs:15,24` | **可直接接 Windows 命名管道流**（`tokio::net::windows::named_pipe::ClientOptions`，tokio 开 `net`+`windows` feature），不必限死 Unix socket |
| `connect_uds` / `connect_env`（Unix）、`connect_env`（Tcp，读 `SSH_AGENT_AUTH_SOCK` 风格环境） | 同文件 `:36,46,65` | Unix 场景现成；Windows 场景走泛型 `connect()` |
| `request_identities()`（`:235`）、`sign_request`/`sign_request_signature`（`:264/:363`） | 同文件 | 认证所需的列 key + 签名 API 齐全 |
| 协议消息常量（REQUEST_IDENTITIES=11 等） | `src\agent\msg.rs:1-23` | 与 draft 一致 |
| **agent server**：`Agent` trait + `serve(listener, agent)` | `src\agent\server.rs:45,58` | 用于"把本地 agent 伪装成 listener 服务"——但 EasySSH 转发场景更适合**纯字节管道桥**（见 §3.2），server 模式是备选 |

**russh 0.45 的转发通道支持**（重点核实）：

| 能力 | 位置 | 结论 |
|---|---|---|
| 客户端发送 `auth-agent-req@openssh.com`：`Channel::agent_forward(want_reply)` | `russh-0.45.0\src\channels\mod.rs:280`（`ChannelMsg::AgentForward` 定义于 `:85`） | **请求转发的 API 已存在** |
| 客户端处理服务器回开的 `auth-agent@openssh.com` 反向 channel | `src\channels\mod.rs:1556 server_channel_open_agent_forward` → 分发到 client Handler 回调 | 反向 channel 会**送达 Handler** |
| client Handler trait 回调 `server_channel_open_agent_forward(channel, session)`（默认 Ok(()) 即不处理） | `src\client\mod.rs:1554-1565` | **EasySSH 只需覆写此回调**，把 channel 包成流（`channels/channel_stream.rs` 提供 `ChannelStream`，实现 AsyncRead+AsyncWrite）桥到本地 agent |
| `auth-agent-req@openssh.com` 的服务器端语义参考 | `src\server\encrypted.rs:897-903`、`src\server\session.rs:937 channel_open_agent`（`b"auth-agent@openssh.com"`） | 0.45 对该 channel 类型有完整两端实现，协议对齐没问题 |
| agent_forward 回复帧处理 | `src\client\mod.rs:1134-1135` | 已内置 |

**注意**：russh 0.45 的 `AgentClient` 无 `authenticate_*` 组合方法（`russh::client::Handle` 也只有 password/publickey），需要自己写"列 key → 试探 → 签名 → 组装 userauth 签名包"三步。russh 0.5x 的 `russh::keys::agent::AgentClient` 增加了 connect 后便利层，但**不是必需**——0.45 的底层 API 完整覆盖。

### 1.3 Windows 两个数据源：OpenSSH agent 命名管道 vs Pageant

| | OpenSSH for Windows agent | Pageant（PuTTY 家族） |
|---|---|---|
| 传输 | Windows **命名管道** `\\.\pipe\openssh-ssh-agent`，语义 = 标准 agent 协议字节流 | **SendMessage WM_COPYDATA**（窗口消息，`PageantHWnd` 全局广播探测 + `WM_COPYDATA` 携带协议缓冲） |
| 客户端形态 | 普通流 IO：打开管道 → 读写，`AgentClient::connect(pipe_stream)` 一行接入 | 非流式：每条请求一次 SendMessage 往返，需要自写适配器把"同步消息对"包成 AsyncRead+AsyncWrite |
| 兼容 OpenSSH 协议 | 完全（含 ed25519/ecdsa/rsa，签名 flags） | 兼容主协议；扩展消息（如 agent 限制）子集差异需容错 |
| 常驻条件 | Windows 服务 `ssh-agent`（默认停止，需 `sc config ssh-agent start=auto` + `sc start ssh-agent`） | 用户启动 Pageant / PuTTY 会话加载 key |
| 分发归属 | Microsoft（Win10 1809+ 内置） | PuTTY/Pagent（第三方安装） |

差异结论：**OpenSSH 管道是"流"，Pageant 是"消息对"**——适配层复杂度差一个数量级，这是 §3.3 选型理由的根基。参考实现生态：[Go abakum/pageant](https://pkg.go.dev/github.com/abakum/pageant#1)（Pageant 客户端示例）、[wsl2-ssh-agent](https://pkg.go.dev/github.com/mame/wsl2-ssh-agent@v0.9.7#1)（同一管道语义跨环境复用）。

---

## 2. 现状取证（文件:行）

| # | 证据 | 说明 |
|---|---|---|
| 1 | `src-tauri/src/ssh.rs:95-141`（`connect`）| 连接主流程：`open_stream`（net.rs 代理/跳板）→ `client::connect_stream` → `authenticate` |
| 2 | `src-tauri/src/ssh.rs:285-316`（`authenticate`，v5(M2) 已抽函数供跳板链复用）| 现有认证 = **私钥文件**（`russh_keys::load_secret_key` :300 → `authenticate_publickey` :301）→ **密码**（`authenticate_password` :313）→ keyboard-interactive 回填密码 |
| 3 | `src-tauri/src/types.rs:25-40`（`ConnectOpts`）| 字段：`authtype: password|key`、`password`、`private_key: Option<String>`、`passphrase` —— **无任何 agent 字段** |
| 4 | `src-tauri/src` 全目录 grep `agent|pageant|openssh-ssh-agent`：**0 处 SSH-agent 相关命中**（仅 `ureq::Agent` HTTP 客户端、`User-Agent` 头，如 `backup_sync.rs:274`、`feedback.rs:689`）| 判据合规：搜了 API/类型词与字面量，命中数与范围已列。结论：**当前代码无 agent 能力，属全新增量** |
| 5 | `ui/js/sessions.js:116-122` | 前端认证区仅 password/key 两态；`ui/tauri-bridge.js:115` 为会话持久化入口 |
| 6 | `src-tauri/Cargo.toml`（russh 依赖段）| `russh = "0.45"`、`russh-keys = "0.45"`、`russh-sftp = "2"` |

**排除项**（按"证伪比证实省时间"纪律）：① 检查了 `authenticate` 是否已有公钥签名抽象可复用——`authenticate_publickey(user, Arc::new(key))` 走的是完整 `PrivateKeyWithHashAlg`，agent 路径需要的是裸 `PublicKey + signature`，russh 0.45 提供 `authenticate_publickey_from`（`russh::client::Handle`，接受预签名），可复用连接层但不能直接复用本函数体；② `EasySSH-agent`、`EasySSH-gateway` 目录为独立二进制（网关/agent 侧配套），非 SSH agent 功能；③ `crates/` 内无 agent 相关 crate。

---

## 3. 设计

### 3.1 客户端 Agent 认证（Phase 1：本机 agent 签名认证）

**回答：russh 支持吗？** 支持，但非开箱即用：0.45 提供了 agent 客户端协议层（russh-keys）与底层认证原语，缺的是"userauth publickey + agent 签名"的组装层，需自写约 200 行（依据 §1.2 表 + `russh::client::Handle::authenticate_publickey_from` 的存在——预签名认证入口在 0.45 的 `client/mod.rs` 已暴露）。

**数据源抽象（接口草图，非产品代码）**：

```rust
// src-tauri/src/ssh_agent.rs
#[async_trait]
pub trait AgentTransport: Send {
    /// 打开一条承载 agent 协议的半双工流（请求-响应串行化由 AgentClient 保证）
    async fn open(&self) -> anyhow::Result<Box<dyn AsyncReadWrite>>;
}

pub struct OpenSshPipeTransport { pipe: String }          // \\.\pipe\openssh-ssh-agent
pub struct PageantTransport;                               // SendMessage WM_COPYDATA 适配
pub struct ForwardedChannelTransport { /* Phase 2 */ }

pub struct AgentKeySource { transports: Vec<Box<dyn AgentTransport>> }  // 按 §3.3 顺序探测
```

**认证流程**（接入点：`ssh.rs::authenticate` 在"私钥文件→密码"之间插入 agent 分支，顺序 = key 文件 → **agent** → 密码）：

```text
1. 枚举 agent key：request_identities() -> Vec<PublicKey>
2. 对每个 key：SSH_MSG_USERAUTH_REQUEST（"none" 试探 or 直接公钥第二段）确认服务器接受该 key
3. 构造待签数据 = session_id || SSH_MSG_USERAUTH_REQUEST(pubkey 版)
4. sign_request(key_blob, data, flags=SSH_AGENT_RSA_SHA2_256 可选)
5. authenticate_publickey_from(user, pubkey, signature)  // russh 0.45 预签名入口
6. 全部 key 失败 → 落回密码路径，错误信息区分 "agent 无 key / agent 签名失败 / 服务器拒绝"
```

**Windows 命名管道流**：`tokio::net::windows::named_pipe::ClientOptions::new().open(r"\\.\pipe\openssh-ssh-agent")` 返回的 `NamedPipeClient` 实现 AsyncRead+AsyncWrite，直接喂 `russh_keys::agent::client::AgentClient::connect(stream)`（russh-keys `client.rs:24`）。tokio 需在 `src-tauri/Cargo.toml` 启 `tokio = { features = ["net"] }`（现已有 full 依赖则免）。

**UI**：会话编辑页认证 chip 增加"Agent"选项（`authtype: "agent"`），勾选后禁用私钥/口令框；`ConnectOpts` 增 `agent: Option<AgentOpts>`（`source: "auto"|"openssh"|"pageant"`）。持久化沿用 `save_config`（`ui/tauri-bridge.js:115`），新字段 `serde(default)` 保证旧配置兼容。

### 3.2 Agent 转发（Phase 2：远端用本机 agent）

```text
连接成功后（session channel 上）：
1. channel.request_agent_forward / channel.agent_forward(true)          // russh channels/mod.rs:280
2. sshd 确认 agent-req 后，远端进程第一次访问 agent 时，
   sshd 向我们回开 auth-agent@openssh.com 反向 channel
3. 覆写 ClientHandler::server_channel_open_agent_forward(channel, session)
   → spawn 一个 task：把 ChannelStream（双向字节流）与本地 AgentTransport 管对管搬运：
     bridge = tokio::io::copy_bidirectional(channel_stream, agent_stream)
4. 断开清理：会话关闭时 abort 全部 bridge task，远端 channel 自然 EOF
```

**russh 0.45 能力边界（转发方向）**：`Channel::agent_forward` 发送端 ✅（`channels/mod.rs:280`）；反向 channel 回调 ✅（`client/mod.rs:1554-1565`）；channel→流封装 ✅（`channels/channel_stream.rs`）。**结论：转发所需全部 API 在 0.45 已存在**，不需要 `channel_open_agent` 客户端方向 API（那是服务器角色用的，EasySSH 不当 server）。唯一自己写的是 `server_channel_open_agent_forward` 的覆写体（约 60 行）+ 管道桥。

多 agent channel 并发：每个反向 channel 独立 spawn，各自连一次本地 agent（管道支持多实例），无共享状态，无锁竞争。

### 3.3 Windows 数据源优先级（选型定案：Pageant 走 SendMessage 适配，**不做 Pageant 模拟层**）

**优先级：OpenSSH 命名管道 → Pageant → （两者都无则 agent 认证项置灰）**。

理由：
1. **管道是标准协议字节流**，`AgentClient::connect(stream)` 零适配，维护成本最低；且 Win10 1809+ 系统自带，Windows 服务启用后即常驻，覆盖面已经很好；
2. Pageant 的 SendMessage 接口是**同步单消息往返**（WM_COPYDATA 进出），必须写适配器（探测 Pageant 窗口句柄 → 串行化请求队列 → 把消息对拼成 AsyncReadWrite）。**选 SendMessage 适配器、否决"Pageant agent 模拟层"**（即在本机起一个假 agent socket 再转 Pageant）：模拟层引入额外监听 socket/管道与进程内生命周期管理，多一层攻击面与状态机，而适配器只多 ~150 行纯转发代码；PuTTY 生态用户本来就在 Pageant 窗口模型下工作，模拟层反而破坏其"key 加载状态"的单一事实源；
3. 两条 transport 独立实现 trait，探测顺序 `auto`：先试管道（存在即用），失败再探测 Pageant 窗口（全局原子窗口名广播）。

### 3.4 UI（会话编辑页）

- 认证方式 chip：`密码 | 私钥 | Agent`；
- 选 Agent 时显示：数据源（自动 / 仅 OpenSSH 管道 / 仅 Pageant）、**"允许转发到远端"** 复选框（独立于认证勾选，见 §4）；
- 连接失败文案区分：`agent 未启用（Windows 服务 ssh-agent 未运行）` / `agent 中没有可用密钥` / `agent 签名被拒绝`；
- 转发开启的会话在终端标题栏加轻量标记（如 `⟳agent`），提示用户当前会话暴露了 agent。

---

## 4. 安全边界

1. **转发 = 把签名权交给远端**：远端 root/被攻陷进程可通过回流 channel 请求签名（你的 key 对任意数据签名，虽不能导出私钥，但足以以你身份登录其他机器）。与 OpenSSH `ForwardAgent yes` 风险完全同型。
2. **默认策略**：
   - **转发默认关**，仅"允许转发"显式勾选的会话才发 `agent_forward(true)`；
   - 认证（本机 agent 签名）**不受转发开关影响**——认证请求只由 EasySSH 自己发起，不暴露给远端；
   - 首次勾选转发弹确认框（一次性记录）：「远端服务器的 root 用户可以使用您的 Agent 密钥对数据签名（等同以您的身份登录其他服务器）。仅在受信任的主机上开启。」
3. **约束（未来增强，非本期）**：draft 支持 `CONSTRAIN_CONFIRM`（签名前人工确认）——russh-keys 0.45 的 `add_identity` 支持 constraints，但本地 agent 场景我们只做客户端，约束由 agent 本身策略决定；文档层先记录方向。
4. **会话隔离**：每会话独立 bridge task；关闭会话即断流，远端 channel 收到 EOF。
5. 日志脱敏：不打印 key blob / comment 内容，只打印指纹（复用 `ssh.rs:38 fingerprint_of`）。

---

## 5. 分阶段计划 + russh 0.45 能力边界结论

**结论（关键）：russh 0.45 能做全两阶段，不必等 0.5x。** 依据：①agent 客户端协议层完整（russh-keys `agent/client.rs` + `agent/msg.rs`，泛型流构造器支持 Windows 命名管道）；②转发三件套齐备（`Channel::agent_forward` `channels/mod.rs:280`、`ChannelMsg::AgentForward` `:85`、client Handler `server_channel_open_agent_forward` `client/mod.rs:1554`）；③预签名认证入口 `authenticate_publickey_from` 在 0.45 已暴露。0.5x 只是把这些包得更顺手（`russh::keys::agent::AgentClient::connect_env` 等），无协议能力差。

### Phase 1：本机 Agent 认证（预估 2–3 天）

| 文件 | 改动 | 预估行数 | 风险 |
|---|---|---|---|
| `src-tauri/src/ssh_agent.rs`（新） | AgentTransport trait、OpenSshPipeTransport、PageantTransport（SendMessage 适配）、AgentKeySource | ~450 | Pageant WM_COPYDATA 为同步消息模型，异步包装需小心死锁（串行请求队列） |
| `src-tauri/src/ssh.rs` | `authenticate()` 插入 agent 分支（key 文件 → agent → 密码）；`connect()` 透传 | ~60 | agent key 与服务器算法协商：RSA/SHA2 flags 需按服务器支持选择 |
| `src-tauri/src/types.rs` | `ConnectOpts` + 会话结构加 agent 字段（serde default） | ~20 | 旧配置兼容，需回归 3.x 重连路径 |
| `ui/index.html` + `ui/js/sessions.js` + `ui/assets/i18n-dict.js` | 认证 chip 第三态、数据源选择、四语文案 | ~120 | chip 与既有"编码/网关"内联模式保持一致（AGENTS @Builder 教训同样适用于 web 侧渲染） |
| `src-tauri/Cargo.toml` | tokio `net` feature（如未启） | 1 | — |

风险总评：中。最大不确定点是 Pageant SendMessage 的线程亲和性（SendMessage 需在任意线程可用但阻塞调用者，需 `tokio::task::spawn_blocking` 包装）。

### Phase 2：Agent 转发（预估 2 天，依赖 Phase 1 的 transport 层）

| 文件 | 改动 | 预估行数 | 风险 |
|---|---|---|---|
| `src-tauri/src/ssh.rs`（ClientHandler） | 覆写 `server_channel_open_agent_forward`：spawn `copy_bidirectional(channel, local_agent)` | ~70 | russh 0.45 回调签名拿到 `ChannelId` 后需经 `handle` 取 Channel 流封装；channel 生命周期与 bridge task 绑定（session drop → abort） |
| `src-tauri/src/ssh.rs` | 连接后按配置 `channel.agent_forward(true)` | ~10 | 服务器不支持时该 request 会被拒，需容错降级（记 warning 不失败） |
| `ui/*` | "允许转发"复选 + 确认弹窗 + 标题标记 | ~80 | 确认框文案与首次记录逻辑 |

风险总评：低-中。协议侧无未知数（X11 同型机制在 russh 0.45 已有先例代码路径）；主要风险是 channel window/流封装的背压行为需在长 agent 流量下验证。

---

## 6. 为什么列 v5.4 合理（结论：合理）

1. **依赖零升级**：russh 0.45 能力已覆盖（§5 结论），v5.4 无需承担 russh 升级的连锁回归（0.45→0.5x 的 channel API 重构会波及 ssh.rs 全部连接路径）——放在 v5.4 做反而是**风险最低的窗口**；
2. **复用 v5 已抽好的 `authenticate`（ssh.rs:285）与 transport 层（net.rs 代理/跳板）**：插入点是现成的，方案改动面小，符合 v5.4"功能拓展"定位；
3. **用户价值与 §1.2 的"减少私钥常驻"目标直接对应**：Agent 认证让私钥留在系统 agent（OpenSSH 服务/DPAPI 保护），EasySSH 本体不再持有/解密私钥文件，与 §3.1 的密钥保护方向互为支撑；
4. 若要反驳的唯一论据是"移动端（android/harmony）无 Windows agent"——但 v4 方案 §1.2 本就是桌面篇章节，移动端不在本条范围，不构成反对理由。

---

## 附 A：调研来源清单

1. [draft-ietf-sshm-ssh-agent-14（消息格式与编号）](https://datatracker.ietf.org/doc/html/draft-ietf-sshm-ssh-agent-14#2)
2. [draft-ietf-sshm-ssh-agent-06（协议编号表）](https://datatracker.ietf.org/doc/draft-ietf-sshm-ssh-agent/06/#3)
3. [draft-miller-ssh-agent-09（转发模型 §4.1）](https://www.ietf.org/archive/id/draft-miller-ssh-agent-09.html#2)
4. [Simon Tatham：agent 转发由服务器开 auth-agent@openssh.com channel](https://mailarchive.ietf.org/arch/browse/ssh/?index=_9C1nB3TXY_vR-Ay6f-jtPUwWyw#2)
5. [russh 0.65 keys/agent/client.rs（对照 0.45 边界）](https://docs.rs/russh/0.65.0/src/russh/keys/agent/client.rs.html#1)
6. [Go abakum/pageant（Pageant WM_COPYDATA 客户端）](https://pkg.go.dev/github.com/abakum/pageant#1)
7. [wsl2-ssh-agent（Windows 管道语义复用）](https://pkg.go.dev/github.com/mame/wsl2-ssh-agent@v0.9.7#1)
8. 本地源码：`C:\Users\ZhenAn\.cargo\registry\src\rsproxy.cn-e3de039b2554c837\russh-keys-0.45.0\src\agent\{client,msg,server}.rs`、`russh-0.45.0\src\channels\mod.rs`、`russh-0.45.0\src\client\mod.rs`

## 附 B：自查问答

1. **转发 channel 与普通 channel 怎么区分？** 按 channel open 时的类型串区分：远端回开的 agent channel 类型是 `auth-agent@openssh.com`，russh 0.45 在 `channels/mod.rs:1556`（`ChannelType::AgentForward`，`server/encrypted.rs:1214` 对应解析）识别后**不走普通 server_channel_open 流程**，而是派发到 client Handler 的 `server_channel_open_agent_forward(channel_id, session)` 专用回调——所以 EasySSH 的普通 direct-tcpip/session 处理器完全不受影响，二者天然隔离。
2. **Pageant 与 OpenSSH pipe 优先级？** OpenSSH 命名管道优先（`\\.\pipe\openssh-ssh-agent` 存在即用），Pageant 后备。理由：管道是标准协议流、零适配、系统自带；Pageant 需 WM_COPYDATA 同步消息适配器。两者均失败时 Agent 认证项置灰并提示启用方式。
3. **转发默认开还是关？** **默认关**。转发把签名权暴露给远端（root 可请求对任意数据签名），与 OpenSSH ForwardAgent 同型风险；仅会话编辑页显式勾选"允许转发"且首次勾选弹风险确认后生效，终端标题栏加 `⟳agent` 提示。

---

## 落地修正（2026-12-14 04:2x，实现阶段实测推翻本文三处）

1. **`authenticate_publickey_from` 在 russh 0.45 不存在**（`client/mod.rs` 只有 `authenticate_none/password/keyboard_interactive_*/publickey/openssh_cert/future`）。真正入口是 **`Handle::authenticate_future(user, key::PublicKey, S: Signer)`**（`client/mod.rs:378`），且 russh 已为 `AgentClient` 实现 `Signer`（`auth.rs:47/62/70`）⇒ **无需自拼 USERAUTH_REQUEST**。
2. **`russh-keys 0.45` 的 `sign_request` 返回 `data ++ signature`（追加段带外层 u32 长度、内层 blob 无第二层长度）**（`client.rs:286/321-331`）——Phase 2 若当作 `string signature` 直接用会拼错字段。
3. **`0x01..0x20` 不是合法 ed25519 点**（`ed25519_dalek::VerifyingKey::from_bytes` 要求压缩点可解压）⇒ 测试里必须用**基点** `58 66…66`。

**已实现（Phase 1）**：`src-tauri/src/agent.rs`（805 行）——
- `connect_agent_at(path)` / `list_identities_at` / `sign_with_agent_at`（路径可注入），生产入口走 `\\.\pipe\openssh-ssh-agent`；
- `request_identities` 的 comment 被 russh 丢弃（`client.rs:252`）⇒ 用原始协议补 comment；
- agent 定位为**增强路径**：任何失败只 warn 后降级到 key→password→kbd-int；
- **mock 命名管道端到端测试**（`mock_pipe_success_path_lists_identity_and_signs`，连跑 3 次稳定）证明成功路径可解析，**不证明签名密码学有效 / 真实 agent 兼容 / userauth 全链路**。
- 未做：Phase 2 转发通道、Pageant 数据源、UI 三态 chip。



## 失败降级提示原文（2026-12-14 04:2x 留档，源码 `agent.rs:180-182`）

本机实测（`ssh-agent` = Stopped/Disabled、`\.\pipe\openssh-ssh-agent` 不存在）时，`connect_agent_at` 返回的错误串（只在日志 warn，不返回给用户）：

```
无法连接 SSH agent 命名管道 \.\pipe\openssh-ssh-agent: 系统找不到指定的文件。 (os error 2)；
请确认 Windows 服务 ssh-agent 已启动（管理员：sc config ssh-agent start=auto && sc start ssh-agent），
并用 ssh-add 载入私钥
```

**为何这段提示值得留档**：它把"不可用"变成"可自助修复"——给的是**能直接粘贴的两条命令**（`sc config … start=auto` + `sc start …`）与下一步动作（`ssh-add` 载入私钥），而不是"agent 连接失败"。

**成功路径的验证方式（不启动系统服务）**：用 mock 命名管道 `\.\pipe\easyssh-test-agent-<pid>-<nanos>` 独立实现
`REQUEST_IDENTITIES(11)→ANSWER(12)` 与 `SIGN_REQUEST(13)→SIGN_RESPONSE(14)`，断言 `comment == "mock-agent-key-1"`、
签名段 64B、日志不含 blob；连跑 3 次稳定。**这证明"管道连通 + 两种应答可解析"，不证明签名密码学有效、不证明与真实 OpenSSH agent 全兼容。**
