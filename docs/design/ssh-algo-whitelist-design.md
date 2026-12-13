# §3.2① SSH 算法白名单 + 兼容模式开关 —— 实现设计稿

> 依据：`docs/v4-升级设计方案.md §3.2①`（L98-99）。 russh 版本：`src-tauri/Cargo.toml` = `russh = "0.45"`、`russh-keys = "0.45"`。
> 状态：设计稿（纯文档，未写产品代码）。 日期：2026-12-14。

---

## 0. 关键结论（先读）

**russh 0.45 能力边界内完全可以完成 §3.2①，不必等 0.5x。**

依据（全部来自本地 russh 0.45.0 源码，路径见 §1）：

1. `client::Config` 公开持有 `preferred: negotiation::Preferred` 字段（`client/mod.rs:1408-1409`，构造处 `:1431` 默认填充），业务侧可直接改写；
2. `Preferred` 的五个字段（kex / key / cipher / mac / compression）全部是 `Cow<'static, [Name]>` 公开可写（`negotiation.rs:44-55`），tests 里有现成的"整体替换 preferred"用法（`tests.rs:24`）；
3. **russh 0.45 的默认集本身就是白名单态**：`Preferred::DEFAULT`（`negotiation.rs:107-119`）的 key 列表**不含 `ssh-rsa`**、cipher 列表**不含任何 CBC/arcfour**、kex 列表**不含 dh-group1-sha1 / group14-sha1**。旧算法的常量（`SSH_RSA`、`AES_256_CBC`、`DH_G1_SHA1` 等）在库里存在但默认不启用——legacy 模式可直接引用这些常量做 opt-in，无需改库。

真正依赖 russh 0.5x 的是另外两件事（不属于本设计稿范围）：**ML-KEM 混合 KEX**（`hybrid_mlkem.rs` 0.46+ 才有，且需 ≥0.63.0 才修了 X25519 零点校验缺陷，见 §2.4 网络结论）与 0.47+ 的签名算法绑定修复。因此 `docs/方案核实-第三版-20261213.md:40` 把 §3.2① 归入"阻塞于 russh 升级"的 TD-1 分类**是不准确的**，应从 TD-1 解绑、提前到 v5.4 独立交付（论证见 §6）。

---

## 1. 现状取证（文件:行）

### 1.1 russh 0.45.0 的算法协商 API

russh 源码位置（本地 cargo registry）：
`C:\Users\ZhenAn\.cargo\registry\src\rsproxy.cn-e3de039b2554c837\russh-0.45.0\src\`（Cargo.lock 解析版本 0.45.0）

| 取证点 | 位置 | 内容 |
|---|---|---|
| Preferred 结构 | `negotiation.rs:42-55` | 五字段 kex/key/cipher/mac/compression，全部 `Cow<'static, [Name]>` 公开可写；注释原文 "This is normally hard-coded into implementations." |
| 默认 KEX 列表 | `negotiation.rs:70-79` `SAFE_KEX_ORDER` | curve25519、curve25519@libssh.org、dh-group16-sha512、dh-group14-sha256、ext-info、strict-kex —— **无 dh-group1-sha1、无 group14-sha1** |
| 默认 cipher 列表 | `negotiation.rs:81-87` `CIPHER_ORDER` | chacha20-poly1305、aes256-gcm、aes128/192/256-CTR —— **无 CBC、无 arcfour** |
| 默认 MAC 列表 | `negotiation.rs:89-96` `HMAC_ORDER` | sha512/256-etm、sha512/256、**hmac-sha1 与 hmac-sha1-etm 默认仍在**（本设计要收的口，见 §2.2） |
| 默认 host key 列表 | `negotiation.rs:107-119` `Preferred::DEFAULT` | ssh-ed25519、ecdsa nistp256/521、**rsa-sha2-256、rsa-sha2-512（无 ssh-rsa/SHA-1）** |
| Config 挂载点 | `client/mod.rs:1408-1409,1431` | `pub preferred: negotiation::Preferred`，`Config::default()` 填 `Preferred::DEFAULT` |
| 协商入口 | `client/kex.rs:24,72` | `read_kex(buf, &config.preferred, None)` / `write_kex(&config.preferred, ...)` |
| 协商失败错误 | `negotiation.rs:186-194,224-232,237-245,253-266,270-285` + `lib.rs:170` | 专用错误变体：`NoCommonKexAlgo` / `NoCommonKeyAlgo` / `NoCommonCipher` / `NoCommonMac` / `NoCommonCompression` / `UnknownAlgo`；服务器提供的算法列表**只进 `log::debug!`**（如 `:188-192` "other side only supports {server_list}, we only support {our_list}"），不进结构化错误 |
| 旧算法常量（legacy 备用） | `kex/mod.rs:102-104`（DH_G1_SHA1、DH_G14_SHA1）、`cipher/mod.rs:75-85`（3des-cbc、aes*-cbc）、`russh-keys-0.45.0/src/key.rs:53`（SSH_RSA）、`mac/mod.rs:66-72`（HMAC_SHA1 等） | 常量齐全，legacy 模式可直接拼列表 |

### 1.2 EasySSH 现有连接参数来源

| 取证点 | 位置 | 内容 |
|---|---|---|
| 主连接 | `src-tauri/src/ssh.rs:109-115` | `Arc::new(client::Config { keepalive_interval: Some(10s), inactivity_timeout: None, ..Default::default() })` → `client::connect_stream(config_cfg, stream, handler)` —— **`preferred` 未自定义，用库默认** |
| 跳板链连接 | `src-tauri/src/net.rs:275-281,346` | `hop_config()` 同样只设 keepalive，`..Default::default()` → `connect_stream` —— **同样未自定义** |
| `Preferred` 检索 | 全仓 grep `Preferred`/`client::Preferred` | **0 命中于业务代码**（仅 Cargo.lock 依赖行），确认现状无自定义白名单 |
| 透传链 | `src-tauri/src/lib.rs:186-191` → `ssh::connect` | `ConnectOpts`（types.rs）含 host/port/user/password/private_key/expected_fingerprint 等，**无算法相关字段** |

---

## 2. 白名单设计

### 2.1 默认白名单（strict 模式内容）

分两层："**显式白名单**"（本设计真正下发的 Preferred）与"**russh 0.45 能力约束**"（库里根本不存在的算法，写进白名单也没用）。

**strict 模式 Preferred（显式下发，覆盖库默认，消除"库默认漂移"风险）**

| 类别 | 下发列表 | 备注 |
|---|---|---|
| kex | `curve25519-sha256` → `curve25519-sha256@libssh.org` → `diffie-hellman-group16-sha512` → `diffie-hellman-group14-sha256` → `ext-info-c` → `kex-strict-c-v00@openssh.com` | 与 `SAFE_KEX_ORDER` 一致但显式声明；**禁** dh-group1-sha1、group14-sha1 |
| key（host key/公钥算法） | `ssh-ed25519` → `rsa-sha2-256` → `rsa-sha2-512` → `ecdsa-sha2-nistp256` → `ecdsa-sha2-nistp521` | **保留 rsa-sha2-256/512**（禁的是 `ssh-rsa` 这个 SHA-1 签名算法名，不是 RSA 密钥本身，见 §6 自查①）；ecdsa p384 可加可减，默认收进以减少攻击面为原则可裁到 p256/p521 |
| cipher | `chacha20-poly1305@openssh.com` → `aes256-gcm@openssh.com` → `aes128-ctr` → `aes192-ctr` → `aes256-ctr` | **禁所有 CBC 与 arcfour**；AES-GCM 只有 256 一档（能力约束，见 §2.4） |
| mac | `hmac-sha2-512-etm@openssh.com` → `hmac-sha2-256-etm@openssh.com` → `hmac-sha2-512` → `hmac-sha2-256` | 与库默认的差异：**剔除 hmac-sha1 / hmac-sha1-etm**（AEAD cipher 下 MAC 不参与协商，此收紧只影响 CTR 类 cipher 的老旧服务器，安全收益 > 兼容损失，legacy 开关兜底） |
| compression | `none`（+ flate2 feature 时的 `zlib`） | 保持库默认语义 |

### 2.2 禁用项与理由（对齐 §3.2① 原文）

| 禁用项 | 类别 | 理由 | strict 下是否彻底不协商 |
|---|---|---|---|
| `ssh-rsa` | key | SHA-1 签名；注意 russh 0.45 对 RSA 主机密钥的协商走 `rsa-sha2-256/512`，客户端不会选 ssh-rsa | 是 |
| `aes*-cbc` / `3des-cbc` | cipher | CBC 边界攻击（OpenSSH 6.2 后弃用）、3des 密钥块过短 | 是 |
| `diffie-hellman-group1-sha1` | kex | 1024-bit group + SHA-1 | 是 |
| `diffie-hellman-group14-sha1` | kex | SHA-1（group14 本身 2048bit 够，但 sha1 不收） | 是 |
| `arcfour*` | cipher | 流密码无完整性；**russh 0.45 根本未实现**（无 `Arcfour` 常量/实现，见 cipher/mod.rs 全量常量表），白名单里不写即不存在 | 天然 |
| `hmac-sha1*` | mac | SHA-1 MAC | 是（本设计相对库默认的增量收紧） |

### 2.3 兼容模式开关（`compat_mode: strict | legacy`）

**原则：不自动静默降级。strict 失败 → 用户看到带服务器算法列表的诊断错误 → 用户手动在会话设置里切 legacy → 重连成功后 UI 常驻提示"该服务器仅支持旧算法，已降级"。**

- **legacy Preferred**：在 strict 集合基础上**追加**（不是替换）：kex 追加 `diffie-hellman-group14-sha1`（group1-sha1 仅在追加后仍失败、用户二次确认时才考虑，默认不下发——避免退化到 1024bit group）；cipher 追加 `aes256-cbc` / `aes192-cbc` / `aes128-cbc` / `3des-cbc`；mac 追加 `hmac-sha1-etm@openssh.com` / `hmac-sha1`；key 追加 `ssh-rsa`（仅当用户的认证/主机密钥确为 RSA 且服务器过老时才有意义， russh 0.45 客户端侧对主机密钥算法需服务器提供对应列表）。
- **legacy 的天花板**：russh 0.45 不支持的旧算法（arcfour、dh-group-exchange）无法通过任何开关启用——legacy 救不了极少数只支持这些的服务器，错误信息需明确说明（§3）。
- **开关存放层级（会话级优先，全局为兜底）**：
  - 字段挂在**会话（Host）配置**上：`compat_mode: "strict" | "legacy"`，默认 `strict`，随会话经现有加密持久化链路落盘（`configstate` / backup_sync 的既有 schema 惯例，新增字段对旧配置向后兼容——缺省读作 strict）。
  - 另设**全局默认** `settings.sshCompatMode`（设置页一处），新会话继承全局值，单个会话可覆盖——满足"个别老设备"场景而不污染其余会话。
  - **为什么不在连接失败后自动记住降级**：违反"不自动静默降级"原则；记录的是用户显式选择，TOFU 同理（衔接 §4）。

### 2.4 russh 0.45 能力约束清单（capability，白名单写了也不生效）

| 算法 | 0.45 状态 | 何时有 |
|---|---|---|
| ML-KEM 混合 KEX（`mlkem768x25519-sha256` 等） | **无**（无 hybrid_mlkem.rs） | 0.46+ 引入；**且须 ≥0.63.0**（修复混合 KEX 不校验 X25519 零点：恶意 peer 可把 X25519 贡献压成零，退化成单算法交换——见网络结论引用） |
| `diffie-hellman-group-exchange-sha256` | 无 | 0.50.0-beta.46 |
| `aes128-gcm` / `aes192-gcm` | 无（仅 aes256-gcm） | —（OpenSSH 生态主流也只用 256 档） |
| `ssh-rsa` 作为签名算法 | 有常量、默认不启用 | 一直有（legacy 可选入） |

网络结论引用：[Russh — Lib.rs 版本线](https://lib.rs/crates/russh)（135 releases，0.46→0.66 演进）；[Debian bug 1149646 / CVE-2026-102824：russh <0.63.0 混合 ML-KEM 零点校验缺失](https://bugs.debian.org/cgi-bin/bugreport.cgi?bug=1149646&pow_referer=#1)；[russh 0.65.2 crates 页（"safe algorithms by default, with opt-in support for legacy ones"）](https://crates.xuanwu.openatom.cn/crate/russh?version=0.65.2#1)。

---

## 3. 错误与提示设计

russh 0.45 协商失败是**枚举变体（NoCommonKexAlgo 等）+ `log::debug!` 携带服务器列表**，错误对象本身不带服务器列表。设计分三层：

1. **错误分类映射（Rust 侧，`ssh.rs::connect` 失败分支）**：把 `russh::Error` 的协商变体映射为专用前缀，与既有 `FINGERPRINT_MISMATCH:` 模式（`ssh.rs:122`）同族：
   `ALGO_NEGOTIATION_FAIL:<category>:<msg>`，category ∈ kex|key|cipher|mac|compression。渲染端据此展示结构化弹窗。
2. **服务器算法列表的获取**：russh 0.45 只在 debug 日志里打印（`negotiation.rs:188-192` 等）。两个方案取其一：
   - **方案 A（推荐，Phase 1）**：EasySSH 既有 `tracing` 结构化日志链路（§4.3 观测性）里，为 `russh` crate 开启 debug target 且**仅在连接失败路径**回捞最近一条 "Could not find common .* algorithm, other side only supports ..." 日志行，解析出服务器列表注入错误信息。伪代码：
     ```text
     connect() 失败时:
       err = russh Error; if err is NoCommon{Kex,Key,Cipher,Mac,Compression}Algo:
         server_list = log_ring_buffer.pull_latest("other side only supports")  // 常驻环形缓冲 ~64 行
         return ALGO_NEGOTIATION_FAIL:<cat>:server_offers=[server_list] ours=[our_list]
     ```
   - **方案 B（Phase 2 可选增强）**：升级 russh ≥0.5x 后改用其错误携带服务器列表的实现（0.5x 系列已把协商错误结构化），届时直接取。
   - 展示形如：`算法协商失败（KEX）：服务器仅支持 [diffie-hellman-group1-sha1, ssh-rsa, aes256-cbc, …]，EasySSH 默认（安全模式）不接受。可在该会话设置中开启「旧服务器兼容模式」后重试。`
3. **降级成功提示**：legacy 连接成功后，终端状态徽章常驻黄色标记 + 会话列表行尾小图标，文案"该服务器仅支持旧算法，已降级（兼容模式）"；设置里可一键回 strict 重试。

---

## 4. 与 §3.2②（known_hosts 严格模式）/ §3.2③（TOFU 增强）的衔接

| 衔接点 | 设计 |
|---|---|
| TOFU 首次信任（§3.2③） | legacy 属"用户显式选择"，与 TOFU"首次信任"同层级：首次连接确认弹窗（`ssh.rs:74 None=>Ok(true)` 放行路径）增加一行算法摘要——把本次协商结果（kex/cipher/hostkey 算法名）随 `ConnectOutcome` 一并回传渲染端存库，TOFU 增强要的"显示算法"字段由本功能顺带补齐 |
| known_hosts 记录（§3.2②） | known_hosts 条目记录**主机密钥算法名**（`fingerprint_of` 所用 `PublicKey` 的 name，`ssh.rs:38-40`）；legacy 服务器若走 ssh-rsa，known_hosts 管理界面按算法名标红（SHA-1 警示） |
| 主机密钥轮换告警（§3.2②） | 严格模式语义不受 compat_mode 影响：compat 只管**算法协商**，主机密钥校验链（expected_fingerprint / check_server_key）两模式一致——降级算法 ≠ 放松身份校验，这条要写进 legacy 弹窗文案 |
| 诊断包（§4.3） | 协商记录（模式、下发表、服务器提供表、结果算法）进入诊断导出，支撑用户支持流程 |

---

## 5. 分阶段实现计划

### Phase 1：默认白名单硬编码 + 兼容开关（后端为主）

| 项 | 文件 | 预估行数 | 风险 |
|---|---|---|---|
| 白名单定义 | `src-tauri/src/ssh.rs`（新增 `preferred_strict()` / `preferred_legacy()` 两个纯函数 + 单测，或独立 `algo_pref.rs`） | ~80（含 ~40 单测） | 低：纯常量拼装；单测断言"strict 列表不含 ssh-rsa/CBC/group1" |
| 接入连接点 | `ssh.rs:109-113` 改 Config 构造读 compat_mode；`net.rs:275-281` hop_config 同步（跳板默认 strict，不做会话级） | ~15 | 低 |
| compat_mode 字段贯通 | `types.rs`（ConnectOpts + Host schema）、`configstate.rs`、渲染端会话编辑页一个下拉 | ~60（Rust ~25 + ui/js ~35） | 中：Host schema 加字段需过 backup_sync 合并逻辑，沿用"缺省=strict"向后兼容 |
| 错误映射 + 日志回捞 | `ssh.rs` 失败分支 + tracing 环形缓冲（若有现成 ring 无则简化为方案 A-lite：只报类别不带列表，列诊断包日志取列表） | ~50 | 中：环形缓冲是新组件，可先交付"类别+引导去诊断日志"版 |
| 降级提示 | ui 侧连接成功路径按 compat_mode 渲染徽章 | ~20 | 低 |

**Phase 1 合计约 220~260 行，风险整体低-中。**

### Phase 2：会话级覆盖 UI 完善

| 项 | 文件 | 预估行数 | 风险 |
|---|---|---|---|
| 会话编辑页"SSH 算法模式"独立控件（strict/legacy/跟随全局三态） | ui 会话编辑（`ui/js` + `index.html`） | ~80 | 低 |
| 诊断弹窗：协商失败时展示服务器算法列表并一键切 legacy | ui 连接错误处理 + `tauri-bridge.js` 新命令 `get_last_negotiation` | ~90 | 中：依赖 Phase 1 错误信息质量 |
| 全局设置页开关 | ui 设置页 | ~30 | 低 |

**Phase 2 合计约 200 行。**

### 能力边界最终结论（关键问题正面回答）

- **白名单 + 兼容开关：russh 0.45 内可完成**（§0 三条依据；Preferred 五字段公开可写，库默认已是白名单态，legacy 常量齐全）。
- **需要 0.5x 的**：ML-KEM 混合（且至少 0.63）、group-exchange、结构化协商错误（方案 B）。故 Phase 1/2 均不等 russh；仅"错误信息携带服务器列表"的优雅实现与 ML-KEM 上车留待升级。

---

## 6. 为什么列 v5.4 是合理的（论证）

- **合理性**：v4→v5.3.10 的每次发布都挤在 UI/同步/发布流水线高优先项之间，§3.2① 是"隐性收紧"——**现状（库默认）实际上已经禁了 ssh-rsa/CBC/group1**，用户风险敞口比方案原文假设的小，排后不产生额外风险暴露；且 legacy 开关 + 错误提示 + UI 属中等工程量，放 v5.4 与 known_hosts 严格模式（§3.2②，M3）同批做共享"诊断与提示"基建，节省量约 Phase 2 的一半。
- **需要修正的部分**：`docs/方案核实-第三版-20261213.md:40` 的"阻塞于 russh 升级"定性**不成立**——本设计证明 strict 白名单 0.45 即可落地。建议在 v5.4 规划里：①把 §3.2① 从 TD-1 解绑；②TD-1（russh 0.5x）改为只阻塞 ML-KEM 与结构化协商错误两个子项；③v5.4 交付时补一条"算法协商结果入 TOFU 记录"，与 §3.2③ 合并验收。

---

## 附：交付自查三问

1. **ssh-rsa 禁的是签名算法还是密钥类型？rsa-sha2-256 保留吗？**
   禁的是**签名算法名**（`ssh-rsa` = RSA + SHA-1），不是 RSA 密钥类型。`rsa-sha2-256`/`rsa-sha2-512`（RSA + SHA-2）**必须保留**——否则所有仅 RSA 主机密钥/用户密钥的老服务器都连不上。russh 0.45 默认列表已如此（`negotiation.rs:109-115`），本设计只是显式化。
2. **legacy 开关默认值？**
   默认 `strict`。会话级与全局默认均为 strict；legacy 只能由用户在 strict 失败、看到诊断提示后手动开启，且开启后连接成功必须常驻"已降级"提示。不做失败自动记忆。
3. **协商失败错误信息怎么拿到服务器算法列表？**
   russh 0.45 把服务器列表只写进 `log::debug!`（`negotiation.rs:188-192`），错误枚举（`NoCommonKexAlgo` 等）不含列表。Phase 1 方案：连接失败路径回捞最近一条 "other side only supports ..." debug 日志（常驻小环形缓冲）解析注入用户错误；升级 russh ≥0.5x 后可直接用其结构化协商错误（方案 B）。

> 证伪记录（我排除了什么）：①grep 全仓 `Preferred`/`client::Preferred` 业务代码 0 命中（搜法：`Preferred|client::Preferred`，范围 `src-tauri/src`），确认现状无自定义白名单，不是"已有但换了名字"；②russh 0.45 的 `cipher/mod.rs:73-93` 全量常量表已读，确认 arcfour 无常量（legacy 也给不出 arcfour）、CBC/GCM 边界如 §2.4，不是凭印象写的 capability 清单；③跳板链路径 `net.rs:275-281` 单独查过，`hop_config` 同样走默认 Preferred——白名单接入点必须两处同步，只改 `ssh.rs` 会漏跳板。
