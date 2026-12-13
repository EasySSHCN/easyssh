# §1.1③ trzsz / Zmodem（rz/sz）文件传输协议 —— 实现设计稿

> 版本：v1.0（2026-12-14，设计稿，未含产品代码）
> 对应方案条目：`docs/v4-升级设计方案.md:48`（"终端内直接拖拽传文件，走已有 xfer 通道"）
> 现状：**未落实**（`docs/方案逐条核实-20261213.md:16`：`git grep trzsz|zmodem` 0 命中）

---

## 0. 最重要的结论先行（推翻任务预设）

**"trzsz-rs（https://github.com/trzsz/trzsz-rs，Rust 版）可直接依赖"这一预设不成立**：

- `https://api.github.com/repos/trzsz/trzsz-rs` → **HTTP 404**（仓库不存在）；
- `https://crates.io/api/v1/crates/trzsz` → **HTTP 404**（"crate `trzsz` does not exist"）；
- trzsz 官方的 Rust 相关产物只有 **trzsz-ssh（tssh）**，且它是 **Go** 实现（`https://github.com/trzsz/trzsz-ssh`，MIT），不是库；
- crates.io 上目前**没有可用的 trzsz 协议库**（Go/JS/TS 版齐全，Rust 版缺失）。

⇒ **架构选型反转**：协议状态机放在 **前端 WebView（JS）**，用现成 npm 包 **`trzsz2@1.3.0`**（MIT，纯协议实现，无 fs/browser 依赖，专为 xterm.js webshell 设计）+ 可选 `trzsz@1.1.5`（MIT）。Rust 侧只做**字节透明管道**（不解析协议）。这反而更贴合 EasySSH 架构：数据本来就在 `ui/js/terminal.js` 与 xterm.js 之间流转，无需跨 IPC 往返；且 trzsz 协议本身是文本/ base64 友好设计，恰好规避了本项目最大的坑（见 §3.1，`ssh.rs` 的 UTF-8 lossy flush）。

---

## 1. 协议现状调研

### 1.1 trzsz 与传统 Zmodem 的关系

| 维度 | lrzsz (rz/sz, Zmodem) | trzsz (trz/tsz) |
|---|---|---|
| 协议 | 二进制 Zmodem（0x18 ZDLE 转义、8-bit 数据） | 自研**文本协议**（TS/TSI/TSZ 帧前缀，内容 base64） |
| tmux/screen | ❌ 完全失效（进 tmux 后 rz 卡死/不弹窗） | ✅ 原生兼容，任意嵌套 tmux、docker-exec、跳板机 |
| 目录传输 | ❌ 仅单文件 | ✅ 支持目录、进度条、断点续传 |
| 带宽效率 | 二进制直传略高 | base64 +33% 开销，可用 zstd 压缩缓解 |

来源：[NAVYSUMMER 对比随笔](https://www.cnblogs.com/navysummer/p/archive/2026/06/03#1)、[trzsz-go 官方中文文档](https://trzsz.github.io/cn/go)。

**trzsz 协议格式要点**（依 `trzsz2@1.3.0/dist/esm/comm.js` 源码，[jsdelivr](https://cdn.jsdelivr.net/npm/trzsz2@1.3.0/dist/esm/comm.js.map)）：
- 服务端（`trz`/`tsz`）发出以 `::TSI::`/`::TSZ::`/`::TRZSZ::` 等前缀的**文本帧**（TSI = 握手/参数协商：版本、是否支持 base64、压缩档位；TSZ = 数据帧：base64 编码分块，`::SAVE::`/`::ACK::` 等控制帧）；
- 全帧是 **7-bit ASCII 安全**的（base64 + 文本控制符），可在任何 PTY/回显链路里跑 —— 这是它兼容 tmux 的根本原因；
- 浏览器端库 `trzsz2` 提供 `TrzszTransfer` 状态机 + `ProgressMonitor` + `TrzszOptions`，输入输出即 `string`（文本帧），无需二进制。

**传统 Zmodem**：二进制协议（`0x18` ZDLE 转义、全 8-bit 数据），xterm.js 下需 8-bit 透明通路；前端参考实现 `zmodem-ts`/`zmodem.js`（[npm zmodem-ts](https://www.npmjs.com/package/zmodem-ts/v/1.0.2)，xterm addon 形态，`String.fromCharCode.apply` 写入终端）。

### 1.2 russh 0.45 能否承载

**能**。rz/sz/trzsz 是**终端带内协议**——数据走 shell 的 PTY channel，与普通终端输出同一条 `ChannelMsg::Data` 流，**不需要独立通道**，也不需要 russh 升级：

- PTY 打开：`src-tauri/src/ssh.rs:152` `request_pty(false, "xterm-256color", ...)` + `:156 request_shell`；
- 输出流：`ssh.rs:210` `ChannelMsg::Data | ExtendedData` → 批量合并（10ms/32KB，`ssh.rs:177-178`）→ `app.emit("ssh-data")`；
- 输入流：`ssh.rs:203` `channel.data(&data[..])`（由 mpsc `input_tx` 供给，`ssh.rs:160`）。

russh 0.45 的 channel 窗口/流控是标准 SSH flow-control，跑 base64 文本帧（每帧几 KB、节流协议驱动）压力与"cat 一个大文本"同级；**真正限制吞吐的是 §3.1 指出的 IPC 批量路径，不是 russh**。注意 trzsz 协议由**接收方 ACK 驱动**（发一帧等一 ACK），天然限流，大文件吞吐受 RTT 影响（>50ms RTT 时约 1–3 MB/s），这是协议特性而非 EasySSH 缺陷。

### 1.3 主流实现参考

| 实现 | 语言 | license | 结论 |
|---|---|---|---|
| [trzsz2 (npm)](https://cdn.jsdelivr.net/npm/trzsz2@1.3.0/dist/esm/comm.js.map) | JS/TS（纯协议库，含 progress/comm 分模块） | **MIT** | ✅ **选它**：前端直接用，专为 webshell/xterm.js 设计 |
| [trzsz (npm) 1.1.5](https://app.unpkg.com/trzsz@1.1.5/files/LICENSE) | JS | MIT | 上游原版，功能同上，trzsz2 是社区续作 |
| [trzsz-go](https://pkg.go.dev/github.com/trzsz/trzsz-go@v1.2.0) | Go | MIT | 仅参考协议行为（relay 模式语义） |
| [trzsz-ssh (tssh)](https://github.com/trzsz/trzsz-ssh)（[LICENSE MIT](https://raw.githubusercontent.com/trzsz/trzsz-ssh/v0.1.20/LICENSE)） | Go | MIT | 参考 zmodem 兼容层与 `--dragfile` 交互 |
| trzsz-rs / crates.io `trzsz` | — | — | ❌ **不存在**（见 §0） |
| [zmodem-ts](https://www.npmjs.com/package/zmodem-ts/v/1.0.2) | JS | MIT | Phase 3 备选（xterm addon 形态） |

### 1.4 必读安全前科（Tabby CVE）

[Tabby GHSA-qr3x-j8g9-xhf6 / CVE-2026-45036](https://github.com/Eugeny/tabby/security/advisories/GHSA-qr3x-j8g9-xhf6)：Tabby 在终端输出上装了 ZMODEM middleware，**检测到 ZRQINIT 就自动 confirm 并回写协议字节到 PTY** ⇒ 攻击者只需让用户 `cat` 一个含 Zmodem 头的文件即可注入 PTY 输入（<1.0.233 受影响）。**EasySSH 必须吸取**：协议激活一律**弹窗让用户确认**（"检测到 rz/sz 传输，是否开始？"），绝不自动 confirm（见 §3.2 确认交互）。

---

## 2. 与 EasySSH 现有架构的融合设计

### 2.1 现有数据通路（读码结论）

前端（`ui/js/terminal.js`）：

| 融入点 | 位置 | 现状 |
|---|---|---|
| 输入上行 | `terminal.js:107-114`（`term.onData((d) => window.easyssh.write(pane.id, d))`） | 键盘字符 → Tauri command `write` |
| 输出下行 | `terminal.js:1153-1166`（`window.easyssh.onData((id, data) => { ... hit.pane.term.write(data); 镜像同步 })`） | Tauri event `ssh-data` → xterm |
| 早到数据缓存 | `terminal.js:1137-1152`（`earlyData` Map，窗格注册前缓冲） | 拦截层也需在此兜住传输帧 |
| 广播分发 | `terminal.js:1404`（`window.easyssh.write(p.id, d)`） | 传输态的窗格应从广播目标中剔除 |
| 剪贴板粘贴 | `terminal.js:528-533`（`term.paste(text)` → 走 onData） | 传输态中禁用普通输入 |

后端（`src-tauri/src/ssh.rs`）：

| 融入点 | 位置 | 现状 |
|---|---|---|
| PTY 建立 | `ssh.rs:147-158` | `channel_open_session` → `request_pty` → `request_shell` |
| 输出批量 flush | `ssh.rs:174-196` | **10ms/32KB 合批 + `String::from_utf8_lossy`**（见 §3.1 大坑） |
| 输出事件 | `ssh.rs:194` | `app.emit("ssh-data", {id, data})`，data 是 **String** |
| 输入写入 | `ssh.rs:203`、`ssh.rs:243+`（`pub async fn write`，参数 `data: &str`） | 输入也是 **String**，UTF-8 重新编码 |
| resize | `ssh.rs:205-207` | `channel.window_change` |

### 2.2 关键坑：输出链路的 UTF-8 lossy 会毁掉二进制协议

`ssh.rs:187-191`：flush 时用 `std::str::from_utf8` 找完整前缀，**无效字节直接 `from_utf8_lossy` 替换为 U+FFFD**——这是为终端显示做的正确设计，但对 Zmodem（二进制）是致命的：传输中的非 UTF-8 字节会被吞成 `?`。

两个方案：

- **A（推荐，trzsz 主路径）**：trzsz 帧是纯 base64 文本，UTF-8 安全，**现有通路零改动即可承载**；只在检测到传输态时把 `ssh-data` 事件**同时镜像**一份给协议层（协议层拿到文本帧，xterm 照常显示 trzsz 自带的进度条输出——与 WebShell 生态同款体验）。
- **B（Zmodem 兼容必须，Phase 3）**：新增一条**二进制旁路事件** `ssh-bin-data`（payload 用 base64 字符串或 `Vec<u8>` 直 emit），条件开启：仅当会话进入 zmodem 传输态时，flush 分流——原始字节整批走旁路事件（不做 lossy），UI 侧解码喂 zmodem 库、并决定哪些协议响应要写回。旁路不影响普通显示路径。

输入侧同理：现有 `write` 是 `&str`（`ssh.rs:243`），trzsz 的响应是文本（OK）；zmodem 响应是二进制 → 新增 `write_binary(id, base64)` command，Rust 侧 base64 解码后 `channel.data(&bytes)`（`ssh.rs:203` 同一写入点）。

### 2.3 接入点设计（伪代码，不落产品代码）

```
ui/js/trzsz-bridge.js（新文件，唯一协议状态机持有者）

onDataHook(id, data):                     # 包在 terminal.js:1153 onData 入口最前面
    active = transferMap.get(id)
    if active:
        active.feed(data)                 # 文本帧喂 TrzszTransfer
        # trzsz2 输出：待发文本 → window.easyssh.writeBinary/write(id, frame)
        #               进度/完成/失败 → emit TrzszProgress 事件给 UI 层
        if active.done: transferMap.delete(id); setStatus(id, null)
        return "consumed"                 # 不再喂 xterm（或按库要求选择性喂）

输入 Hook（terminal.js:107 onData 内）：
    if transferMap.get(pane.id): return   # 传输态吞掉用户键盘（避免把按键当协议字节发）

检测：trzsz2 在"普通输出"模式下扫描 `::TRZSZ::`/`::TSI::`/ZMODEM 前缀 →
    命中 ⇒ 弹确认对话框（学 Tabby 教训，绝不自动 confirm）
    用户同意 ⇒ transferMap.set(id, new TrzszTransfer(...))
```

### 2.4 上传/下载入口

- **拖拽上传**（v4 方案原文"终端内直接拖拽"）：`terminal.js` 窗格容器加 `dragover/drop` 监听 → 取 `File` 列表 → 若远端 shell 存在 `trz`（探测：`command -v trz`，失败提示用户 `tssh --install-trzsz` 等价说明）→ 自动写入 `trz\r` 命令并进入传输态后喂文件；
- **右键菜单**：`Sz 到本地…`（输入 `tsz <选中/输入路径>`）、`上传文件…`（复用现有 SFTP 文件选择器 UI 的多选能力）；
- **下载落盘**：`TrzszProgress` 事件 → `showSaveFilePicker`（WebView2 支持）或复用 SFTP 下载的既有保存流程。

### 2.5 与 SFTP 通道的关系

**并存，不互斥，明确分工**：
- SFTP（`xfer` 通道，独立子通道 + 断点续传 + 目录树）＝ 结构化文件管理（SFTP 面板、批量、断点）；
- trzsz（PTY 带内）＝ "不关心远端路径/没装 SFTP 子系统/只有 shell" 的轻量场景；
- 无自动降级链路（两者失败模式不同：SFTP 失败=通道/权限，trzsz 失败=远端没装 trz/tsz）。仅在**远端无 trz/tsz** 时 UI 提示"改用 SFTP 面板"，给一条引导文案即可，不做静默切换（静默切换违反 AGENTS"点击后必须有可观测状态变化"自查原则）。

---

## 3. 分阶段实现计划

### Phase 1：协议接入 + 数据流拦截（M4 批，v5.4.x）

| 文件 | 改动 | 预估行数 | 风险 |
|---|---|---|---|
| `ui/js/trzsz-bridge.js`（新） | trzsz2 引入 + 状态机 + 检测/确认 | ~180 | 库 API 对不上需读其 d.ts；状态泄漏 |
| `ui/js/terminal.js` | `:1153` 入口前置 hook、`:107` 输入吞键、拖拽 drop、早到数据兼容（`:1137`） | ~80 | 镜像窗格（`:1163`）传输期显示不同步（可接受，记录即可） |
| `ui/index.html` | 引入 trzsz2 + bridge、右键菜单项 | ~30 | — |
| `src-tauri/src/ssh.rs` | `write` 无需改（trzsz 文本帧走 `&str`）；仅加 `transfer_state` 查询 command（可选） | ~40 | — |
| `docs/v5/需求变更记录池.md` | 登记 + 验收判据 | — | — |

**小计 ≈ 330 行（1–1.5 人日）**。验收判据：对装有 trzsz 的远端 `trz`/`tsz` 全链路（拖拽上传 1MB 文件 SHA 一致 / 下载落盘 SHA 一致 / 取消按钮 / 进度条可观测）；**对无 trzsz 远端零行为变化**（回归：普通终端输出字节比对）。

### Phase 2：UI 打磨（进度条/取消/拖拽目录）

| 文件 | 改动 | 预估行数 | 风险 |
|---|---|---|---|
| `ui/js/transfer-ui.js`（新）或并入 bridge | 悬浮进度卡片（复用 SFTP 队列 UI 风格）、取消 → 发送协议取消帧 | ~120 | 取消帧语义要对齐 trzsz2 的 abort API |
| `ui/js/terminal.js` | drop 目录支持（`DataTransferItem.webkitGetAsEntry` 递归） | ~60 | 目录拖拽在 WebView2 的兼容性需实测 |
| i18n 四语 | 新 key ~10 个 | ~40 | 走 i18n 漂移检查 |

**小计 ≈ 220 行（1 人日）**。

### Phase 3：传统 Zmodem 兼容（**谨慎立项，默认不做**）

| 文件 | 改动 | 预估行数 | 风险 |
|---|---|---|---|
| `src-tauri/src/ssh.rs` | 二进制旁路：flush 分流 + `ssh-bin-data` 事件 + `write_binary` command | ~120 | 触碰 `:174-196` 高吞吐合帧路径（v4.3.0 性能优化点），回归风险最高 |
| 前端 | zmodem-ts addon + 8-bit 编解码（latin1↔base64） | ~200 | 历史包袱大；tmux 内必然失败（协议特性，无解） |

**小计 ≈ 320 行（2 人日 + 高回归成本）**。理由"不值得"：① Zmodem 在 tmux/screen 下**协议级失效**（§1.1），而 tmux 恰是 §1.1① 的主推功能——做了 zmodem 反而与 tmux 一键 attach 的用户预期冲突；② trzsz 服务端一行 `pip/tssh --install-trzsz` 即可装齐；③ Phase 3 代价集中在最敏感的合帧代码上。**建议 v5.4 只做 Phase 1/2，Phase 3 挂需求池观察用户诉求**。

---

## 4. 风险与依赖清单

1. **russh 0.45 无需升级**（trzsz 文本帧走现有 PTY 通路；带宽压力被协议 ACK 限流天然约束）。若未来做 Zmodem 大文件，注意 `ssh.rs:160` 输入 mpsc 缓冲 256 条是否够、以及 `channel.data` 的 window 流控——数据点均已定位，Phase 3 时再实测。
2. **xterm.js 二进制转义坑**：`term.write(string)` 默认按 UTF-8 解析，二进制 Zmodem 字节（0x18/0x80+）会被误解码 → 必须走 §2.2 方案 B 的旁路（UI 侧用 `Uint8Array` 喂 zmodem 库，不要喂 string）；**trzsz 主路径无此问题**（纯 base64 文本）。
3. **`ssh.rs:187-191` UTF-8 lossy**：trzsz 文本帧安全；但**若远端 trzsz 服务端启用了非 base64 的 raw 模式**（若存在）会毁帧——设计上 TSI 握手一律声明仅 base64 模式（`TrzszOptions` 锁定），并在设计稿层面记录"禁止 raw 模式"。
4. **tmux/screen**：trzsz 原生兼容（其存在的首要理由）；跳板机 relay 场景（`trzsz --relay`）依赖远端装 trzsz-go，EasySSH 只需透传，无额外工作。
5. **安全（最高优先）**：对齐 Tabby CVE-2026-45036 教训——检测到协议帧**必须用户确认**才激活；`cat` 一个伪造 `::TRZSZ::` 文件不得自动开始任何 PTY 写回。
6. **镜像窗格**（`terminal.js:1163`）：传输期间只读镜像会丢帧（协议层消费后未转发）——文档化限制即可。

## 5. 为什么列 v5.4 是合理的（结论：合理）

- Phase 1+2 合计 **≈ 550 行、2–2.5 人日**，主体在**前端**，不触碰 xfer/SFTP 核心、不触碰 ssh.rs 高吞吐合帧——风险边界干净；
- 与 v4 方案 §2.1②（会话状态机）、§1.1①（tmux attach）互补：tmux 用户 = trzsz 用户，同批交付能互相放大价值；
- Phase 3（Zmodem）若被 LEAD 砍掉，v5.4 承诺面反而更聚焦——**立项口径建议写"trzsz（rz/sz 协议由 trzsz 兼容替代）"**，避免用户在 tmux 里试 rz 失败当作缺陷报。

---

## 附：调研来源清单

1. https://www.cnblogs.com/navysummer/p/archive/2026/06/03#1 — lrzsz vs trzsz 对比（tmux 失效/兼容）
2. https://trzsz.github.io/cn/go — trzsz-go 官方中文文档（relay/拖拽/alias）
3. https://cdn.jsdelivr.net/npm/trzsz2@1.3.0/dist/esm/comm.js.map — trzsz2 协议实现源码（帧格式/版本/MIT）
4. https://app.unpkg.com/trzsz@1.1.5/files/LICENSE — trzsz npm MIT license
5. https://github.com/trzsz/trzsz-ssh （LICENSE: https://raw.githubusercontent.com/trzsz/trzsz-ssh/v0.1.20/LICENSE）— tssh（Go）zmodem 兼容与 --install-trzsz
6. https://pkg.go.dev/github.com/trzsz/trzsz-go@v1.2.0 — trzsz-go API 参考
7. https://github.com/Eugeny/tabby/security/advisories/GHSA-qr3x-j8g9-xhf6 — Tabby ZMODEM 自动确认注入漏洞（CVE-2026-45036）
8. https://www.npmjs.com/package/zmodem-ts/v/1.0.2 — zmodem-ts xterm addon（Phase 3 备选）
9. https://crates.io/api/v1/crates/trzsz — 实证 404：crates.io 无 trzsz crate
10. https://api.github.com/repos/trzsz/trzsz-rs — 实证 404：trzsz-rs 仓库不存在

---

## 落地修正（2026-12-14 04:2x，实现阶段实测推翻本文两处）

1. **魔数写错**：本文 §1.1 曾写 `::TSI::` / `::TSZ::` / `::TRZSZ::`；**协议实际魔数是 `::TRZSZ:TRANSFER:`**（官方 iTerm2 触发器正则 + `trzsz2@1.3.0` 的 `buffer.js:readLine()` 按 `0x0A` 切行）。按旧关键词写检测会 **0 命中且静默失效**——比"API 不存在"更危险，因为它不报错。
2. **已实现**：`crates/easyssh-core/src/trzsz.rs`（583 行，11 条单测）流式 `TrzszDetector::feed()`；跨 chunk 靠 `safe_keep_len` 只扣留"魔数真前缀"（≤11B），普通文本永不扣留；16MB 超长保护；**只标记不自动激活**。
3. **已知限制（必须由 UI 兜）**：伪造完整合法握手行在文本层无法与真协议区分 ⇒ 识别层必产出 `Trzsz` 事件 ⇒ **UI 必须用户确认后才激活传输**（Tabby CVE-2026-45036）。

