# EasySSH H2 鸿蒙原生桥架构设计（H2-NATIVE-BRIDGE）

> 状态：POC 已全部实测通过（2026-12-02，API 19 模拟器 + aarch64 真机产物）
> 作者：H2 POC worker（GLM-5.4）
> 关联：H1 = 网关 WSS 快路径（已上线壳）；H2 = 本机完整 SSH 协议（本文档）

---

## 1. 背景与目标

- **H1 现状**：鸿蒙壳（`EasySSH\harmony`，bundleName `cn.easyssh.app`，compatibleSdkVersion 5.1.1(19)）已实现「未配置 → ConfigPage / 已配置 → ArkWeb 加载 rawfile/terminal/index.html（xterm.js 本地打包）」，数据面走 `GatewayBridge`（`ohos.net.webSocket` + Bearer）连网关 WSS，网关侧转发 SSH 字节流。
- **H2 目标**：鸿蒙 App 获得本机完整 SSH 协议能力（认证 / 密钥交换 / 交互终端），摆脱「必须经网关」的约束；网关模式保留为可选路径。
- **方案总纲**：现有纯 Rust SSH 栈（russh 0.45，与桌面版 src-tauri 同款同版本）交叉编译为 OHOS 动态库 `libeasyssh_napi.so`，经 Node-API（鸿蒙 ArkTS 运行时的 NAPI 兼容 ABI）暴露给 ArkTS，xterm 终端 UI 保持不变、仅替换数据面。

## 2. 选型结论与理由（含调研证据）

### 2.1 NAPI 绑定方案对比

| 方案 | 结论 | 证据/理由 |
|---|---|---|
| (a) 官方 napi-rs（crates.io `napi`） | **排除** | napi-rs 官方未支持 OHOS 目标：其 Node-API 绑定针对 Node.js 运行时；rustc 官方 platform-support 文档（`*-unknown-linux-ohos`，Tier 2）明确 cargo 需 ohos-openssl 等额外适配，napi-rs 本体无 ohos target 绑定层。 |
| (b) **ohos-rs（`napi-ohos` + `napi-derive-ohos`）** | **✅ 选定** | ohos-rs 是 napi-rs 官方认可的 OHOS 适配 fork（README 致谢 napi-rs 作者 Brooooooklyn），crate 发布在 crates.io（本次实测解析到 `napi-ohos 1.2.0` / `napi-derive-ohos 1.2.0` / `napi-sys-ohos 1.2.0`，MSRV 1.88）；链接 `libace_napi.z.so`（鸿蒙 ArkTS 运行时的 Node-API 实现），宏与 API 基本对齐 napi-rs 2.x（`#[napi]` derive、TSFN、tokio_rt 内置异步运行时）。**POC 实证：编译/链接/模拟器加载/调用全部成功。** |
| (c) 手写 `#[no_mangle] pub extern "C" fn napi_register_module_v1` + 裸 Node-API C 调用 | 保留为兜底 | 技术可行（Node-API 是 C ABI，`extern "C"` 声明 + `-lace_napi.z` 即可），但无 derive 宏、无类型转换、无 ThreadsafeFunction 抽象，每个导出 ~40-60 行样板，交互终端的高频 data 回调（TSFN）手写风险高。作为 ohos-rs 不可用时的 B 计划。 |

**选型：ohos-rs（napi-ohos）。** 决定性理由：POC 在 API 19 模拟器上端到端跑通（加载 + 同步/异步导出调用 + tokio 异步握手），链路面仅依赖 `libace_napi.z.so + libc.so`。

### 2.2 russh 在 OHOS 的运行时依赖确认

| 依赖 | 结论 | 证据 |
|---|---|---|
| tokio 1.54.1 | ✅ 纯 Rust，可用 | 实测编译通过；`napi-ohos` 的 `tokio_rt` feature 提供内置 tokio 运行时承载 `#[napi] async fn`（实测异步握手函数正常执行并按 10s 超时返回） |
| ring 0.17.14 | ✅ 可用（需 CC 指向 OHOS clang） | Cargo.lock 锁定 0.17.14；OHOS 支持已并入 ring 0.17 系列；实测 aarch64/x86_64 两架构编译+链接通过（CC wrapper 见 §5） |
| openssl | **无关** ✅ | russh 栈全纯 Rust（Cargo.lock 无 openssl；桌面网关 WSS 的 TLS 走 rustls/tokio-rustls） |
| libc / C 运行时 | OHOS musl sysroot | DevEco SDK sysroot 含 `aarch64-linux-ohos` / `x86_64-linux-ohos` 全套 musl 库；rustup ohos std 不带 self-contained C 运行时 → 链接驱动必须用 OHOS clang（见 §5） |
| getaddrinfo（DNS） | ✅ 可用 | 实测模拟器内 `la.trae.show → 107.148.90.44`、`github.com → 20.6.7.17` 解析成功 |

### 2.3 交叉编译工具链事实（本机实测修正）

| 项 | 实际值（与任务书差异已修正） |
|---|---|
| rustc/cargo | 1.99.1，rustup targets：`aarch64-unknown-linux-ohos` + `x86_64-unknown-linux-ohos`（Tier 2 std） |
| OHOS clang | `C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\llvm\bin\clang.exe`（注：`tools\llvm` 下只有 scripts/server，无 bin；以 SDK native\llvm 为准） |
| sysroot | `...\sdk\default\openharmony\native\sysroot`（`usr\lib\{aarch64,x86_64}-linux-ohos`，含 `libace_napi.z.so`、`libhilog_ndk.z.so`） |
| 模拟器 | **x86_64** 架构（`hdc shell uname -m` = x86_64）→ 模拟器验证需 x86_64 so；真机为 arm64-v8a。两个架构都打包进 HAP |

## 3. 桥接面 API 设计（ArkTS ↔ Rust）

### 3.1 命名与导出约定

- Rust `snake_case` → ArkTS 导出 `camelCase`（napi-rs 系约定，POC 实测：`ssh_probe` 导出为 `sshProbe`）。
- ArkTS 加载方式：`import bridge from 'libeasyssh_napi.so'`；so 打包在 HAP `libs/{arm64-v8a,x86_64}/`。
- 需要显式 snake_case 时用 `#[napi(js_name = "...")]`。

### 3.2 POC 已验证接口（已实现于 `crates/easyssh-ohos/src/lib.rs`）

| ArkTS 签名 | Rust 实现 | 状态 |
|---|---|---|
| `version(): string` | 构建信息 + easyssh-core wrap/unwrap 自检 | ✅ 实测 `easyssh-ohos 0.1.0 \| russh 0.45 \| napi-ohos \| core=ok` |
| `sshProbe(host: string, port: number): string` | 同步 TCP 连接 + 读 SSH-2.0 横幅（10s 超时），返回 `OK\|<banner>` / `ERR\|<原因>` | ✅ 实测 github.com:22 → `OK\|SSH-2.0-b2f9a820` |
| `sshHandshake(host, port): Promise<string>` | russh 客户端完整握手（版本交换+KEX，不做认证），跑在 tokio_rt，外层 10s 超时兜底 | ✅ 实测 `HANDSHAKE_OK\|version-exchange+kex completed` |

### 3.3 正式桥接面（下阶段实现）

核心对象：`SshSession`（`#[napi]` class，Rust 侧 `id → russh::client::Handle` 注册表），回调走 ThreadsafeFunction。

```typespec
// ArkTS 视角（d.ts）
interface ConnectOptions {
  host: string; port: number;            // 默认 22
  auth: { kind: 'password', username: string, password: string }
       | { kind: 'key', username: string, privateKey: string, passphrase?: string };
  timeouts?: { connectMs?: number, authMs?: number, kexMs?: number };  // 默认 10s
  knownHostsPolicy?: 'accept-all' | 'record' | 'verify';  // POC=accept-all；生产默认 verify
}
class SshSession {
  static connect(opt: ConnectOptions): Promise<SshSession>;   // KEX + 认证完成
  shell(cols: number, rows: number, callbacks: ShellCallbacks): Promise<void>;
  //   ShellCallbacks = { onData(chunk: string): void, onClose(reason: string): void, onError(err: string): void }
  //   onData 为 ThreadsafeFunction：russh channel reader task → napi TSFN → ArkTS 主线程
  write(data: string): void;              // stdin 下行（键盘输入），同步提交到 tokio runtime
  resize(cols: number, rows: number): void;  // window-change
  exec(cmd: string, callbacks: ShellCallbacks): Promise<number>;  // 单命令（exit code）
  sftpOpen(): Promise<SftpSession>;       // P2：russh-sftp 2.x（上传/下载/列目录）
  disconnect(reason?: string): Promise<void>;
  // 事件（除 callbacks 外的补充）：keepalive 断线自动重连状态机在 ArkTS 侧做
}
// 工具函数（POC 已交付）
version(): string;
sshProbe(host: string, port: number): string;   // 拨测：横幅读取
sshHandshake(host: string, port: number): Promise<string>;
```

**线程模型**：
- russh/tokio 全部跑在 `napi-ohos` 内置 tokio 运行时（`tokio_rt` feature）的独立线程；
- 数据上行（SSH channel → UI）经 ThreadsafeFunction 跨线程投递到 ArkTS 主线程（批量化：~16KB 或 ~30ms 聚合一次，避免每包一次 JS 调用）；
- 数据下行（键盘 → SSH）从 ArkTS 直接 `write()`，Rust 侧无锁队列转发 channel writer。

### 3.4 网关模式预留（russh 流 over WSS）

现状 H1：ArkTS 侧 `ohos.net.webSocket` 承载 WSS，网关转发原始 SSH 字节流。H2 目标形态二选一（P3 决策）：
1. **首选**：把 WSS 流接入 russh——需 russh 暴露自定义底层流（russh 0.5x 提供 `connect_stream` 类 API；0.45 无）。路径：升级 russh（评估 0.5x API 变化）或 vendor fork。接口预留：`connectOverBridge(bridgeId: number)`，bridgeId 指向 ArkTS 侧 WSS 会话，数据经双向桥管道喂给 russh。
2. **兜底**：本地 loopback 隧道——Rust 侧起 `127.0.0.1:<port>` TCP listener，把每条连接字节流桥接到 ArkTS WSS；russh 直连该 listener，零 russh 改动但多一跳内存拷贝（127.0.0.1 不出网、无权限问题）。
- 无论哪种，`SshSession.connect` 对上层 API 形态不变（`transport: 'direct' | 'gateway-wss'` 字段区分）。

## 4. xterm 接入方式

- **不变**：ArkWeb 继续加载 `rawfile/terminal/index.html`（xterm.js/xterm.css 本地打包），终端渲染、ANSI 处理全在 xterm。
- **数据面替换**（H1 GatewayBridge → H2 原生桥）：
  - 下行（键盘）：terminal/index.html 内 JS 通过 ArkWeb **WebMessagePort**（`webview` 双向 MessagePort，推荐）或 `postMessage` 事件把按键送进 ArkTS；ArkTS 调 `session.write()`。
  - 上行（输出）：`session.shell()` 的 `onData` TSFN → ArkTS → `messagePort.postMessage(chunk)` → 页面内 xterm.write()。
  - resize：xterm `onResize` → ArkTS → `session.resize()`。
  - 认证/会话管理 UI（主机、用户名、密码/密钥）在 ConfigPage 扩展，凭据不再落 preferences 明文——直接传给 `SshSession.connect`（桌面版 easyssh-core 的 `wrap_dek/unwrap_dek` 凭据加密逻辑可用于本地暂存，POC 已验证该 API 在 OHOS 上可用）。
- 兼容开关：`transport: 'direct'(H2) | 'gateway-wss'(H1)`，同一终端页两态切换。

## 5. 构建链固化

### 5.1 一次性环境（已就绪）

```
rustup target add aarch64-unknown-linux-ohos x86_64-unknown-linux-ohos
# DevEco Studio SDK（native llvm + sysroot）随 IDE 安装即有
```

### 5.2 crate 侧配置（已落盘）

- `crates/easyssh-ohos/.cargo/config.toml`：两个 ohos target 的 `linker = <SDK native llvm clang>` + `rustflags`（`--target=<triple>-linux-ohos --sysroot=<sysroot> -L<sysroot lib>`）。
  原因：rustup ohos std 无 self-contained C 运行时（无 crt1.o），必须由 OHOS clang 驱动从 sysroot 解析 musl crt 与 `libace_napi.z.so`。
- `crates/easyssh-ohos/ohos-clang-{aarch64,x86_64}.cmd`：cc-rs 的 CC wrapper（`--target/--sysroot/-D__MUSL__`）。cc-rs 的 `CC_<target>` 环境变量按空白拆分，带空格路径必须包一层 .cmd。
- `AR_<target>` 用短路径 `C:\PROGRA~1\...\llvm-ar.exe`（同上空白拆分规避）。
- crate 独立于 EasySSH workspace（`[workspace]` 空表声明），避免影响桌面发布构建；以 path 依赖 `../easyssh-core`。
- 依赖版本：`napi-ohos 1.2.0`、`napi-derive-ohos 1.2.0`、`russh 0.45.0`、`russh-keys 0.45.0`、`tokio 1.54.1`、`easyssh-core 4.3.1`。

### 5.3 构建与打包命令清单（已固化为 `EasySSH\scripts\build-ohos-bridge.ps1`）

```powershell
# 1) so（双架构）
.\scripts\build-ohos-bridge.ps1 -Arch both -Install
#   等价手工：
#   $env:CC_aarch64_unknown_linux_ohos="...\ohos-clang-aarch64.cmd"
#   $env:AR_aarch64_unknown_linux_ohos="C:\PROGRA~1\...\llvm-ar.exe"
#   cargo build --release --target aarch64-unknown-linux-ohos   (crates\easyssh-ohos 下)
#   cargo build --release --target x86_64-unknown-linux-ohos

# 2) HAP（so -Install 后已在 harmony\entry\libs\{arm64-v8a,x86_64}\）
cd EasySSH\harmony
$env:DEVECO_SDK_HOME="C:\Program Files\Huawei\DevEco Studio\sdk"
$env:JAVA_HOME="C:\Program Files\Java\jdk-21.0.9+10"
$env:PATH += ";...hvigor\bin;...ohpm\bin;...node;...\openharmony\toolchains"
hvigorw assembleHap --mode module -p product=default -p buildMode=debug --no-daemon
# 产物: entry\build\default\outputs\default\entry-default-signed.hap（已自动签名）

# 3) 安装与运行
hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
hdc shell aa start -a EntryAbility -b cn.easyssh.app --ps poc 1 [--ps pocHost github.com --ps pocPort 22]
hdc shell hilog -x    # 过滤 tag easyssh-poc / RESULT
```

注意：ArkTS 侧 `import bridge from 'libeasyssh_napi.so'` 需要本地 d.ts（已放 `entry/src/main/ets/easyssh-napi.d.ts`），SDK 后续版本会校验。

## 6. POC 实测记录（2026-12-02）

### POC-1：交叉编译 libeasyssh_napi.so —— ✅ 通过

```
cd crates\easyssh-ohos
$env:CC_aarch64_unknown_linux_ohos="...\ohos-clang-aarch64.cmd"
$env:AR_aarch64_unknown_linux_ohos="C:\PROGRA~1\Huawei\DEVECO~1\sdk\default\OPENHA~1\native\llvm\bin\llvm-ar.exe"
cargo build --release --target aarch64-unknown-linux-ohos   # 首次 3m12s，增量 ~48s
cargo build --release --target x86_64-unknown-linux-ohos    # 首次 4m33s，增量 ~1m17s
```
产物（llvm-readelf 校验）：
- `crates\easyssh-ohos\target\aarch64-unknown-linux-ohos\release\libeasyssh_napi.so` — **1,235,792 B**，ELF DYN AArch64，NEEDED: `libace_napi.z.so`, `libc.so`
- `crates\easyssh-ohos\target\x86_64-unknown-linux-ohos\release\libeasyssh_napi.so` — **1,442,520 B**，ELF DYN X86-64，NEEDED 同上；`llvm-nm -D` 确认导出 `napi_register_module_v1`

### POC-2：模拟器加载 NAPI so —— ✅ 通过（API 19 可用，无最低 API 降级问题）

集成方式：so 拷入 `harmony/entry/libs/{arm64-v8a,x86_64}/` → hvigor 打包签名（`BUILD SUCCESSFUL in ~25s`，`entry-default-signed.hap` 3,198,692 B，zip 内含双架构 so）→ `hdc install -r` → `aa start --ps poc 1`。

hilog 实测（x86_64 模拟器，API 19）：
```
exports: ["version","sshProbe","sshHandshake"]
RESULT version: easyssh-ohos 0.1.0 | russh 0.45 | napi-ohos | core=ok
```
- `import 'libeasyssh_napi.so'` 触发 dlopen + `napi_register_module_v1` 成功，导出面完整；
- `version()` 内部执行 easyssh-core `wrap_dek/unwrap_dek` 往返 = `core=ok`，证明核心 crate 在 OHOS 运行时正常工作。
- 未出现 NAPI 版本差异问题（API 19 运行时直接可用）。

### POC-3：SSH 探测与 russh 握手 —— ✅ 通过（协议层）；la.trae.show:22 网络不可达（如实记录）

- `la.trae.show:22`（任务指定目标）：模拟器内 `sshProbe` → `ERR|connect 107.148.90.44:22: connection timed out`（DNS 解析成功、TCP 被过滤）；**宿主机 Windows 同测 `Test-NetConnection la.trae.show -Port 22` → TcpTestSucceeded=False**，判定为本网络到该主机 22 端口不可达，非桥接缺陷。
- 换公网可达目标 `github.com:22`（宿主机 TcpTestSucceeded=True）：
```
RESULT probe github.com:22:      OK|SSH-2.0-b2f9a820
RESULT handshake github.com:22:  HANDSHAKE_OK|version-exchange+kex completed
```
即：模拟器内 Rust 栈完成 DNS → TCP → SSH-2.0 横幅读取 → **russh 版本交换 + 密钥交换（KEX，curve25519 类协商由 russh 0.45 默认算法表完成）**，`check_server_key` POC 实现 accept-all 后正常断开。SSH 协议前半程（含密钥交换）在鸿蒙上真实可用，认证与 pty/shell 属纯 russh 上层逻辑（无新平台依赖），风险已消除。

### 过程中定位并修复的两个问题（对下阶段有参考价值）

1. **导出名 camelCase**：`#[napi]` 把 `ssh_probe` 导出为 `sshProbe`，ArkTS 按下划线调用报 `TypeError: is not callable`（`JSON.stringify(e)` 只得 `{}`，必须取 `(e as Error).message` 诊断）。修复：ArkTS 用 camelCase + d.ts 注明约定。
2. **russh 0.45 无 connect 超时**：TCP 阻塞会挂住 Promise（OS SYN 超时 ~2min）。修复：`tokio::time::timeout` 外层兜底（实测 10s 准时返回 `handshake: connect timeout after 10s`）。

## 7. 工作量分解（人日）

| # | 任务 | 内容 | 估算 |
|---|---|---|---|
| W1 | SshSession 类 + connect/password | Handle 注册表、auth password、错误码映射、keepalive | 3 |
| W2 | 私钥认证 | russh-keys load_secret_key、OpenSSH/PEM 格式、encrypted key、PPK v2（桌面逻辑移植） | 3 |
| W3 | pty/shell + 数据面 | request_pty+shell、TSFN onData 批量化、write/resize/exec | 3 |
| W4 | 断线与生命周期 | 网络切换检测、重连状态机（ArkTS 侧）、disconnect 语义 | 2 |
| W5 | xterm 页接入 | WebMessagePort 双向通道、transport 开关（H1/H2）、焦点/resize 联动 | 3 |
| W6 | 会话/凭据 UI | ConfigPage 扩展多主机管理、凭据 easyssh-core 加密落盘 | 3 |
| W7 | SFTP（P2） | russh-sftp 2.x 桥、进度回调 | 4 |
| W8 | 工程化 | CI 双架构构建脚本接入发布流程、so 体积/符号审计、真机回归 | 2 |
| — | **合计（不含 SFTP）** | | **~16 人日** |
| — | **合计（含 SFTP）** | | **~20 人日** |

建议顺序：W3（先打通最小交互终端）→ W1 → W5 → W2 → W6 → W4 → W8 → W7。

## 8. 风险表

| 风险 | 等级 | 缓解 |
|---|---|---|
| TSFN 高频回调丢帧/卡顿（交互终端吞吐） | 中 | POC 已验证 TSFN 通路；W3 做聚合批处理（16KB/30ms），必要时环形缓冲 + 背压计数 |
| known_hosts 校验缺失（POC 为 accept-all） | 高（安全） | W1 落地 record/verify 策略 + 首次信任 UI；不上线 accept-all |
| russh 0.45 无 connect_stream → 网关模式（russh over WSS）需升级/fork russh | 中 | 兜底方案本地 loopback 隧道零改动；P3 先做兜底再评估升级 |
| 模拟器 x86_64 与真机 arm64 行为差异（ring asm、SIMD） | 低 | 双架构已同源编译；真机回归排 W8 |
| ohos-rs 为社区 fork，长期维护不确定 | 中 | 抽象层薄（bridge crate 单点依赖 napi-ohos）；兜底方案 (c) 手写 NAPI ABI 可平替，迁移面可控 |
| so 体积（当前 1.2-1.4MB）与后续 SFTP/更多算法增长 | 低 | 已开 opt-level=z + lto + strip；按 feature 裁剪 russh cipher 列表可再降 |
| rustup ohos std 为 Tier 2，工具链升级可能变动链接行为 | 低 | 构建链已固化脚本化，升级时重跑 POC-1 冒烟 |

## 9. 产物清单

| 产物 | 路径 |
|---|---|
| 桥 crate（含 Cargo.toml/.cargo/config.toml/CC wrapper/src） | `EasySSH\crates\easyssh-ohos\` |
| so（aarch64 真机 / x86_64 模拟器） | `EasySSH\crates\easyssh-ohos\target\{aarch64,x86_64}-unknown-linux-ohos\release\libeasyssh_napi.so` |
| HAP 内打包副本 | `EasySSH\harmony\entry\libs\{arm64-v8a,x86_64}\libeasyssh_napi.so` |
| POC 测试页 / 路由 / d.ts | `harmony\entry\src\main\ets\pages\PocPage.ets`、`entryability\EntryAbility.ets`（poc 参数路由）、`ets\easyssh-napi.d.ts`、`resources\base\profile\main_pages.json` |
| 已签名 HAP | `harmony\entry\build\default\outputs\default\entry-default-signed.hap`（已装入模拟器） |
| 构建脚本 | `EasySSH\scripts\build-ohos-bridge.ps1` |
