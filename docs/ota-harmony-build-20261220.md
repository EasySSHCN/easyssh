# EasySSH HarmonyOS 构建验证报告（2026-12-20，P2 修复后最终版）

> 范围：仅本地构建复核；未连接设备、未联网发布、未读取私钥/凭据、未执行 git add/commit、未清理产物。
> 构建工作目录：`B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH`
> 本次原始日志：`docs/ota-harmony-build-20261220-r2.raw.log`（26,294 bytes，保留完整 stdout/stderr）
> 本报告为重写后的当前有效版本，取代同文件 08:05 的旧构建记录。

## 0. 当前有效 HAP 与旧哈希作废声明

**当前有效 HAP（最新）**

| 项目 | 值 |
|---|---|
| 路径 | `harmony/entry/build/default/outputs/default/entry-default-signed.hap` |
| 字节数 | `18,606,443` bytes |
| mtime | `2026-12-20 08:29:22.125 +08:00` |
| SHA-256 | `a5ad82b52271d3fb89aecbfafb013ee84bee13a69ed56f8e346694acbad28c9e` |
| 与实现方给定值核对 | 一致（`a5ad82b5…8c9e`） |
| 本次 08:38 构建复核后状态 | 字节数、mtime、SHA-256 均未变化；当前 HAP 保持为最新 |

**旧 HAP（已作废，仅作历史留痕）**

| 项目 | 值 |
|---|---|
| mtime | `2026-12-20 08:05:57.405 +08:00` |
| 字节数 | `18,573,534` bytes |
| SHA-256 | `bf3f708fc0aa8b516c9b0c23e7d288003e0b9483a962c6f90417dd01f101d461` |
| 状态 | **已作废**。对应 P2 修复前源码，早于 08:19–08:28 最新源码修改；不得再用于发布、OTA 清单或验收引用 |

> 旧日志 `docs/ota-harmony-build-20261220.raw.log` 仅作历史留存；当前验收以本报告及 `docs/ota-harmony-build-20261220-r2.raw.log` 为准。

## 1. 结论

- 门禁：PASS（G1 可点性违规 0；G1 overlay-order 违规 0；G2 风险清单 99 处，不阻断）
- 编译/打包复核：PASS（`BUILD SUCCESSFUL`，脚本退出码 `0`）
- 当前 HAP：`18,606,443` bytes，mtime `2026-12-20 08:29:22.125 +08:00`，SHA-256 `a5ad82b52271d3fb89aecbfafb013ee84bee13a69ed56f8e346694acbad28c9e`
- 本次构建结果：hvigor 33 个任务中 14 executed / 19 up-to-date；`CompileArkTS`、`PackageHap`、`SignHap` 均为 UP-TO-DATE，因此 HAP 沿用实现方 08:29:22 生成的同一文件，构建复核未改写其哈希
- `module.json`：`bundleName=cn.easyssh.app`、`versionName=5.4.1`、`versionCode=5040100`、`debug=true`、`buildMode=debug`
- 时间核对：当前 HAP 晚于全部纳入扫描的 Harmony 源码最后修改时间（最新源码 `Index.ets` 08:28:42.064，HAP 08:29:22.125，晚约 40 秒）
- 未修错误：0 个编译错误 / 阻断错误；本次日志仅 1 条 hvigor 签名配置警告
- 当前状态：EasySSH 构建进程 0 个，本次构建已结束；另有 Jmail 相关 cargo/rustc 仍在后台运行（不属于 EasySSH，见 §2）

## 2. 构建前并发检查与构建后状态

检查方式：`Win32_Process`，按进程名与命令行筛选 `hvigor` / `gradle` / `gradlew` / `cargo` / `rustc` / 含 `EasySSH\harmony` 或 `EasySSH\android` 的进程。

### 构建前（2026-12-20 08:38:18 +08:00）

- `hvigorw` / `gradle` / `gradlew` 进程：0 个
- 与 EasySSH 构建相关的进程：0 个
- 其他项目后代进程（非 EasySSH）：
  - PID 22316：GradleDaemon 9.9.2，命令行未引用 EasySSH
  - PID 19308：KotlinCompileDaemon，initiator marker 为 `jmailandroid`，父进程为上述 GradleDaemon
  - PID 20324 / 21616：cargo.exe，命令为 `build --release --target aarch64-unknown-linux-ohos -j 1`
  - rustc 子进程输出目录为 `B:\jmail-0817\harmony\rust\target\release\deps`，归属 Jmail，不是 EasySSH
- 结论：本次 EasySSH 构建为单构建，启动时 EasySSH 构建进程为 0

### 构建后（2026-12-20 08:38:46 +08:00）

- EasySSH 构建进程：0 个
- hvigor/node 构建进程：0 个
- Jmail cargo/rustc：仍在运行（cargo 2 个 + rustc 1 个），与 EasySSH 无路径/命令关联；本子代理未干预

## 3. 命令与退出码

执行命令（工作目录 `EasySSH`）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\build-harmony-guarded.ps1
```

- 开始：`2026-12-20 08:38:24.503 +08:00`
- 结束：`2026-12-20 08:38:34.813 +08:00`
- 退出码：`0`
- 编译结果：`BUILD SUCCESSFUL in 4 s 385 ms`
- hvigor 任务：33 个任务；14 executed，19 up-to-date
- 日志中 `ERROR` 标记计数：0；`ArkTS:ERROR` 计数：0
- 环境：`python` 可用；`hvigorw.bat` 可用；`DEVECO_SDK_HOME=C:\Program Files\Huawei\DevEco Studio\sdk`；lint 工具未缺

### 3.1 门禁输出摘要

| 阶段 | 结果 | 关键输出 |
|---|---|---|
| 可点性静态检查（G1/G2） | PASS | `G1 硬闸违规 0 处`；`G2 风险清单 99 处`（仅报告，不阻断） |
| 弹层顺序静态检查（overlay-order） | PASS | `G1 overlay-order 违规 0 处`；`overlay-ok 白名单放行 0 处`；扫描 `.ets` 29 个 / Stack 块 9 个 / 解析错误 0 处 |
| 风险清单刷新 | 已执行 | 自动刷新 `docs/clickable-risk-inventory.md` |
| hvigor 构建 | PASS | `BUILD SUCCESSFUL in 4 s 385 ms`；脚本打印 `[OK] HAP 18606443 bytes @ 12/20/2026 08:29:22` |

### 3.2 产物沿用说明

本次 hvigor 的 `CompileArkTS`、`PackageHap`、`SignHap` 均判定为 `UP-TO-DATE`，表明当前源码产物与实现方 08:29:22 的构建结果一致；本次复核没有强制重跑 ArkTS 编译或重写签名包。因此 HAP 的字节数、mtime、SHA-256 保持不变，且与实现方给定的 `a5ad82b5…8c9e` 一致。

## 4. 编译警告（不阻断）

本次 `docs/ota-harmony-build-20261220-r2.raw.log` 中：

- `ArkTS:WARN File:`：0 条（`CompileArkTS` 为 UP-TO-DATE，本次未重新触发 ArkTS 编译）
- `ArkTS:ERROR`：0 条
- hvigor 签名配置警告：1 条

原文：

```text
> hvigor WARN: A configuration with the same name 'default' exists in sign-config.json5. The configuration in sign-config.json5 takes precedence.
```

> 08:05 旧构建曾记录 78 条 ArkTS 废弃 API/权限/兼容性等警告；该批记录对应 P2 修复前的旧产物与旧日志，已随旧哈希一并作废。P2 源码的完整 ArkTS 编译发生在实现方 08:29 构建，本次日志未重新捕获；本次复核未发现任何编译错误。

## 5. HAP 产物

- 路径：`harmony/entry/build/default/outputs/default/entry-default-signed.hap`
- 绝对路径：`B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\harmony\entry\build\default\outputs\default\entry-default-signed.hap`
- 字节数：`18,606,443` bytes
- mtime：`2026-12-20 08:29:22.125 +08:00`
- SHA-256：`a5ad82b52271d3fb89aecbfafb013ee84bee13a69ed56f8e346694acbad28c9e`
- ZIP 条目数：23；根目录 `module.json` 存在

### 5.1 `module.json` 关键字段（从 HAP 内解包读取）

| 字段 | 值 |
|---|---|
| `app.bundleName` | `cn.easyssh.app` |
| `app.versionName` | `5.4.1` |
| `app.versionCode` | `5040100` |
| `app.debug` | `true` |
| `app.buildMode` | `debug` |
| `app.compileSdkVersion` | `26.0.1.130` |
| `app.apiReleaseType` | `Release` |
| `app.minAPIVersion` / `targetAPIVersion` | `50101019` / `50101019` |
| `module.name` / `module.type` | `entry` / `entry` |
| `module.deviceTypes` | `phone,tablet,2in1` |

> 状态记录：产物为 debug 构建（`app.debug=true`、`buildMode=debug`）。本次仅记录，未发布，也未执行 release 发布脚本。

## 6. 产物时间与源码时间核对

扫描范围：`harmony/**`，排除 `build`、`node_modules`、`oh_modules`、`.hvigor`、`.idea`、`.preview`、`.cxx` 目录；纳入扩展名 `.ets/.ts/.js/.json/.json5/.cpp/.cc/.cxx/.c/.h/.hpp/.rs/.cmake/.txt/.md` 及 `CMakeLists.txt`。

- 范围内文件总数：182；纳入源码判断文件数：53
- 最新源码文件：`harmony/entry/src/main/ets/pages/Index.ets`
- 最新源码 mtime：`2026-12-20 08:28:42.064 +08:00`
- P2 相关源码时间：
  - `Index.ets`：`2026-12-20 08:28:42.064 +08:00`
  - `i18n.pseudo.ets`：`2026-12-20 08:19:40.482 +08:00`
  - `i18n.ets`：`2026-12-20 08:19:40.431 +08:00`
  - `Me.ets`：`2026-12-20 08:19:36.572 +08:00`
  - `otaAuto.ets`：`2026-12-20 08:19:17.411 +08:00`
- HAP mtime：`2026-12-20 08:29:22.125 +08:00`
- 源码晚于 HAP 的文件数：`0`
- 结论：当前 HAP 晚于纳入扫描的全部源码最后修改时间（约晚 40 秒），对应当前 P2 修复源码

## 7. 未修错误 / 未做项

### 未修错误

- 阻断错误 / 编译错误：0
- G1 门禁违规：0
- lint 工具缺失或内部错误：0
- 未消除但不阻断：1 条 hvigor 签名配置重名警告（见 §4）；G2 风险清单 99 处仅报告、不阻断
- 本次复核未修改业务代码去消除任何警告

### 未做项

- 未连接真机，未执行 `hdc` / `adb` 安装或调试
- 未发布、未上传 OTA、未执行 release 发布脚本
- 未读取私钥、证书口令或其他凭据
- 未执行 `git add` / `git commit` / `git push`
- 未清理或删除任何构建产物
- 本次复核未修改 `Me.ets`、`i18n.ets`、`i18n.pseudo.ets`、`easyssh-napi.d.ts`；这些文件的 mtime 为 08:19–08:28（实现方 P2 修复产生），均早于本次复核开始时间 08:38:24，本次未改动
- 本次未强制重跑 ArkTS 编译；`CompileArkTS`/`PackageHap`/`SignHap` 为 UP-TO-DATE，HAP 沿用实现方 08:29:22 产物
- 脚本按自身逻辑刷新了 `docs/clickable-risk-inventory.md`；新增/保留原始日志与本报告

## 8. 产物与证据清单

| 路径 | 说明 |
|---|---|
| `harmony/entry/build/default/outputs/default/entry-default-signed.hap` | 当前唯一有效验收 HAP（最新，SHA-256 `a5ad82b5…8c9e`） |
| `docs/ota-harmony-build-20261220-r2.raw.log` | 本次 08:38 构建/门禁原始日志（26,294 bytes） |
| `docs/ota-harmony-build-20261220.raw.log` | 08:05 旧构建日志（历史留存，对应已作废旧哈希 `bf3f708f…d461`） |
| `docs/ota-harmony-build-20261220.md` | 本报告（当前有效版本） |
| `docs/clickable-risk-inventory.md` | 构建脚本自动刷新的 G2 风险清单 |

## 9. 复核命令（本次实际使用）

```powershell
# 进程检查（排除当前 PowerShell 自身；排除 Jmail 路径后确认 EasySSH 构建进程）
Get-CimInstance Win32_Process | Where-Object {
  $_.ProcessId -ne $PID -and $_.Name -match '^(node|java|cargo|rustc|hvigorw|gradle|gradlew)(\.exe)?$' -and
  ($_.Name -match '^(hvigorw|gradle|gradlew)$' -or $_.CommandLine -match 'EasySSH[\\/](harmony|android)' -or
    ($_.Name -match '^(node|cargo|rustc)(\.exe)?$' -and $_.CommandLine -match 'hvigor|assembleHap' -and $_.CommandLine -notmatch 'jmail'))
} | Select-Object ProcessId,Name,CommandLine

# 产物校验
$hap = 'harmony\entry\build\default\outputs\default\entry-default-signed.hap'
Get-Item $hap | Select-Object FullName,Length,LastWriteTime
Get-FileHash $hap -Algorithm SHA256

# 解包读取 module.json（不落盘解包目录）
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $hap))
$e = $zip.Entries | Where-Object { $_.FullName -eq 'module.json' } | Select-Object -First 1
$sr = New-Object System.IO.StreamReader($e.Open(), [System.Text.Encoding]::UTF8)
$j = $sr.ReadToEnd() | ConvertFrom-Json
$sr.Close(); $zip.Dispose()
$j.app | Select-Object bundleName,versionName,versionCode,debug,buildMode,compileSdkVersion
```
