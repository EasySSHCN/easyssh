# EasySSH 鸿蒙 H3 三项加固 · 验收报告

- 日期：2026-12-03 11:52–11:59（Asia/Shanghai）
- 验收人：easyssh-harden-verify worker（接续前置代码 worker，仅验收+报告，未改任何代码）
- 对象：`harmony/entry-default-signed.hap`（6,863,539 B @11:38，含 libeasyssh_napi.so 3,158,360 B @11:01 加固版）
- 环境：DevEco 模拟器 x86_64 API 19（hdc 127.0.0.1:5555 在线）；SSH 目标 la.trae.show:4685；网关 https://easyssh.cn 资源 ssh-la01
- 证据目录：[docs/h3-verify-shots/](h3-verify-shots/)

## 0. 结论总览

| 验收项 | 结果 |
|---|---|
| 1. known_hosts 指纹校验（3 场景） | ✅ 全过 |
| 2. 私钥认证（正确 root 登录 / 错误密钥拒绝） | ✅ 全过 |
| 3. 断线自动重连（服务器杀会话） | ✅ 过（第 1 次重连 4.05s 成功） |
| 4. 网关模式回归（现签 token + 隧道） | ✅ 过（无回归） |
| 代码 bug | 未发现功能性 bug（3 条非阻塞观察项，见 §7） |

## 1. 前置确认：对接参数清单（读码产出）

### Rust 导出（crates/easyssh-ohos/src/lib.rs）

- `sshConnect(host, port?, username, password, timeoutMs?, hostFingerprint?, privateKeyText?, keyPassphrase?) -> SshSession`（lib.rs:274-284）
  - `hostFingerprint`：可选 `"SHA256:xxx"`（OpenSSH 口径，normalize 后比对）；**留空=首次连接信任并采集**
  - `privateKeyText`：非空走公钥认证（OpenSSH PEM ed25519/rsa 或 PuTTY PPK v2/v3 自动识别，口令回退停用）；空走口令认证
  - 错误分类前缀：`HOST_KEY_MISMATCH` / `AUTH_PUBLICKEY_REJECTED` / `KEY_DECODE` / `auth:` / `connect:`（lib.rs:321-331, 351, 367-369, 384-386）
- `sshLastHostFingerprint() -> Option<String>`：最近握手 host key 指纹（SHA256 base64 nopad，lib.rs:170-171）
- 采集判定：expected_fp 存在且 ≠ 实际 → `russh::Error::UnknownKey` + mismatched 标志 → `HOST_KEY_MISMATCH|主机指纹不符（疑似中间人/主机变更）: 期望 … 实际 …`

### ArkTS 参数链（TerminalPage.ets / EntryAbility.ets）

- 路由：`hdc shell aa start -a EntryAbility -b cn.easyssh.app --ps term 1 [--ps termHost --ps termPort --ps termUser --ps termPass --ps termAuto 1 --ps termCmd64 <b64> --ps termMode direct|gateway --ps termAuth password|key|ppk --ps termKey64 <b64> --ps termKeyPass --ps termFp SHA256:xxx --ps termToken <jwt>]`（TerminalPage.ets:3-7；EntryAbility.ets:30-46 写入 AppStorage）
- known_hosts 偏好键：直连 `kh.<host:port>`；网关 `kh.gw.<resourceId>`（存于 preferences `gateway_cfg`）；手动 `termFp` 优先于已存记录（TerminalPage.ets:139-156）
- 首次采集：shell open 事件 → `captureFingerprint()` 读 `sshLastHostFingerprint()` 落盘并更新 fpHint（TerminalPage.ets:159-175, 622-635）
- 断线重连：`s:closed`（非手动）→ 退避 1/2/4/8/16s（上限 30s）最多 5 次；凭据/指纹内存重用；成功后「已重连（第 n 次）」+ 命令重新注入（TerminalPage.ets:44-46, 370-406, 414-427）

## 2. 验收 1：known_hosts 指纹校验

基准指纹（ssh-keyscan -p 4685 la.trae.show，ED25519）：
`SHA256:fB2G0hms1n1B0v5YvJqX/MGGrZNQXbP331SrJGgs5Tw`

前置：`bm clean -n cn.easyssh.app -d` 清数据，保证 b 场景为真·首次采集。

### 场景 b（先做）：指纹留空 → 首次信任采集 ✅

- 操作：口令 hmtest 登录，不传 termFp（输入框留空显示 placeholder「SHA256:…（留空=首次采集并信任）」）
- 结果：连接成功，shell 就绪，whoami=hmtest
- 采集值 hilog：`12-03 11:52:29.980 … known_hosts captured: SHA256:fB2G0hms1n1B0v5YvJqX/MGGrZNQXbP331SrJGgs5Tw` —— **与 ssh-keyscan 基准逐字符一致**
- 落盘（preferences 文件实测）：`<string key="kh.la.trae.show:4685">SHA256:fB2G0hms…5Tw</string>`
- UI 展示截图：![场景b 首次采集](h3-verify-shots/v_1b_fp_hint_visible.jpeg)（指纹行下方「known_hosts 已存：SHA256:fB2G0hms1n1B0v5YvJqX/MGGrZNQXbP331SrJGgs5Tw」）；连接态全景 ![场景b 连接成功](h3-verify-shots/v_1b_first_trust.jpeg)

### 场景 c：正确指纹 → 连接成功 ✅

- 操作：`--ps termFp SHA256:fB2G0hms1n1B0v5YvJqX/MGGrZNQXbP331SrJGgs5Tw` + 口令 hmtest
- 结果：指纹比对通过 → shell 就绪，whoami=hmtest（Last login 11:52:29 from 175.43.221.173）
- 截图：![场景c 正确指纹](h3-verify-shots/v_1c_correct_fp_ok.jpeg)

### 场景 a：错误指纹（末位 Tw→Tx 篡改一位）→ 拒连 ✅

- 操作：`--ps termFp SHA256:fB2G0hms1n1B0v5YvJqX/MGGrZNQXbP331SrJGgs5Tx`
- 结果：连接被拒，未建 shell；状态条+xterm 红字完整呈现：
  `HOST_KEY_MISMATCH|主机指纹不符（疑似中间人/主机变更）: 期望 SHA256:…5Tx 实际 SHA256:…5Tw`
- hilog：`12-03 11:54:15.263 E easyssh-h2term: connect failed: HOST_KEY_MISMATCH|…`（期望/实际逐字符对照）
- 截图：![场景a HOST_KEY_MISMATCH 红字](h3-verify-shots/v_1a_mismatch_reject.jpeg)

## 3. 验收 2：私钥认证

凭据：`P:\Program Files (x86)\EasySSH\keys\id_ed25519_easyssh`（OpenSSH ed25519，无 passphrase；宿主机 `ssh-keygen -y` 预验通过，公钥在 root authorized_keys）。

### 2a 正确私钥 → root 登录 ✅

- 操作：`--ps termAuth key --ps termKey64 <私钥全文 base64> --ps termUser root`（口令位空，仅公钥认证）
- 结果：认证通过 → shell 就绪；终端 `[root@C20250114166750 ~]# whoami` → `root`（root 提示符 `#`）
- hilog：`connect … auth=key fp=set` → `shell open`（11:54:55→11:54:59）
- 截图：![私钥 root 登录](h3-verify-shots/v_2a_privkey_root_ok.jpeg)

### 2b 错误私钥（base64 体内篡改 24 字符）→ 拒绝 ✅

- 结果：`KEY_DECODE|私钥解析失败: SshKey: format encoding error` 状态条+xterm 红字，未建 shell
- hilog：`12-03 11:55:44.005 E easyssh-h2term: connect failed: KEY_DECODE|…`
- 备注：日志另见前置 worker 11:45:31 的 `AUTH_PUBLICKEY_REJECTED` 记录（格式合法但密钥不匹配的分支，前置已覆盖，本轮复核确认分类存在）
- 截图：![错误私钥 KEY_DECODE 红字](h3-verify-shots/v_2b_badkey_reject.jpeg)

## 4. 验收 3：断线自动重连 ✅

- 操作：口令 hmtest 连接成功（11:56:36 shell open）→ 宿主机 `ssh root@la.trae.show "pkill -u hmtest sshd"`（返回 KILLED）→ 观察 App
- hilog 时间线（pid 4079）：
  - `11:56:47.691 closed: channel closed → auto-reconnect`
  - `11:56:47.701 [nterm] state=reconnecting`
  - `11:56:51.745 shell open`（重连成功）
  - `11:56:51.752 [nterm] state=reopened`
- 重连耗时 4.05s = 1s 首次退避 + 连接握手 ≈3s，符合 1/2/4/8/16s 指数退避设计；凭据/指纹内存重用（无二次输入）
- UI：状态条与 xterm 分隔条均显示「**已重连（第 1 次）· shell 已重建**」；重连后 shell 重建、验收命令自动重新注入，`whoami` → `hmtest` 回显正常（命令继续可用），xterm 历史缓冲未清空
- 截图：![自动重连成功](h3-verify-shots/v_3_reconnect_ok.jpeg)

## 5. 验收 4：网关模式回归 ✅

- 凭据：服务器侧现签长期 token（`/admin/issue`，sub=cto@trae.email，ttl=21600s，11:57 签发），经 `--ps termToken` 注入（最高优先级覆盖）
- 操作：`--ps termMode gateway --ps termAuth password`，gwBase=https://easyssh.cn，资源 ssh-la01，SSH 用户 hmtest
- hilog：`gateway tunnel ready port=38785 status=ready`（11:58:30.797）→ `shell open mode=gateway`（11:58:32.994）—— 登录换短期 JWT → WSS 隧道 → loopback russh 全链路通
- UI：状态条「**已连接 · 网关隧道 ssh-la01 · shell 就绪**」，终端 MOTD + `whoami` → `hmtest`
- 网关模式 known_hosts 同步工作：`kh.gw.ssh-la01` 首次采集落盘（hilog 11:58:32.993），值与直连一致（同一后端 sshd host key），preferences 实测两键并存
- 截图：![网关隧道回归](h3-verify-shots/v_4_gateway_ok.jpeg)

## 6. 证据清单

| 文件 | 内容 |
|---|---|
| [v_1b_first_trust.jpeg](h3-verify-shots/v_1b_first_trust.jpeg) | 场景 b 首次连接成功（口令 hmtest，whoami=hmtest） |
| [v_1b_fp_hint_visible.jpeg](h3-verify-shots/v_1b_fp_hint_visible.jpeg) | 场景 b 指纹行「known_hosts 已存：SHA256:fB2G…5Tw」 |
| [v_1c_correct_fp_ok.jpeg](h3-verify-shots/v_1c_correct_fp_ok.jpeg) | 场景 c 正确指纹连接成功 |
| [v_1a_mismatch_reject.jpeg](h3-verify-shots/v_1a_mismatch_reject.jpeg) | 场景 a 错误指纹 HOST_KEY_MISMATCH 红字 |
| [v_2a_privkey_root_ok.jpeg](h3-verify-shots/v_2a_privkey_root_ok.jpeg) | 2a 私钥认证 root 登录 whoami=root |
| [v_2b_badkey_reject.jpeg](h3-verify-shots/v_2b_badkey_reject.jpeg) | 2b 错误私钥 KEY_DECODE 红字 |
| [v_3_reconnect_ok.jpeg](h3-verify-shots/v_3_reconnect_ok.jpeg) | 验收 3 已重连（第 1 次）· shell 已重建 + 命令回显 |
| [v_4_gateway_ok.jpeg](h3-verify-shots/v_4_gateway_ok.jpeg) | 验收 4 网关隧道 ssh-la01 · shell 就绪 + whoami |

辅助证据（hilog/preferences 文本，时间戳均在 2026-12-03）：known_hosts captured ×3（11:52:29 直连 / 11:58:32 网关，另有前置 11:44）、preferences 落盘两键（kh.la.trae.show:4685、kh.gw.ssh-la01）、HOST_KEY_MISMATCH / KEY_DECODE / closed→reconnecting→reopened 时间线（见 §2-§5 引用）。

## 7. 代码 bug：未发现；3 条非阻塞观察项

1. **重连多轮退避分支未实测**：本次第 1 次重连即成功，2~5 次失败→退避升级→「自动重连失败（已试 5 次）」终态路径未触发。读码（TerminalPage.ets:370-406）逻辑自洽（manualClosed/reconnecting 防重入、backoff 封顶 30s 均有防护），风险低。
2. **指纹框手动输入优先级**：`termFp` 手动输入优先于已存 kh 记录（TerminalPage.ets:147 设计如此，便于验收/覆盖），普通用户无 --ps 入口、UI 指纹框默认空 → 行为正确；仅提示：UI 指纹框填值同样会覆盖已存记录，属预期设计而非 bug。
3. **ConfigPage 联调 bootstrap**：`EMU_BOOTSTRAP_TOKEN` 预填（ConfigPage.ets:28-31）为 R-20261202 联调临时凭据，代码注释已标注「首个正式发布前移除」——遗留清单项，非本轮引入。

## 8. 前置 worker 改动质量评估

**评级：优，可直接合入。**

- **完整性**：三项加固（known_hosts / 私钥+PPK / 断线重连）+ 双模式（直连/网关）+ 认证三选（口令/私钥/PPK）全部落地，Rust 与 ArkTS 两侧参数链一致（8 参数 sshConnect、错误分类前缀、kh 偏好键、TSFN 状态机 `s:closed`→重连、`s:open`→reopened 均对齐）。
- **正确性**：错误分类精准（HOST_KEY_MISMATCH 携带期望/实际双指纹、KEY_DECODE 与 AUTH_PUBLICKEY_REJECTED 区分清晰）；首次信任采集 → 落盘 → 复验闭环完整；手动断开不重连、重连成功命令重注入等细节到位。
- **工程质量**：错误信息用户可读（中文 MITM 警示）；hilog 埋点充分（本轮验收全程靠日志定位时间线）；注释与实现一致（TerminalPage 头注 H3 声明与实测逐条吻合）；重用 ppk.rs 桌面版逻辑未重复造轮子。
- **so/HAP 产物**：so 3.16MB（含加固代码）、HAP 6.86MB 已签名可安装可运行，本轮全部场景跑在该产物上。

## 9. 遗留项

1. 重连 2~5 次退避升级与失败终态：需「服务器持续不可达」场景补测（低优先）。
2. PPK v2/v3 认证路径：本轮凭据为 OpenSSH ed25519，PPK 分支（`looks_like_ppk` → `ppk::parse_to_keypair`）未实测，建议补一把 PuTTY PPK 样例。
3. 私钥带 passphrase（加密 OpenSSH PEM）路径未实测（`keyPassphrase` 参数已实现）。
4. 移除 ConfigPage `EMU_BOOTSTRAP_TOKEN`（正式发布前，前置已标注）。
5. 网关模式私钥认证（`sshConnectViaGateway` sshKey 直通）未实测（本轮网关用口令）。
