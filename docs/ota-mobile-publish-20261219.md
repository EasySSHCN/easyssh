# EasySSH 统一 mobile OTA 清单发布脚本（easymobile-ota-v1）——用法与验收记录（2026-12-19）

- 角色：EasySSH OTA 实施子代理。
- 范围：仅新增 `scripts/lib/ota-ed25519.ps1`、`scripts/mobile-ota-publish.ps1`、本文件；**未改**旧发布脚本、客户端、构建配置；未构建 APK/HAP；未联网；未连真机；未读取/打印真实私钥、keystore、凭据；未执行真实发布/上传。
- 依据：`docs/六项目手机端OTA方案-20261219.md` §2/§6、`docs/ota-m0-manifest-harmony-baseline-20261219.md` §5。

## 1. 文件与实现要点

| 文件 | 说明 |
|---|---|
| `scripts/lib/ota-ed25519.ps1` | 从 `android-ota-publish.ps1` 抽取的纯 PowerShell Ed25519 函数/常量（`Get-PublicKeyBytes` L181、`Invoke-Ed25519Sign` L191、`Invoke-Ed25519Verify` L208、`Get-Ed25519Fingerprint` L70、`Get-Utf8Bytes` L66 等）；纯函数、不读写文件/密钥；UTF-8 BOM。 |
| `scripts/mobile-ota-publish.ps1` | 统一 mobile 清单生成 + 原始字节签名 + 本地回读；参数见 L37；内嵌公钥 L64；证书指纹 L65；Android APK 预检 L200（调用点 L520）；Harmony HAP release 验签 L252（调用点 L577）；`-MergeExisting` 合并 L604；临时文件验签后落位 L655-656；回读 L664；自检 L348；PASS 标记 L727。UTF-8 BOM。 |
| `scripts/mobile-ota-verify-live.ps1` | 线上回读门禁（只读）：原始字节验签→解析 JSON→schema/每个存在平台 appId+非空 variants（禁 `variants:[]`，至少一个平台）→Content-Type/Cache-Control→旧入口 200→Android/Harmony 全部 variant 字段+HTTPS+HEAD/GET 全量 sha256/size 校验（流式，不落盘）；输出 `MOBILE-OTA-LIVE=PASS|FAIL`。UTF-8 BOM。 |
| `scripts/harmony-ota-publish.ps1` | 新增 HAP release 硬门禁 `Invoke-HapReleaseGate`：生成清单前子进程调用 `verify-hap-signature.ps1 -Hap <HapPath>`，仅 `HAP-SIGN-RESULT=PASS profile_type=release` 且 exit=0 才继续；无绕过开关。 |
| `docs/ota-mobile-publish-20261219.md` | 本文件。 |

### 1.1 manifest 契约
- 根：`schema:"easymobile-ota-v1"`、`generatedAt`、`platforms{...}`；**只包含有非空 variants 的平台对象**（android 和/或 harmony），禁止输出 `variants:[]`；最终清单至少有一个平台非空（2026-12-20 修复 P0）。
- Android variant 字段顺序：`version,versionCode,url,sha256,size,abi,minSdk,channel,minVersion,notes,publishedAt,rolloutPercent`；每个 ABI 一个 variant，同一 APK 复用 URL/sha256/size。
- Harmony variant 用 `api` 替代 `minSdk`（`api>0`、`abi=arm64-v8a`）；未提供 `-HapPath` 时本次不新增 harmony variant（不伪造 release 包；最终若无任何非空平台则失败）；提供 `-HapPath` 时必须通过 `verify-hap-signature.ps1` 的 release 门禁，且 HAP 内 `pack.info`/`module.json` 的 `bundleName/versionName/versionCode` 与参数及 `harmony/AppScope/app.json5` 一致。
- `manifest.json`：UTF-8 无 BOM、固定字段顺序、以 LF 结束；签名覆盖其**原始字节**。
- `manifest.json.sig`：64 字节 Ed25519 签名的标准 base64 单行（88 字符）+ 单个 LF（ASCII）。
- 唯一包文件名（2026-12-20 修复 P1-1）：Android `EasySSH-android-<Version>-<Channel>-<versionCode>-<sha256前8>.apk`；Harmony `EasySSH-harmony-<Version>-<Channel>-<versionCode>-<sha256前8>.hap`。URL = `BaseUrl + 该唯一文件名`；BaseUrl 必须以 `/` 结尾；仅 `https://`（`-AllowHttp` 仅本地自测）。
- 目标包已存在且 sha256/size 不同则失败（不覆盖）；最终清单同一 URL 只能对应同一 `(sha256,size)`，冲突直接失败。
- `-OutDir` 默认 `dist/ota/mobile`（相对 EasySSH 仓库根）；包复制到 `<OutDir>/android/<filename>`（Harmony 为 `<OutDir>/harmony/<filename>`）。

### 1.2 参数（L37 起）
`-Platform android|harmony`（默认 android）、`-ApkPath`（Android 必填）、`-HapPath`（Harmony 可选）、`-Version`、`-VersionCode`、`-Abis`（默认 `arm64-v8a,armeabi-v7a`）、`-MinSdk`（默认 26）、`-Api`（Harmony API，缺省读 `harmony/build-profile.json5` 的 `compatibleSdkVersion`，当前为 19）、`-Channel stable|beta`（默认 stable）、`-MinVersion`（**必填**，正则 `^\d+\.\d+\.\d+$`，无默认值；`-SelfTest` 无需）、`-RolloutPercent`（0..100，默认 100）、`-Notes`/`-NotesFile`（二选一且非空）、`-PublishedAt`（默认当前 UTC，`...Z`）、`-BaseUrl`（Android 默认 `https://easyssh.cn/ota/mobile/android/`；Harmony 默认 `https://easyssh.cn/ota/mobile/harmony/`）、`-OutDir`、`-KeyFile`（缺省回落 `$env:EASYSSH_OTA_KEY_FILE`）、`-MergeExisting`、`-SelfTest`、`-SkipApkCheck`（仅本地调试）、`-AllowHttp`（仅本地自测）。

### 1.3 门禁行为
- 版本默认从 `android/app/build.gradle.kts` 或 `harmony/AppScope/app.json5` 读取；Android APK 预检会校验包名 `cn.easyssh.app`、实际 `versionCode`/`versionName` 与参数一致、签名证书 SHA-256 等于 `6616979d…c475`。
- APK 预检自动发现 `ANDROID_HOME` / `ANDROID_SDK_ROOT` 下最高版本 `build-tools` 的 `apksigner.bat` / `aapt2.exe`（或 PATH）；调用运算符 + 数组参数；工具缺失时非 `-SkipApkCheck` 明确失败。
- 私钥须与内嵌公钥 `8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=`（指纹 `949e8a210e041e46`）匹配，否则在复制包/产出 manifest 前失败。
- 所有校验通过后先写 `*.tmp` 并验签，成功才 `Move-Item` 到 `manifest.json` / `manifest.json.sig`；随后回读最终文件重新验签、验篡改 1 字节拒绝、验包 size/sha256 与 manifest 一致。
- 输出 `MOBILE-OTA-PUBLISH=PASS`（或 `FAIL reason=...`，exit 1）。脚本不执行上传/SSH/curl，只打印下一步：先传包 → `.sig` → `manifest.json` → 回读。

## 2. 用法

```powershell
# 离线自检（不读私钥、不写发布物）
powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 -SelfTest

# Android 发布物生成（示例；本次未执行）
powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 `
  -Platform android -ApkPath android\app\build\outputs\apk\release\app-release.apk `
  -NotesFile docs\it-v535b\notes-5.4.0.txt -MinVersion 5.3.10 -RolloutPercent 100

# 合并 beta 渠道进已有 manifest
powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 `
  -Platform android -ApkPath <beta.apk> -Channel beta -Notes "<beta notes>" -MergeExisting

# Harmony 预留（无 release HAP 时本次不新增 harmony variant；需已有非空平台或显式提供 HAP）
powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 -Platform harmony -Notes "<notes>" -MergeExisting
```

## 3. 验收记录（本次实际执行）

### 3.1 BOM 回读（写盘后读取前 3 字节）
```
EasySSH\scripts\lib\ota-ed25519.ps1        first3=EF BB BF  size=9472
EasySSH\scripts\mobile-ota-publish.ps1     first3=EF BB BF  size=38557
```

### 3.2 `-SelfTest`（Windows PowerShell 5.1，离线，exit=0）
命令：`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 -SelfTest`
输出原文：
```
[1/4] RFC 8032 §7.1 TEST 1（空消息）…
[2/4] RFC 8032 §7.1 TEST 2（1 字节消息 0x72）…
[3/4] manifest 原始字节签名/验签 + 篡改 1 字节拒绝 …
[4/4] 内嵌公钥常量结构校验（base64 32B + 合法曲线点）…
内嵌公钥指纹(前16): 949e8a210e041e46
MOBILE-OTA-SELFTEST=PASS
EXIT=0
```

### 3.3 隔离夹具验证（仅 `%TEMP%`，一次性**测试用**密钥 + 假 APK；未使用真实私钥、未写仓库发布物、已清理）
做法：将脚本复制到临时目录并把内嵌公钥常量替换为测试种子（`0x01..0x20`）对应公钥，以 `-SkipApkCheck -AllowHttp` 跑本地夹具，结果：
```
testPubFp=65b60673d6ed884b
A-android-stable rc=0 pass=True
after A: android=2 abis=arm64-v8a,armeabi-v7a harmony=0 fields=version,versionCode,url,sha256,size,abi,minSdk,channel,minVersion,notes,publishedAt,rolloutPercent apkCopied=True
B-harmony-empty rc=0 pass=True
after B: android=2 harmony=0
C-android-beta-merge rc=0 pass=True
after C: variants=4 channels=stable,stable,beta,beta
D-android-stable-replace rc=0 pass=True
after D: variants=4 stableRollout=50,50 betaCount=2 stableMinSdk=26,26
sigBytes=89
E-env-key rc=0 pass=True
verifyOriginal=True verifyTampered=False
F-both-notes rc=1 unchanged=True failMarker=True
G-http-default rc=1 failMarker=True
H-no-trailing-slash rc=1 failMarker=True
I-realpub-fakekey rc=1 failMarker=True manifestExists=False
fixtureCleaned=True
```
说明：
- A：默认两 ABI 生成 2 个 variant，字段齐全，APK 已复制到 `<OutDir>/android/`；
- B：`-Platform harmony` 无 `-HapPath` 合并后 `harmony.variants=[]` 且保留 Android variants；
- C/D：`-MergeExisting` 按 platform+abi+channel(+minSdk) 替换 stable，保留 beta；
- E：`-KeyFile` 缺省回落 `EASYSSH_OTA_KEY_FILE` 生效；
- `verifyOriginal=True / verifyTampered=False`：落盘 manifest 原始字节验签与篡改 1 字节拒绝；
- F/G/H/I：二选一 notes、非 https、BaseUrl 非 `/` 结尾、真实内嵌公钥与测试私钥不匹配，均失败且不改写/不产出 manifest；
- `sigBytes=89`：88 字符 base64 + 1 LF。

### 3.4 未执行/未覆盖项
- 未在真实 APK 上运行 `apksigner.bat` / `aapt2.exe` 预检（本次禁止真实发布；工具发现逻辑已确认本机 `B:\dev\android-sdk\build-tools\36.0.0\` 存在 `apksigner.bat` 与 `aapt2.exe`）。
- 未运行 Harmony `-HapPath` 分支（需要 release profile 的 HAP 及验签工具链；按规范不伪造 release 包）。
- 未运行旧脚本 `android-ota-publish.ps1`（未改动）；未做线上回读/上传。
- 未读取真实 OTA 私钥、keystore 或 credentials 内容。

## 4. 复核要点
- 中文 `.ps1` 必须 UTF-8 BOM（本文件涉及的两个 `.ps1` 均已回读 `EF BB BF`）。
- 正式发布默认拒绝 `http://`；`-AllowHttp` 与 `-SkipApkCheck` 仅用于本地测试。
- 一次定稿、一次签名、一次部署：`notes` 改动会导致 manifest 字节与签名变化，须重新走发布流程。

## 5. 发布门禁补全（2026-12-19 第二轮）

### 5.1 新增 `scripts/mobile-ota-verify-live.ps1`（线上回读门禁，只读）
- 参数（L19）：`-ManifestUrl` 默认 `https://easyssh.cn/ota/mobile/manifest.json`、`-LegacyUrl` 默认 `https://easyssh.cn/ota/android/manifest.json`、`-ExpectVersion`（可选）、`-SkipPackageDownload`（默认 false）、`-TimeoutSec` 默认 20。
- 校验顺序：GET manifest 与 `<ManifestUrl>.sig`（HttpWebRequest，保留原始字节/响应头）→ 用内嵌公钥 `8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=` 对 manifest 原始字节验签（L308-312，**先于 JSON 解析**）→ 解析 JSON → schema `easymobile-ota-v1` → `platforms.android.appId=cn.easyssh.app` 与 variants 字段完整性（L202）→ `-ExpectVersion` 命中 → Content-Type（manifest 需 JSON；sig 允许 `application/octet-stream`/`text/plain`）→ Cache-Control 必须含 `no-cache`（`must-revalidate` 缺失记 WARN）→ 旧入口 `LegacyUrl` 必须 HTTP 200（仅状态，L362）→ 每个 Android variant：https URL、HEAD 长度（若支持）、GET 全量流式下载算 sha256/size 比对（L144，不落盘；`-SkipPackageDownload` 时跳过 GET 并明示）。
- 同一 URL 的多个 ABI variant 复用同一次下载/HEAD 结果（仍逐 variant 比对 sha256/size）。
- 输出逐项 `[PASS]/[FAIL]/[WARN]/[SKIP]` 摘要；全部通过输出 `MOBILE-OTA-LIVE=PASS`，否则 `MOBILE-OTA-LIVE=FAIL reason=...` 并 exit 1。
- 本轮**未联网运行**，仅做静态语法检查。

### 5.2 `scripts/harmony-ota-publish.ps1` 增加 HAP release 硬门禁
- 新增 `Invoke-HapReleaseGate`（L328-348），主流程在 HAP 路径校验后、读取 app.json5/私钥前调用（L422-423）。
- 子进程调用 `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\verify-hap-signature.ps1 -Hap <HapPath>`（调用运算符 + 数组参数、合并捕获 stderr、局部降级 ErrorActionPreference、记录 `$LASTEXITCODE`）；仅当 exit=0 且输出含 `HAP-SIGN-RESULT=PASS profile_type=release` 才继续；不传 `-AllowDebug`，无绕过开关。debug profile/验签失败/门禁脚本缺失一律 throw，在 `manifest.json` 写入前终止。
- 未实际运行发布脚本（无 release HAP）。

### 5.3 静态语法检查（Windows PowerShell 5.1，PSParser）
命令（临时检查脚本调用）：`powershell.exe -NoProfile -ExecutionPolicy Bypass -File <parse-check.ps1>`，内部对下列文件执行 `[System.Management.Automation.Language.Parser]::ParseFile($f, [ref]$tokens, [ref]$errors)`。
结果原文：
```
PARSE-OK mobile-ota-verify-live.ps1 tokens=2960
PARSE-OK harmony-ota-publish.ps1 tokens=4104
PARSE-OK mobile-ota-publish.ps1 tokens=5180
PARSE-OK ota-ed25519.ps1 tokens=2096
PSVersion=5.1.19041.7940 parseBad=0
PARSE_EXIT=0
```
BOM 回读（写完/改完重新回读前 3 字节）：
```
mobile-ota-verify-live.ps1  first3=EF BB BF  size=19708
harmony-ota-publish.ps1     first3=EF BB BF  size=27452
mobile-ota-publish.ps1      first3=EF BB BF  size=38557
ota-ed25519.ps1             first3=EF BB BF  size=9472
```

### 5.4 本轮未做项
- 未实际联网回读 `easyssh.cn`（`mobile-ota-verify-live.ps1` 未运行）。
- 未运行 `harmony-ota-publish.ps1`（未执行真实发布/验签；无 release HAP）。
- 未构建、未改客户端、未上传/发布、未读取真实私钥/keystore/credentials。

## 6. 静态审查 P0/P1-2/P2-3/P3-1 修复与冒烟（2026-12-20）

### 6.1 脚本修复点
- **P0（空平台对象）**：`mobile-ota-publish.ps1` 只把 `variants.Count > 0` 的平台写入 `platforms`（L771-785），最终清单无任何非空平台直接失败；落盘前再次校验“存在平台 variants 非空、至少一个平台、未知平台拒绝”（L836-880+）。`-Platform harmony` 未给 `-HapPath` 时本次不新增 harmony variant，但 `-MergeExisting` 保留另一平台非空对象。
- **P1-1（唯一文件名/冲突/全量本地回读）**：Android 文件名 `EasySSH-android-<Version>-<Channel>-<versionCode>-<sha256前8>.apk`（L641），Harmony `EasySSH-harmony-<Version>-<Channel>-<versionCode>-<sha256前8>.hap`（L717）；目标已存在且 sha256/size 不同即失败（L661/L734），不再 `-Force` 覆盖。最终清单做全局 URL→`(sha256,size)` 一致性检查（L786-803）。本地回读覆盖最终清单**全部** variant（按 `平台+URL` 分组）：本地有文件则必须 sha256/size 一致；本次新增 URL 本地缺失直接失败；旧 URL 本地缺失默认 FAIL（2026-12-20 复审收口，见 §7），仅显式 `-AllowUnverifiedOldUrl` 才继续并输出 `MOBILE-OTA-PUBLISH=PASS_WITH_UNVERIFIED_OLD`。
- **P1-2（线上门禁全平台）**：`mobile-ota-verify-live.ps1` 对每个**存在**平台校验 `appId` 且 `variants` 非空（`variants:[]` 直接 FAIL，`platforms.nonEmpty` 要求 android/harmony 至少一个存在且非空）；`Get-VariantProblems($V,$Plat)` 按平台校验（Harmony `api>0`、`abi=arm64-v8a`，L205-244）；循环覆盖所有存在平台/全部 variant 的 HTTPS URL、HEAD、GET 全量 sha256/size（L384-）。
- **P2-3（HAP 元数据）**：`Get-HapMetadata`（L338-349）用 `System.IO.Compression.ZipFile` 读取 HAP 内 `pack.info`（优先）或 `module.json`，解析 `bundleName/versionName/versionCode`；`Invoke-HapPrecheck`（L351-）在 release 验签后校验 `bundleName=cn.easyssh.app`、versionName/versionCode 与参数一致（不匹配中止）；Harmony 主流程另校验参数与 `harmony/AppScope/app.json5` 一致。
- **P3-1（MinVersion 必填）**：删除 `0.0.0` 默认值，缺少或不符合 `^\d+\.\d+\.\d+$` 一律失败（L522-524）；`-SelfTest` 在此前分支，无需 `-MinVersion`。
- 临时文件验签、清单结构、URL 一致性、本地包回读全部通过后才 `Move-Item` 落位；落位后再做最终原始字节回读（L914-921）。签名密钥仍只接收路径，不打印内容。

### 6.2 冒烟（仅 `%TEMP%`；真实 5.3.10 APK + 真实 OTA key；产物用后已清理；未联网/未写 dist）
- 真实 APK：`dist/release/EasySSH-android-5.3.10.apk`（sha256 `3cab7c37…e910c3`，size 16424347）；显式 `-Version 5.3.10 -VersionCode 5031000 -MinVersion 5.3.10`（源 gradle 当前已 bump 到 5.4.0/5040000，默认值会按设计在 APK 预检处失败）。
- 冒烟 A（android stable）：exit=0，APK 预检通过（`appId=cn.easyssh.app versionCode=5031000 certSha256=6616979d…c475`）；`platforms=[android]`，`androidVariants=2`，唯一 URL `https://easyssh.cn/ota/mobile/android/EasySSH-android-5.3.10-stable-5031000-3cab7c37.apk`，本地文件仅该唯一名；输出 `localCheck: URL组通过=1（覆盖 variants=2），未本地复核旧URL=0` 与 `MOBILE-OTA-PUBLISH=PASS`。
- 冒烟 B（`-Channel beta -MergeExisting` 同一临时目录）：exit=0；`variants=4 channels=stable,stable,beta,beta`，2 个不同 URL（stable/beta 各一），目录内两个唯一文件；`localCheck: URL组通过=2（覆盖 variants=4）`；`MOBILE-OTA-PUBLISH=PASS`。
- 冒烟 C（缺 `-MinVersion`）：exit=1，`MOBILE-OTA-PUBLISH=FAIL reason=缺少 -MinVersion（必填，格式 X.Y.Z，例 5.3.10）`，未产出 manifest。
- 冒烟 D（`-Platform harmony` 无 `-HapPath` 且无已有清单）：exit=1，`MOBILE-OTA-PUBLISH=FAIL reason=最终清单没有任何非空平台 variants…`，未产出 manifest（不再写 `variants:[]`）。
- 冒烟 E（旧 manifest 中保留 variant 与新 variant URL 相同但 sha/size 不同，`-MergeExisting`）：exit=1，`MOBILE-OTA-PUBLISH=FAIL reason=最终清单 URL 冲突: …`，原 manifest 哈希未变（冲突在落位前中止）。
- 临时目录已清理（`TEMP_CLEANED=True`）。

### 6.3 自检 / 语法 / BOM
- `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 -SelfTest` → `MOBILE-OTA-SELFTEST=PASS`，exit=0。
- Windows PowerShell 5.1.19041.7940 `Parser::ParseFile`：`mobile-ota-publish.ps1 tokens=6881`、`mobile-ota-verify-live.ps1 tokens=3143`，`parseBad=0`。
- BOM 回读：两个修改脚本前 3 字节均为 `EF BB BF`。

### 6.4 未做项
- 未联网回读 `easyssh.cn`（`mobile-ota-verify-live.ps1` 未运行线上请求）。
- 未用真实 release HAP 跑 Harmony 发布分支（无 release HAP；HAP 元数据解析与门禁为静态/逻辑层修改）。
- 未改客户端/Rust、未构建、未上传/发布、未写 `dist`，未打印真实密钥内容。

## 7. 复审第 2 轮剩余 P2/P3 收口（2026-12-20）

### 7.1 修复点
- **P2 残留（旧 URL 本地缺失仍 PASS）**：`mobile-ota-publish.ps1` 在最终清单本地回读中，若 `$unverifiedOld.Count -gt 0`：
  - 默认（未加 `-AllowUnverifiedOldUrl`）直接 FAIL，且失败发生在 `Move-Item` 落位之前，旧 manifest 不被改写；
  - 显式 `-AllowUnverifiedOldUrl` 时继续，打印 WARN 与未本地复核旧 URL 列表，末尾输出 `MOBILE-OTA-PUBLISH=PASS_WITH_UNVERIFIED_OLD`（不再输出 `MOBILE-OTA-PUBLISH=PASS`）。
  - 新增参数 `-AllowUnverifiedOldUrl`（switch，默认 false）。
- **P3（`-Platform harmony -MergeExisting` 无 `-HapPath` 被 `$newUrls.Count < 1` 拒绝）**：删除该拒绝；`$newUrls` 可为空，继续执行结构/URL 冲突/签名/最终回读校验。最终清单至少一个非空平台仍强制；纯重签/合并且本地旧包齐全时输出 `MOBILE-OTA-PUBLISH=PASS`，旧包缺失按上述 P2 规则处理（默认 FAIL，`-AllowUnverifiedOldUrl` 时 `PASS_WITH_UNVERIFIED_OLD`）。

### 7.2 冒烟（`%TEMP%`，真实 5.3.10 APK + 真实 OTA key，均已清理；未联网/未写 dist）
- `stable` 后再 `beta -MergeExisting`（两包都在 OutDir）：两次 exit=0；合并输出 `localCheck: URL组通过=2（覆盖 variants=4），未本地复核旧URL=0`，`MOBILE-OTA-PUBLISH=PASS`。
- 删除本地 stable 包后再 `beta -MergeExisting`（不加开关）：exit=1，`MOBILE-OTA-PUBLISH=FAIL reason=本地回读失败：最终清单有 1 个保留旧 URL 在本地产物中缺失/未本地复核…`，原 manifest 哈希未变。
- 同上加 `-AllowUnverifiedOldUrl`：exit=0，输出 WARN 列表、`localCheck: URL组通过=1（覆盖 variants=2），未本地复核旧URL=1` 与 `MOBILE-OTA-PUBLISH=PASS_WITH_UNVERIFIED_OLD`（无 `MOBILE-OTA-PUBLISH=PASS` 行）。
- `-Platform harmony -MergeExisting` 无 `-HapPath`（已有 android stable/beta 且本地包齐全）：exit=0，`variants: android=4 harmony=0 (new=0)`，`platforms=[android]`，`generatedAt` 变化并重签，`localCheck: URL组通过=2（覆盖 variants=4），未本地复核旧URL=0`，`MOBILE-OTA-PUBLISH=PASS`。
- 同上但删除本地 stable 包：默认 exit=1（旧 URL 未本地复核 FAIL）；加 `-AllowUnverifiedOldUrl` exit=0 输出 `PASS_WITH_UNVERIFIED_OLD`。
- 临时目录已清理（`TEMP_CLEANED=True`）。

### 7.3 Parser / SelfTest / BOM
- PS 5.1.19041.7940 `Parser::ParseFile`：`mobile-ota-publish.ps1 tokens=6945`、`mobile-ota-verify-live.ps1 tokens=3143`、`harmony-ota-publish.ps1 tokens=4104`、`ota-ed25519.ps1 tokens=2096`，`parseBad=0`，`PARSE_EXIT=0`。
- `scripts\mobile-ota-publish.ps1 -SelfTest` → `MOBILE-OTA-SELFTEST=PASS`，exit=0。
- BOM 回读：`mobile-ota-publish.ps1` 前 3 字节 `EF BB BF`（52948 字节）。

### 7.4 未做项
- 未联网回读线上清单；未用真实 release HAP 跑 Harmony 发布分支；未改客户端/Rust；未构建、未上传/发布、未写 `dist`；未打印真实密钥内容。
