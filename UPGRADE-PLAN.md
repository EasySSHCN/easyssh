# EasySSH v4 升级设计方案

> 基线：EasySSH v4.2.3（Tauri 2 + russh 0.45 + russh-sftp 2，Windows/MSVC）。
> 本文所有"现状证据"均来自当前源码核对，标注了文件与行号。

---

## 0. 结论摘要

| 维度 | 核心动作 | 预期收益 |
|---|---|---|
| 功能扩展 | 分屏/广播输入/触发器、跳板机、SOCKS5 动态转发、SFTP 双栏拖拽、导入其他客户端会话 | 核心竞争力对齐 SecureCRT/MobaXterm |
| 执行效率 | CI 流水线、dev 热重载、构建缓存、命令面板 | 迭代周期从天级降到小时级 |
| 安全强化 | DPAPI 绑定密钥、Ed25519 更新签名、Argon2id、依赖审计、CSP 收紧 | 从"本机可解密"到"跨机不可解密"；更新链防服务端沦陷 |
| 冗余加强 | 单实例、原子配置写、自动重连、断点续传、通道自愈 | 消除配置损坏/丢会话类故障 |
| 性能加强 | 输出批量合并、二进制 IPC、传输并发闸门、进度节流、WebGL 渲染 | 高吞吐输出 IPC 事件降 ≥90%，传输吞吐 2.5×+ |

**P0 阶段另有 5 个真实缺陷修复**（见 §2），其中 2 个是正确性 bug（SFTP 跨会话串通道、输出风暴），建议优先于一切新功能。

---

## 1. 现状基线（代码核对结论）

| 模块 | 现状 | 证据 | 评价 |
|---|---|---|---|
| SSH 连接 | russh，keepalive 10s，密码/私钥/keyboard-interactive 三种认证 | `ssh.rs:93-97, 115+` | 良好 |
| 主机指纹 | TOFU + 期望指纹严格比对，不匹配返回 `FINGERPRINT_MISMATCH` | `ssh.rs:53-63, 104-108` | 达到 MITM 防护基线 |
| 终端输出 | **每个 ChannelMsg::Data 分片单独 `emit("ssh-data")` + JSON 序列化** | `ssh.rs:213-224` | ⚠ 高吞吐时 IPC 风暴 |
| SFTP 通道管理 | `open()` 直接 `for (k,_) in m.iter() { return Ok(*k) }` **返回任意已有通道** | `sftp.rs:29-34` | ⚠ 真实 bug：多标签并发用 SFTP 会串会话 |
| 传输队列 | 每任务立即 spawn，无并发上限；进度经事件推送 | `xfer.rs:53-80` | ⚠ 大量文件时并发失控 |
| 端口转发 | 已实现本地转发（监听 accept → direct-tcpip） | `pf.rs:59-152` | 良好，缺远程/动态 |
| 口令存储 | DEK(32B) 落盘 `config.key`，密码 AES 加密；主密码 PBKDF2 包裹 DEK | `configstate.rs` + `easyssh-core/crypto.rs` | 中等：配置文件拷走即可解密 |
| 更新通道 | AES-256-GCM 信封 + HMAC 校验（对称密钥 `update-keys.json`，发布包已脱敏） | `updater.rs` / `update_flow.rs` | ⚠ 对称密钥无法抵抗服务端侧沦陷 |
| Release 配置 | `opt-level="z"`、LTO、strip、panic=abort | `Cargo.toml:32-37` | 体积优先，交互可调优 |
| 渲染 | xterm.js 逐事件 write；UI 对用户数据用 `escH()` 转义 | `renderer.js:696-699` | 良好 |
| 错误处理 | 桥接层大量 `.catch(()=>{})` 静默吞错 | `tauri-bridge.js:150-152` | ⚠ 故障不可观测 |
| 配置写入 | 单文件直写（未见 temp+rename 证据，需代码复核） | `configstate.rs:53+` | ⚠ 崩溃可能损坏 |

---

## 2. P0：硬伤修复（预计 8–10 人日）

### 2.1 SFTP 通道按会话隔离（正确性 bug）
- **问题**：`sftp::open()` 忽略 `session_id`，直接复用 Map 中任意通道。两个标签页都开 SFTP 时，B 标签的 SFTP 操作**可能作用到 A 标签的服务器**。
- **方案**：`HashMap<session_id, sftp_id>` 映射；`open()` 先查本会话；会话断开时联动清理（`ssh-closed` → 移除映射）。渲染端 `__sftpCache` 同步失效。
- **验收**：两标签连两台不同服务器，分别 SFTP 建同名目录，确认互不干扰。

### 2.2 终端输出批量合并（性能热点）
- **问题**：`ssh.rs:216/219` 每收到一个 SSH 数据包就发一次 JSON 事件。`cat 大文件` / `top` / `yes` 场景下每秒数百到数千次 IPC，WebView2 与主线程均被拖慢。
- **方案**（分两步，先低风险后激进）：
  1. Rust 侧聚合：`select!` 中数据仅入缓冲区，每 **8–12ms** 或攒满 **32KB** 再 `emit` 一次；
  2. 中期升级 Tauri 2 二进制 IPC（`tauri::ipc::Response` / `Vec<u8>`），渲染端 `TextDecoder('utf-8', {stream:true})` 流式解码避免多字节字符截断；渲染端用 `requestAnimationFrame` 合并写入 xterm。
- **验收**：`seq 1 3000000` 输出完成时间对比基线下降 ≥40%；每秒 IPC 事件数降 ≥90%。

### 2.3 传输并发闸门与进度节流
- **方案**：`tokio::sync::Semaphore`（默认 4 并发，可配置 1–8）；进度事件节流为 **100ms 或 1% 增量** 取先到者；读写块 32KB→**64–128KB**；多文件总吞吐随并发提升后限速避免挤占终端。
- **验收**：4 个 500MB 文件并行下载总耗时对比串行 ≥2.5×；UI 无卡顿。

### 2.4 单实例 + 原子配置写
- **方案**：`tauri-plugin-single-instance`（二次启动唤起既有窗口）；`save_value` 改为 `写 tmp → fsync → rename`，保留最近 3 份 `config.json.bak.N`；启动时 JSON 解析失败自动回退最新有效备份并提示。
- **验收**：崩溃注入（进程 kill -9 循环 1000 次）后配置可读率 100%。

### 2.5 失败可观测
- **方案**：桥接层移除无差别 `.catch(()=>{})`，统一转 `{ok:false,message}` 或写状态栏；新增「诊断日志」面板（环形缓冲 500 条，可导出，敏感字段脱敏）。
- **验收**：断开服务器的瞬间，SFTP/写操作均出现明确报错而非静默。

---

## 3. 安全强化专项（预计 10–15 人日）

### 3.1 密钥落盘加固（P0 级安全项）✅ R-20261203-002/S-02 已落地（2026-12-03）
- **现状风险**：`config.json` + `config.key` 拷贝到任意机器即可解密全部保存的密码（无主密码时）。
- **方案**：
  1. **Windows DPAPI 绑定**：DEK 用 `CryptProtectData`（当前用户域）二次包裹后落盘；换用户/换机器无法解密；
     ✅ 已落地：config.key 落盘格式 `dpapi:<base64>`（easyssh-core/config.rs dpapi 模块，CryptProtectData 当前用户域 + 应用熵绑定）；三代读兼容（dpapi: 文本 → ESSHDPAPI1 旧二进制 → 32B 裸 key 首次加载自动迁移，写前滚动备份 config.key.bak.1~5）；非 Windows 保持 0600 裸密钥文件现行为；解密失败明确提示并指向「设置→备份与同步→导出 .esshbak」便携包；DEK/明文缓冲 zeroize（§3.3 顺带收口）。
  2. **迁移通道**：提供"导出便携包"（主密码 PBKDF2/Argon2id 加密），保持跨机携带能力；
     ✅ 已具备：.esshbak Argon2id 信封（backup_sync.rs），DPAPI 失败文案已指路。
  3. **主密码 KDF 升级**：读旧 PBKDF2、写新 Argon2id（m=64MB, t=3, p=1），带版本前缀；首次解锁后透明迁移；
     ✅ 此前已落地（wrap:v3 Argon2id 默认化，crypto.rs/configstate.rs）。
  4. 私钥文件权限检查：ACL 宽泛（Everyone 可读）时启动告警。（待排期）
- **验收**：把 `config.json/config.key` 拷到另一 Windows 用户下启动 → 密码不可用且有明确提示。
  ✅ 新增单测：dpapi_text_roundtrip / bare_key_auto_migrates_with_rolling_backup / unprotect_failure_reports_portable_backup_hint。

### 3.2 更新链签名升级（防服务端沦陷）✅ R-20261203-002/S-01 已落地（2026-12-03）
- **现状**：单一 HMAC 对称密钥，密钥即发布权限；服务端被攻破即可下发任意代码。
- **方案**：改为 **Ed25519 分离签名**——发布机持有私钥，客户端内置公钥验签（签名覆盖：版本号+文件 SHA256+清单有效期）；保留 HMAC 通道 30 天兼容期后移除；增加版本号防回滚（已有）+ 签名时间窗口校验。
  ✅ 兼容期（2026-11-03 起）已结束并收口：updater.rs 移除 OTA_SIG_STRICT 常量与「缺 ed25519 字段回落 v4 信封」分支——缺字段清单明确拒绝并提示手动下载；检测/下载信封（HMAC 时效）与加密包通道保留（现役下载链路），update-keys.json 从部署形态退役（密钥归档 secrets-vault\easyssh\，构建期经 EASYSSH_UPDATE_KEYS env 或 vault 路径注入，exe 同目录文件读取已移除）；信封死代码清理（hmac_sha256_hex/b64e/fallback 分支）。
- **验收**：篡改 exe/清单任一字节 → 升级被拒并提示签名无效。
  ✅ 新增单测：verify_rejects_missing_signature_with_manual_download_hint / verify_rejects_bad_signature / verify_accepts_valid_signature（updater.rs tests）。

### 3.3 其他 ✅ zeroize 项已落地（R-20261203-002/S-02 顺带收口，2026-12-03）
- `cargo-audit` + `cargo-deny` 进 CI，阻断已知漏洞依赖；
- CSP 从 `null` 收紧为显式策略（`default-src 'self'`；`style-src 'self' 'unsafe-inline'`），自定义 `tauri` 协议资源白名单；
- 终端超链接（OSC 8）默认**不自动打开**，需 Ctrl+点击并显示完整 URL 确认；
- 剪贴板：复制内容超长/含控制字符时提示；禁止远端 OSC 52 写剪贴板（xterm 默认未实现，保持关闭）；
- 内存敏感数据零化：密码/私钥缓冲用 `zeroize` 清理。
  ✅ 已落地：easyssh-core crypto.rs（unwrap_dek 返回 Zeroizing<Vec<u8>>，wrap/unwrap KEK 派生缓冲 Zeroizing，解密失败路径密文缓冲显式清零）+ configstate.rs（内存 DEK Zeroizing 持有，替换/drop 自动清零）。

---

## 4. 执行效率提升（预计 4–6 人日）

1. **CI 流水线**（GitHub Actions `windows-latest`）：PR 触发 `cargo fmt --check`、`clippy`、`node --check`、单测；tag 触发 release 构建 → 自动产出 `portable.exe + zip + SHA256` + 签名清单，替代本机手工脚本（本机脚本保留为离线兜底）。
2. **开发热重载**：`tauri dev` + `ui/` 前端热更新（当前 ui 嵌入 exe，改 UI 需整包重编 ≈1 分钟；dev 模式改前端秒级生效）。
3. **构建缓存**：`sccache` + workspace 级增量；UI-only 变更走独立构建 profile 减少 LTO 重链（LTO 对 UI 变更增益低，可 dev 关 LTO）。
4. **发布自动化增强**：脚本自动写 README「版本更新历史记录」模板条目 + `SHA256SUMS` 清单 + 只保留最近 3 版本。
5. **命令面板**（Ctrl+K）：快速连接/切换标签/执行快捷命令，减少鼠标路径。

---

## 5. 冗余/健壮性加强（预计 8–12 人日）

| 项 | 方案 | 说明 |
|---|---|---|
| 自动重连 | 断线检测（keepalive 失败）→ 指数退避重连（1s/2s/4s…上限 30s，可关） | 现有"按回车重连"保留为手动覆盖 |
| 重连后自愈 | 重连成功自动恢复：打开的端口转发记录、SFTP 当前路径、终端尺寸 | 重连后状态可见（状态栏提示"已自动重连"） |
| 传输断点续传 | 下载写 `.part` 临时文件 + rename；上传按远端 size 偏移续传；失败自动重试 3 次 | 大文件/弱网核心体验 |
| 队列持久化 | 未完成任务落盘，重启后可恢复（可选） | 防止误关窗丢任务 |
| SFTP 通道自愈 | SFTP 请求失败且通道失效 → 自动重开通道并重试一次；失败则提示重新连接 | 配合 §2.1 |
| 边界防护 | 超长路径、中文/空格、>10k 条目目录（虚拟滚动或分页）、远端符号链接循环 | 防止 UI 卡死 |
| 崩溃恢复 | 标签页/分组/窗口位置持久化；会话日志流式落盘（已有开关） | 重启后"接着用" |

---

## 6. 功能需求扩展（按价值/成本排序）

### 6.1 终端能力（高价值、低成本优先）
| 功能 | 说明 | 成本 |
|---|---|---|
| 分屏（水平/垂直） | 一个窗口内多终端并排 | 中 |
| 广播输入 | 向选中的多个会话同时发送键入（SecureCRT 亮点） | 中 |
| 触发器/自动应答 | 匹配远端输出正则 → 自动发送命令（如 `[sudo] password`），带安全确认开关 | 中 |
| 会话录制 | asciinema v2 格式录制，可回放/审计 | 低 |
| 关键字高亮 | 输出命中规则（ERROR/WARN）行着色 + 侧边跳转 | 低 |
| 日志搜索 | 会话日志内全文检索 | 低 |

### 6.2 连接能力（差异化）
| 功能 | 说明 | 成本 |
|---|---|---|
| 跳板机/多级 ProxyJump | 会话配置 `proxy: [{host,port,user,auth}]`，逐级开 direct-tcpip | 中高 |
| SOCKS5 动态转发（-D） | 监听本地 SOCKS5，复用现有直接通道 | 中 |
| 远程转发（-R） | 反向隧道（需 remote-forward 请求） | 中 |
| SSH Agent | 复用 Windows OpenSSH agent（named pipe `\\.\pipe\openssh-ssh-agent`） | 中 |
| 证书认证 / FIDO2 | ssh 证书、硬件密钥（SK） | 中高 |
| HTTP/SOCKS 代理出站 | 连接前置代理 | 低中 |

### 6.3 SFTP 体验
| 功能 | 说明 | 成本 |
|---|---|---|
| 双栏本地/远端 | 本地目录树 + 远端并排，拖拽互传 | 中 |
| 拖拽上传 | Tauri `drag-drop` 事件取本地路径（WebView2 沙箱下需主进程） | 中 |
| 权限/属主编辑 | chmod/chown、符号链接、硬链接查看 | 低 |
| 远端搜索 | SFTP 递归搜索（异步、可取消） | 低 |
| 目录对比/同步 | 简易双向差异 + 单侧同步 | 中高 |
| 在线解压 | tar/zip 远端解压（调用远端 `tar`/`unzip` 或流式） | 中 |

### 6.4 生态
- **导入会话**：PuTTY / SecureCRT / Xshell / Termius JSON、`~/.ssh/config`；
- **跨平台**：Tauri 天然支持 macOS/Linux 构建，UI 与后端几乎零改动（WebView2 → WKWebView/WebKitGTK，`webview2-com` 为 Windows 专属需条件编译）；
- **`easyssh://` 协议**：网页/文档一键打开连接；
- **配置云同步（可选，端到端加密）**：主密码派生密钥加密后同步到用户选择位置，官方不持有明文。

---

## 7. 性能专项目标（量化）

| 指标 | 基线（v4.2.3） | 目标 | 验证方法 |
|---|---|---|---|
| 高吞吐输出 IPC 事件 | 每数据包 1 次 | ≤10%（批合并后） | 统计 `ssh-data` 事件数 |
| `seq 1 3000000` 渲染完成 | 实测 | 提升 ≥40% | 计时脚本 |
| 4×500MB 并发下载 | 串行 | ≥2.5× 吞吐 | 弱网/千兆环境 |
| 8 会话 × 24h 内存 | 实测 | <300MB 且无增长 | 任务管理器/进程采样 |
| 启动到可输入 | 实测 | <1.5s | 冷启动计时 |
| 配置崩溃安全 | 未保障 | 1000 次 kill 注入 0 损坏 | 注入脚本 |
| 大目录（10k 项）SFTP | 可能卡顿 | 滚动流畅（虚拟化） | 人工+帧率 |

> 建议先跑一轮基线实测（本机可做），把"实测"列补成具体数字后再定目标值，避免拍脑袋。

---

## 8. 路线图（建议）

### v4.3（约 1 个月）—— 稳定性与性能
- P0 全部修复（§2：SFTP 隔离、输出合并、传输闸门、单实例+原子写、可观测）
- CI 流水线 + 自动发版
- 自动重连 + SFTP 通道自愈
- 基线性能实测报告

### v4.4（2–3 个月）—— 安全与终端增强
- DPAPI + Argon2id + 私钥权限告警 + zeroize
- Ed25519 更新签名（保留 HMAC 兼容期）
- 分屏 / 广播输入 / 触发器 / 会话录制
- SFTP 双栏 + 拖拽 + 权限编辑 + 远端搜索
- 传输断点续传 + 队列持久化

### v5.0（3–6 个月）—— 连接能力与生态
- 跳板机 ProxyJump、SOCKS5 动态转发、远程转发、SSH Agent
- macOS/Linux 构建
- 会话导入（PuTTY/SecureCRT/Xshell/ssh_config）
- 配置云同步（E2E 加密）
- `easyssh://` 协议

优先级取决于你的用户画像：偏"个人效率"则先做分屏/触发器；偏"运维/企业"则先做跳板机/审计/证书。

---

## 9. 风险与取舍

1. **二进制 IPC**：需处理 UTF-8 多字节跨包截断（流式 TextDecoder），并注意 Tauri IPC 大小上限（分片保持在 ≤256KB）。备选：保留 JSON 但 8ms 聚合，风险更低、收益已有 80%。
2. **DPAPI 绑定**：会破坏"配置随意拷贝"的便携特性 → 必须同批交付"便携迁移包"能力，否则老用户升级受阻。
3. **Ed25519 签名**：官方私钥保管责任重大；需保留回滚预案（签名失效时提示手动下载）。
4. **opt-level 从 z 调 s/3**：exe 体积 +10–20%（15MB→17MB 量级），可接受；建议单独 profile 实测后决定。
5. **触发器/广播**：误触发可造成生产事故 → 默认关闭、按会话显式启用、危险命令二次确认。
6. **单实例**：个别用户有"双开对比"习惯 → 提供 `--allow-multi-instance` 启动参数逃生门。

---

## 附录：本轮已落地的基础修复（已在 v4.2.3 本地构建中）
- 默认快捷命令种子（11 条，与 3.x/官方 exe 对齐）
- SFTP 右键删除/新建目录：参数名修复 + 递归删除 + 错误包装
- 发布流程：单文件 portable exe + 单文件 zip（见 `RELEASE.md`）
