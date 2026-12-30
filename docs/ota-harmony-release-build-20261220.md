# EasySSH HarmonyOS 5.4.1 (5040100) release 模式 HAP 构建记录（2026-12-20）

- 角色：harmony-release 子代理（EasySSH HarmonyOS 收口构建）
- 工作目录：`B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH`
- 执行时间：2026-12-20 21:27:00 ～ 21:27:55（Asia/Shanghai）
- 目标产物：`dist\release\EasySSH-harmony-5.4.1-unsigned-cert.hap`
- 口径（与 5.3.10 相同）：`buildMode=release`、`debug=false`，但签名材料仍为 **debug profile / debug 证书**（本机无 release profile），仅作侧载归档，**不进线上 OTA、不进官网下载链接**。
- 未做：发布、上传、连真机、改业务源码、`git add/commit/push`、改动/清理旧产物、读取证书口令。

---

## 0. 并发前置检查（先停后建）

- 21:26:20 采样：EasySSH `cargo`/`rustc`/`hvigor` 构建进程均无（仅 Jmail tauri 构建 `jmail_win_bin`、XDownload node 自测、DshMobile 探针，不属 EasySSH 构建）。
- 21:27:00 构建前再次采样：无 `EasySSH\\(harmony|src-tauri)`、`assembleHap`、`hvigorw` 冲突进程，开始构建。
- 背景：20:57:41 首次采样时 EasySSH Windows 桌面构建（`scripts\build-v4-local.ps1` → `cargo build --release` → `rustc easyssh_lib`）仍在运行；按 brief 未启动 hvigor，21:02:45（5 分钟后）复检仍在跑，停报。主会话 21:26 通知 Windows 构建完成后才继续。

---

## 1. 版本基线（源码 / 构建配置）

- `harmony\AppScope\app.json5`：`bundleName=cn.easyssh.app`、`versionName=5.4.1`、`versionCode=5040100`（已读）。
- `VERSION`：`5.4.1`。
- `harmony\build-profile.json5`：`signingConfigs.default` 使用 `default_harmony_aZNH…=.cer/.p7b/.p12`、`keyAlias=debugKey`；`buildModeSet` 含 `debug`、`release`。
- Harmony 源码最新改动 mtime：`harmony\entry\src\main\ets\pages\Index.ets` 2026-12-20 08:28:42（早于本轮 HAP 21:27:54）。

---

## 2. 构建门禁（`-SkipBuild`）

命令（工作目录 `EasySSH`）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tools\build-harmony-guarded.ps1 -SkipBuild
```

结果：**EXIT=0**

- `G1 硬闸违规 0 处`（Text 且 @Builder/bindContentCover）
- `G2 风险清单 99 处`（仅报告，不阻断）
- `G1 overlay-order 违规 0 处`（`overlay-ok` 白名单放行 0 处；扫描 .ets 29 个 / Stack 块 9 个 / 解析错误 0 处）
- 附带刷新：`docs\clickable-risk-inventory.md`（G1=0 / G2=99 / overlay-order=0）

---

## 3. 构建

命令（工作目录 `EasySSH\harmony`）：

```powershell
hvigorw.bat assembleHap -p buildMode=release --no-daemon
```

- 开始 21:27:00（Asia/Shanghai），结束 21:27:55，耗时 55s（hvigor 计时 `BUILD SUCCESSFUL in 51 s 433 ms`）
- 退出码：**0**
- 任务：`33 tasks in total: 22 executed, 11 up-to-date`
- 完整日志（未删除）：`C:\Users\ZhenAn\AppData\Local\Temp\easyssh-harmony-release-541-20261220.log`（384 行）

### 3.1 输出末 30 行（已去除 ANSI 颜色码）

```text
WARN: ArkTS:WARN File: B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/harmony/entr
y/src/main/ets/pages/Index.ets:84:16
 'getContext' has been deprecated.

WARN: ArkTS:WARN File: B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/harmony/entr
y/src/main/ets/pages/Index.ets:229:7
 'AlertDialog' has been deprecated.

WARN: ArkTS:WARN File: B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/harmony/entr
y/src/main/ets/pages/Index.ets:229:19
 'show' has been deprecated.

WARN: ArkTS:WARN File: B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/harmony/entr
y/src/main/ets/pages/PocPage.ets:1:20
 Currently module for 'libeasyssh_napi.so' is not verified. If you're importing napi, its verification will be enabled 
in later SDK version. Please make sure the corresponding .d.ts file is provided and the napis are correctly declared.


> hvigor WARN: If obfuscation is needed, enable obfuscation settings in this build process; failing to do so may p
revent future obfuscation. 
               Properly configure obfuscation rules to avoid runtime issues.
> hvigor Finished :entry:default@PackageHap... after 4 s 182 ms 
> hvigor Finished :entry:default@PackingCheck... after 20 ms 
> hvigor WARN: A configuration with the same name 'default' exists in sign-config.json5. The configuration in sign
-config.json5 takes precedence.
> hvigor Finished :entry:default@SignHap... after 5 s 25 ms 
> hvigor Finished :entry:default@CollectDebugSymbol... after 9 ms 
> hvigor Finished :entry:assembleHap... after 1 ms 
> hvigor BUILD SUCCESSFUL in 51 s 433 ms 
33 tasks in total: 22 executed, 11 up-to-date
```

---

## 4. 产物核验与归档

源产物：`harmony\entry\build\default\outputs\default\entry-default-signed.hap`

| 项 | 实测 |
|---|---|
| 大小 | 17,307,267 B（16.50 MiB） |
| mtime | 2026-12-20 21:27:54 |
| SHA-256 | `836349cc88b4181ec455c3ca43ab82f7aca48e9620ebd98ee8c7327a6d5aff0e` |

归档副本：`dist\release\EasySSH-harmony-5.4.1-unsigned-cert.hap`

- 复制前目标不存在（未覆盖任何旧件；5.3.10、5.4.0 APK、5.4.1 APK 等旧件均保留）。
- 复制后大小 17,307,267 B，mtime 2026-12-20 21:27:54。
- 副本 SHA-256 `836349cc88b4181ec455c3ca43ab82f7aca48e9620ebd98ee8c7327a6d5aff0e`，与源产物一致。

### 4.1 `module.json`（读取自已签名 HAP 内 `module.json`，Entry Length=1670）

| 字段 | 值 |
|---|---|
| `app.bundleName` | `cn.easyssh.app` |
| `app.versionName` | `5.4.1` |
| `app.versionCode` | `5040100`（数字） |
| `app.buildMode` | `release` |
| `app.debug` | `false`（bool） |
| `app.vendor` | `easyssh` |
| `app.compileSdkVersion` | `26.0.1.130` |
| `app.targetAPIVersion` | `50101019` |
| `app.minAPIVersion` | `50101019` |
| `module.name` / `type` | `entry` / `entry` |
| `module.deviceTypes` | `phone,tablet,2in1` |

判定：**`buildMode=release`、`debug=false`、`5.4.1/5040100` 均满足**。

---

## 5. 验签结果（预期 debug profile / FAIL，如实记录）

命令（工作目录 `EasySSH`）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-hap-signature.ps1 -Hap dist\release\EasySSH-harmony-5.4.1-unsigned-cert.hap
```

退出码：**1**

```text
  hap=B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\dist\release\EasySSH-harmony-5.4.1-unsigned-cert.hap
  verify_exit=0 verify_success=True profile_type=debug
  leaf_owner=Owner: CN="����(1900680567217742401)\\,Development", OU=1900680567217742401, O=����, C=CN
HAP-SIGN-RESULT=FAIL reason=debug_profile（普通设备装不上：device-ids 白名单）
```

- `hap-sign-tool verify-app` 验签通过（`verify_exit=0 verify_success=True`），但 **`profile_type=debug`**。
- 叶子证书 Subject 含 `,Development` 标记（CN 中为开发者名，控制台 GBK 显示为乱码，未影响脚本判定）。
- 结论：**签名是 debug profile / debug 证书**；普通设备受限（profile 带 `device-ids` 白名单），**不是正式发布签名**。
- 处置：该 HAP 仅归档为 `unsigned-cert` 口径的侧载件；**未写入 `/ota/mobile/manifest.json`，未写入官网下载链接，未改 `dist\ota\harmony\manifest.json`**（该文件仍为 816B @2026-12-10 19:04:26，未动）。`dist\release\SHA256SUMS.txt` 亦未改动。

---

## 6. 本机 profile 盘点（只读）

盘点范围：`C:\Users\ZhenAn\.ohos\config\*.p7b`（共 6 个），使用 `hap-sign-tool.jar verify-profile`（JDK 1.8.0_392，`C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\lib\hap-sign-tool.jar`），输出到临时 JSON 后仅提取 `type` / `bundle-name` / `app-identifier` / 是否含 `device-ids`；未输出任何私钥/口令。盘点时间 2026-12-20 21:28:28。

| 文件 | verify rc | type | bundle | appId | device-ids |
|---|---|---|---|---|---|
| `default_harmony_aZNHxyDaW4BbeOPF95qvVAR2d7rOPfaDaQvrNvnE3ec=.p7b` | 0 | debug | cn.easyssh.app | 6918749283415247236 | 有 |
| `default_harmony_daau3-P2wlGZSlwW04divmTG9IWTmf3E03MUC2kFRsI=.p7b` | 0 | debug | com.dshmobile.app | 6918750739526265850 | 有 |
| `default_harmony_HzxyaUVgH5-7kYaz1bparreuzTf0L_3F_m20WWVsxsI=.p7b` | 0 | debug | com.jmail.app | 6918749922410740017 | 有 |
| `default_harmony_qe2U5mpWvpGaRjNnLYj2anIcIwzhA01XSfkuMsVFQSM=.p7b` | 0 | debug | cn.easyrdp.client | 6918749283911384549 | 有 |
| `default_harmony_t0oIkmi-APWT0sBzatwjs9ixu1ryttZCu_aU0AvtVS8=.p7b` | 0 | debug | cn.xdownload.mobile | 6918749284075212880 | 有 |
| `release_harmony_aZNHxyDaW4BbeOPF95qvVAR2d7rOPfaDaQvrNvnE3ec=.p7b` | 0 | **debug** | cn.easyssh.app | 6918749283415247236 | 有 |

- 目录下另有 `release.p12`、`release_harmony_aZNH…=.cer/.csr/.p12`（文件名带 release），但配套 `.p7b` 实测为 `type=debug`。
- **结论：本机不存在 release profile（type=release）**；EasySSH 可用 profile 均为 debug + device-ids 白名单。

---

## 7. 阻塞与正式发布所需材料

### 当前阻塞

1. **release profile 缺失**：`verify-hap-signature.ps1` 返回 `FAIL reason=debug_profile`；该包不能作为正式全量发布件，不能进 OTA/官网下载链接。
2. `harmony\build-profile.json5` 的 `signingConfigs.default` 指向 debug 证书/`debugKey`/debug profile。

### 正式发布需 LB 提供的最小材料

1. 华为 AGC 签发的 **release `.cer`**（发布证书）；
2. **release `.p7b`**（Provision Profile，`type=release`，bundle `cn.easyssh.app`，绑定上述发布证书）；
3. 对应 **`.p12` keystore** 及 **keyAlias / keystore 口令 / key 口令**；
4. 或提供 AGC 账号登录 DevEco Studio 走自动签名/AGC 构建（由 LB 在受控环境完成登录与签名配置）。

### 下一步（待 LB/主会话确认后）

- 用正式材料更新签名配置（不写入本库明文口令），重新 `hvigorw assembleHap -p buildMode=release --no-daemon`；
- 复跑 `verify-hap-signature.ps1`，要求 `HAP-SIGN-RESULT=PASS profile_type=release` 后，才具备进入 OTA/官网发布流程的前提。

---

## 8. 官网 HarmonyOS 区块 5.4.1 状态文案更新记录（2026-12-20 22:44～22:46 +08:00）

- 性质：**仅改官网移动端 HarmonyOS 行文案**；不发布 HAP、不改 Windows/Android 区块/链接、不构建、不连真机、不 `git add/commit`。
- 备份（先备份后修改）：`/root/ota-backups/harmony-status-20261220-20261220-224439/`
  - `download.html`：旧 SHA-256 `2797e9ffe64f6717f474b04d382c18156becc4cd280cc4b18fe4dba3c77f6d0e`（23113B）
  - `en-download.html`：旧 SHA-256 `872255c57663796952906c2956b350979871986cc0b195e15e15091dc655c5d2`（19679B）
- 修改前核对：本地 `site-server/site/download.html`、站点源 `/opt/dsh/workspace/easyssh-site/site/download.html`、webroot `/www/wwwroot/easyssh.cn/download.html` 三处哈希一致（`2797e9ff…6d0e`）；英文三处一致（`872255c5…c5d2`）。
- 新文案（中文）：
  - `HarmonyOS 5.4.1：release 模式构建完成，正式签名待补，暂不提供下载`
  - `5.4.1 release 模式 HAP 已归档；当前包仍为调试签名（device-ids 白名单），普通设备不可安装；待 AGC release 证书/Profile 重签并通过 release 验签后开放`
- 新文案（英文）：
  - `HarmonyOS 5.4.1: release-mode build completed; formal signing pending, not available for download yet`
  - `The 5.4.1 release-mode HAP is archived; it is still debug-signed with a device-ID allowlist and cannot be installed on regular devices. Downloads will open after re-signing with an AGC release certificate/profile and passing release verification.`
- 新页面哈希（本地 + 站点源 + webroot 共四页逐一一致，临时名→原子 `mv` 上传）：
  - 中文 `/download.html`：23192B，SHA-256 `997001704536b23c52051a394138e3630c94455f7a209f0a17ad8a199765fc44`
  - 英文 `/en/download.html`：19725B，SHA-256 `2221fe292087c97888b6e6e6a389e5fef9d663edabd087c3cfd8cb8252737aa4`
  - 四页回读：`/opt/dsh/workspace/easyssh-site/site/download.html` 与 `/www/wwwroot/easyssh.cn/download.html` 均为 `99700170…fc44`；两处 `en/download.html` 均为 `2221fe29…7aa4`。
- 回读（2026-12-20 22:45:58 +08:00）：
  - `https://easyssh.cn/download.html` 200，23192B，哈希 `99700170…fc44`，含新中文文案，无 `href="...hap"` 下载链接；
  - `https://easyssh.cn/en/download.html` 200，19725B，哈希 `2221fe29…7aa4`，含新英文文案，无 `href="...hap"` 下载链接；
  - `https://easyssh.cn/data/site-data.json` 200，`latestVersion=5.4.1`；
  - `https://easyssh.cn/ota/mobile/manifest.json` 200，SHA-256 `8e127bef…a988`，4 variants（stable/beta × 2 ABI，均 5.4.1）；
  - `https://easyssh.cn/ota/android/manifest.json` 200，SHA-256 `49b6af1b…eae9`，`version=5.4.1/versionCode=5040100`。
- `verify-release.ps1 -Version 5.4.1` 结果（exit=0）：
  ```
  [PASS] 首页/官网版本 — site-data latestVersion=5.4.1
  [PASS] changelog 新版本 — site-data changelog 含 v5.4.1（changelog 置顶版本: 5.4.1）
  [PASS] 下载白名单 EasySSH-5.4.1-portable.exe — 返回 ok:true
  [PASS] 下载白名单 EasySSH-5.4.1-win32-x64-portable.zip — 返回 ok:true
  ✅ verify-release v5.4.1 全部 PASS（4 项）
  ```
- 未做：未发布/未新增 HAP 下载链接（Harmony release HAP 仍缺正式证书/Profile，debug HAP 不发布）；未改 Android/Windows 区块与链接；未构建；未连真机；未 git commit。
