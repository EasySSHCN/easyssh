# EasySSH v5.3.9 第三轮独立复审（产物级 / 只读）

- 复审时间：2026-12-12 12:42–13:05（Asia/Shanghai），评审时点以命令实跑输出为准
- 复审者：独立复审子代理 `review-v539-final`（不复用前两轮结论、不读任何自述/交付回报/coord/复审报告）
- 授权读取范围：**代码本体 + 产物字节 + 门禁脚本真实输出 + 项目 AGENTS.md**
- 仓库状态：HEAD `334c833c762e66e1a8d8bceb4f7bf4e5e7c7592d`（`release: v5.3.9 产物重建（新公钥+体积裁剪）+ VERSION/SHA256SUMS + 文档口径`，2026-12-12 07:44:11）
- 工作区未提交改动：`AGENTS.md`、`SHA256SUMS.txt`（见 P1-3）、`DELIVERY.md`（未读）、`docs/*`、`tools/*`

---

## 一、六项判定表

| # | 核查项 | 判定 | 一句话证据 |
|---|---|---|---|
| 1 | 产物与代码同源 | **PASS** | APK 07:30:10 > 最新安卓源 07:27:53；HAP 07:40:48 > 最新鸿蒙源 07:39:45；APK 内两 ABI 的 `libeasyssh_android.so` 与 `jniLibs` **SHA-256 完全相同** |
| 2 | OTA 换钥生效 | **PASS** | 四份 so（APK×2 + HAP×2）均命中新公钥 1 次、旧公钥 **0** 次；manifest 签名用新公钥验签通过、旧公钥验签失败 |
| 3 | 防回放（版本严格递增） | **PASS** | 双端 `ensure_version_increasing()`（android `ota.rs:180` / ohos `ota.rs:253`）在验签之后 `otaCheck` 回包之前调用，拒绝返回 `OTA_VERSION|...`；`MeScreen.kt:1502` 保留 versionCode 兜底 |
| 4 | 探针清除 | **PASS** | `harmony/entry/src + crates + android/app/src` 共 157 个源文件，`easyssh-f38|easyssh-n1` **0 命中**；且 APK dex（25,297,176 B）与 HAP abc/so（9,310,347 B）产物字节同样 **0 命中** |
| 5 | 门禁实跑 | **PASS** | `lint-harmony-clickable.py` → G1 **0**（G2 101，不阻断），exit 0；`lint-harmony-overlay-order.py` → G1 **0**（28 文件/9 Stack/0 解析错误），exit 0；`build-harmony-guarded.ps1` 三处 fail-closed 逻辑成立（含否定自测） |
| 6 | `SHA256SUMS.txt` 可复算 | **FAIL** | 7 行**摘要值本身全部正确**（逐行重算 True），但文件带 UTF-8 BOM 且 5 行路径不可解析 → 标准 `sha256sum -c` 直接失败（首行 "no properly formatted checksum lines found"）；且工作副本 ≠ HEAD 提交版本。版本三处一致（VERSION / APK versionName / manifest.version = 5.3.9）本身 **PASS** |

**总判定：5 PASS / 1 FAIL（第 6 项）**。P0 = 0，P1 = 4，P2 = 4。

---

## 二、逐项证据

### 1. 产物与代码同源 — PASS

产物时间/大小/摘要：

| 产物 | 大小 | mtime | SHA-256 |
|---|---|---|---|
| `android/app/build/outputs/apk/release/app-release.apk` | 16,424,351 | 2026-12-12 **07:30:10** | `2f7254d5186d1ff97aa0cdb6b1f74ff660ba98a2f045e6dba5d5f8017cb605c8` |
| `harmony/entry/build/default/outputs/default/entry-default-signed.hap` | 10,721,842 | 2026-12-12 **07:40:48** | `2881b70be2e8d19d38504c49bf610c09d9ac44a3afca9c320b9e7cdc02caf2c2` |

源码侧最新修改时间（`Get-ChildItem -Recurse` 取 max）：

| 树 | 最新文件 | mtime | 与产物时差 |
|---|---|---|---|
| `android/app/src` | `main/jniLibs/{arm64-v8a,armeabi-v7a,x86_64}/libeasyssh_android.so`、`main/java/uniffi/easyssh_android/easyssh_android.kt` | **07:27:53** | 产物晚 **2m17s** |
| `android/app/src`（Kotlin 本体） | `ui/pages/MeScreen.kt` / `bridge/SshBridge.kt` / `bridge/OtaInstaller.kt` | 07:12:54 / 07:12:46 / 07:12:44 | 产物晚 17m+ |
| `crates/**`（排除 target） | `easyssh-android/src/lib.rs` 07:13:13、`easyssh-ohos/src/ota.rs` 07:11:40、`easyssh-android/src/ota.rs` 07:11:13 | ≤ 07:27:53 | 均早于两个产物 |
| `harmony/entry/src` | `main/ets/pages/Me.ets` 07:14:23（其后 SftpBrowse 06:17、Tools 06:14、TerminalPage 06:14） | **07:14:23** | HAP 晚 **26m25s** |
| `harmony/`（排除 build/.hvigor） | `entry/libs/{x86_64,arm64-v8a}/libeasyssh_napi.so` | **07:39:45 / 07:36:23** | HAP 晚 **1m03s** |

APK 内 so ⇄ `jniLibs` 逐 ABI 同字节（SHA-256 级）：

| ABI | APK 内 | `jniLibs` 源 | 一致 |
|---|---|---|---|
| arm64-v8a | 3,413,304 / `8467ce13933114ce7bd0b0558f4d90d84ea6eec350fc79a7893567711d43a9d7` | 同 size / 同 sha | ✅ |
| armeabi-v7a | 2,523,888 / `f5bf90b59870d664998c447b231130983adb1cde14410c1f86c5f755e65f9c24` | 同 size / 同 sha | ✅ |
| x86_64 | **未打入 release APK** | 4,021,256 / `e41a02a69eba38d1e394929e7b024cc68f03941b19806463189134f21517ee39` | 属预期（`android/app/build.gradle.kts:20-24`：release 仅 `arm64-v8a, armeabi-v7a`） |

补充（产物侧自证）：
- `aapt2 dump badging`：`package: name='cn.easyssh.app' versionCode='5030900' versionName='5.3.9' … native-code: 'arm64-v8a' 'armeabi-v7a'`。
- `apksigner verify`：Verifies；v2 = true，v1/v3/v3.1/v4 = false；证书 `CN=EasySSH, OU=Mobile, O=EasySSH`（自定义发布证书，非 `CN=Android Debug`），证书 SHA-256 `6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475`。
- HAP 内 `libeasyssh_napi.so` 与 `harmony/entry/libs/*` 同源但**非同字节**（strip 差异，见 P2-3）：HAP arm64 3,586,792 vs libs 3,587,032；HAP x86_64 4,194,704 vs libs 4,194,944。

### 2. OTA 换钥生效 — PASS

扫描口径：对四份 so 做 ASCII 字节检索（新钥 `8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I`，旧钥 `dCXX0unDhXX380iOBX3F3QJwbNX/MO2ZrbXWgmRrAOY`）：

| 产物内 so | 大小 | 新公钥命中/偏移 | 旧公钥 | 判定 |
|---|---|---|---|---|
| APK `lib/arm64-v8a/libeasyssh_android.so` | 3,413,304 | 1 @ `397151` | **0** | OK |
| APK `lib/armeabi-v7a/libeasyssh_android.so` | 2,523,888 | 1 @ `346988` | **0** | OK |
| HAP `libs/arm64-v8a/libeasyssh_napi.so` | 3,586,792 | 1 @ `397810` | **0** | OK |
| HAP `libs/x86_64/libeasyssh_napi.so` | 4,194,704 | 1 @ `386251` | **0** | OK |

（另扫 `jniLibs/x86_64` 未打入 APK 的那份：新 1 / 旧 0，同样干净。）

源码常量：`crates/easyssh-android/src/ota.rs:54`、`crates/easyssh-ohos/src/ota.rs:84` 均为 `8/wz+…bz8I=`（32 字节，指纹 `949e8a210e041e46`）。

密码学闭环（三条独立证据）：
1. `keys/ota-ed25519.key` 的 32 字节种子重导出公钥 == 内嵌公钥（`sign/verify` 手测 MATCH: True；脚本 `scripts/ota-embedded-pubkey-selftest.ps1` 亦 `SELFTEST PASS`，exit 0）。
2. 现网清单 `dist/ota/android/manifest.json` 的 `signature` 用**新**公钥验签 **VALID**，用**旧**公钥验签 **失败**（canonical 消息按 `ota_canon.rs:70-82` 复算，7 行）。
3. 篡改 1 字节/换错公钥 → 拒绝（selftest [5/6] 全 PASS）。

### 3. 防回放（版本严格递增） — PASS

| 端 | 闸门函数 | 关键行 | 调用点（验签之后、回包之前） | 拒绝错误码 |
|---|---|---|---|---|
| Android | `ensure_version_increasing(m, cur_version, cur_code)` | `crates/easyssh-android/src/ota.rs:180-193`；`version_guard()` `:163-174`；`ERR_VERSION` `:122` | `ota.rs:265`（`fetch_and_verify` 内 `manifest.verify(&pk)` 在 `:229`） | `OTA_VERSION|更新包版本不高于当前版本，已拒绝（清单 … / 当前 …）` |
| OHOS | 同名函数 | `crates/easyssh-ohos/src/ota.rs:253-266`；`version_guard()` `:242-248`；`has_update()` `:220-225`；`ERR_VERSION` `:230` | `ota.rs:537`（`verify_manifest()` 在 `:534`） | 同上（逐字一致） |

判定规则（两端同口径）：双方 `versionCode > 0` 时**只用 versionCode 严格大于**；否则退回 `version` 点分语义化比较（`version_parts`/`version_gt`）。`versionCode` 降级但 version 字符串写大 → 仍拒绝（防绕过，见两端单测 `version_guard_rejects_same_or_older_manifest`）。当前版本由 UI 实读传入，Rust 侧不硬编码：Android `MeScreen.kt:1482-1486`（`BuildConfig.VERSION_NAME/VERSION_CODE`）、OHOS `Me.ets:1190-1195`（`bundleManager.getBundleInfoForSelfSync` 读 `versionCode`）→ `otaCheck` `Me.ets:1233`。

UI 兜底仍在：`android/app/src/main/java/cn/easyssh/app/ui/pages/MeScreen.kt:1502-1505`
```
if (info.versionCode <= BuildConfig.VERSION_CODE.toLong()) { notice = up_to_date }  // Rust OTA_VERSION 已前置拦截，此处纯 Kotlin 复核
```

产物级验证（不只是源码存在）：`OTA_VERSION` / `versionIncreasing` / 中文拒绝文案 `更新包版本不高于当前版本` 均出现在**已发货二进制**中——
APK arm64 so `OTA_VERSION@316021`、armeabi so `@263876`；HAP arm64 napi `@401514`、x86_64 napi `@389955`；APK `classes2.dex` 亦含 `OTA_VERSION`/`OTA_PUBKEY`（Kotlin 侧错误分类）。

### 4. 探针清除 — PASS

| 范围 | 文件数 | `easyssh-f38|easyssh-n1` 命中 |
|---|---|---|
| `harmony/entry/src` | 37（含 28 个 `.ets`） | **0** |
| `crates` | 44（`.rs`/`.toml`/`.json`） | **0** |
| `android/app/src` | 39（`.kt`/`.xml`/`.json`） | **0** |
| 产物 APK `*.dex` | 3（25,297,176 B） | **0** |
| 产物 HAP `*.abc`/`*.so`/`*.json` | 6（9,310,347 B） | **0** |

管道有效性对照（排除"没命中是因为根本没扫"）：同管道检索 `hilog` → 176 命中；检索 `easyssh-` 前缀 → 151 命中（`config`/`hostedit`/`hostlist`/`index`/`lock`/`me`/`sftp`/`tools`/`i18n`/`xfer-notify`/`poc`/`h2term` 等既有 tag 均在），说明 `easyssh-f38`/`easyssh-n1` 的 0 命中是"确实不存在"而非"扫不到"。

### 5. 门禁实跑 — PASS

```
$ python tools\lint-harmony-clickable.py
=== G1 硬闸违规 0 处（Text 且 @Builder/bindContentCover，未标 click-ok）===
=== G2 风险清单 101 处（Text 普通场景 + Button；不阻断）===
exit=0

$ python tools\lint-harmony-overlay-order.py
=== G1 overlay-order 违规 0 处（...）===
=== overlay-ok 白名单放行 0 处；扫描 .ets 文件 28 个 / Stack 块 9 个 / 解析错误 0 处 ===
exit=0
```

（同时用 `--list` 复跑一次，输出同 G1=0 / G2=101；供 `build-harmony-guarded.ps1` 解析的正则 `G1 硬闸违规 (\d+) 处`、`G2 风险清单 (\d+) 处`、`G1 overlay-order 违规 (\d+) 处` 与实际输出字符串**均匹配**，解析值 G1=0 / G2=101 / OV=0。）

`tools/build-harmony-guarded.ps1` fail-closed 读逻辑判断（逐条成立）：

| 行 | 逻辑 | 是否 fail-closed |
|---|---|---|
| `:37-45` | 先取 `$LASTEXITCODE`，非 0（崩溃/内部错误）→ `[BLOCKED]` + `exit 1` | ✅ |
| `:48-57` | `$g1/$g2` 初值 **-1**，正则解析不到即保持 -1 → 判定 `-1 < 0` → `[BLOCKED]` + `exit 1`（注释明确"旧实现此时 \$g1=0 会放行"） | ✅ |
| `:67-75` | `$ovViol` 初值 -1，解析不到 `G1 overlay-order 违规 N 处` → 中止（先判解析、后判退出码，两道都拦） | ✅ |
| `:77-84` | `$ovCode -ne 0 -or $ovViol -gt 0` → 中止 | ✅ |
| `:123-127` | `$g1 -gt 0` → 中止（注意：解析完成才执行到此处，故不会把"未解析"漏放） | ✅ |

否定自测（把门禁输出替换成 Traceback 文本走同一段解析逻辑）：`g1 = -1 → BLOCKED (fail-closed)`，未出现"工具坏了当 0 放行"。构建命令 `:134-139` 为 `hvigorw assembleHap --no-daemon`，`$code -ne 0` 时透传退出码——但该命令未指定 `-p buildMode=release`（见 P1-2）。

### 6. `SHA256SUMS.txt` 可复算 — FAIL

先给"值是对的"这一半（逐行重算，路径按仓库实际布局映射）：

| # | 清单内名称 | 实际文件 | 重算结果 |
|---|---|---|---|
| 1 | `android/app-release.apk` | `android/app/build/outputs/apk/release/app-release.apk` (16,424,351) | **True** `2f7254d5…05c8` |
| 2 | `harmony/entry-default-signed.hap` | `harmony/entry/build/default/outputs/default/entry-default-signed.hap` (10,721,842) | **True** `2881b70b…f2c2` |
| 3 | `ota/android/manifest.json` | `dist/ota/android/manifest.json` (7,377) | **True** `36a4adf6…8f74` |
| 4 | `android/jniLibs/arm64-v8a/libeasyssh_android.so` | `android/app/src/main/jniLibs/arm64-v8a/…` (3,413,304) | **True** `8467ce13…a9d7` |
| 5 | `android/jniLibs/armeabi-v7a/libeasyssh_android.so` | `…/armeabi-v7a/…` (2,523,888) | **True** `f5bf90b5…9c24` |
| 6 | `harmony/libs/arm64-v8a/libeasyssh_napi.so` | `harmony/entry/libs/arm64-v8a/…` (3,587,032) | **True** `a0619be2…a614` |
| 7 | `harmony/libs/x86_64/libeasyssh_napi.so` | `harmony/entry/libs/x86_64/…` (4,194,944) | **True** `c2b14db0…e67a` |

不能"可复算"的三条硬证据：
1. **BOM**：`SHA256SUMS.txt` 前 3 字节 `EF BB BF`。`sha256sum -c SHA256SUMS.txt` 对首行报 `no properly formatted checksum lines found`（单独把首行切出来验证同样报此错）。
2. **名称不是真实路径**：原样 `sha256sum -c` 得 `harmony/entry-default-signed.hap: FAILED open or read`、`ota/android/manifest.json: FAILED open or read`、`android/jniLibs/…: FAILED open or read`、`harmony/libs/…: FAILED open or read`（5 条 `No such file or directory`），exit=1。文件内未给路径映射表。
3. **工作副本 ≠ HEAD**：`git diff` 显示 HEAD 只有 3 行且名称为裸文件名（`app-release.apk` / `entry-default-signed.hap` / `manifest.json`，256 B），工作副本是 7 行带前缀（734 B）——即"带 4 行 so 的版本"**尚未入库**，发布记录与磁盘不一致。

版本三处一致（本项内的独立子项，PASS）：`VERSION` = `5.3.9`（raw `EF BB BF` + `5.3.9`）；HAP/APK 内 `versionName` = `5.3.9`、`versionCode` = `5030900`（APK 由 `aapt2 dump badging` 与 `output-metadata.json` 双证；HAP 由包内 `module.json`、`pack.info` 与 `harmony/AppScope/app.json5:versionName/versionCode` 四证）；`dist/ota/android/manifest.json` `version` = `5.3.9` / `versionCode` = `5030900`，其 `sha256` 与 APK 实测摘要**相等**。

---

## 三、新发现问题（P0/P1/P2）

### P0（0 项）
本轮**未发现**单点即可导致数据损坏/密钥泄漏/路徑穿越类阻断缺陷。尤其确认：`keys/ota-ed25519.key`（含私钥种子）与 `keys/*.jks`/`*.credentials.txt` 均被 `.gitignore`（第 54-57、65-66 行）排除且 `git ls-files keys` 为空——私钥未入库。

### P1（4 项）

**P1-1　鸿蒙 OTA 清单未随 5.3.9 更新，叠加新防回放闸门后鸿蒙 OTA 通道对本版失效**
- 证据：`dist/ota/harmony/manifest.json`（mtime 2026-12-10 19:04:26）= `version 5.3.4` / `versionCode 5030400` / `sha256 9638bf09…bb30`（该摘要经实测等于 `dist/ota/harmony/entry-default-signed.hap`，即"清单自洽但是旧包"）；而本轮 HAP 摘要为 `2881b70b…f2c2`。
- 影响：① 5.3.9 客户端拉该清单 → 清单 5.3.4 ≤ 本机 5.3.9 → 被 `ota.rs:537` 的 `ensure_version_increasing` 以 `OTA_VERSION` 拒绝（闸门本身工作正常）；② 5.3.4 客户端拉到 5.3.4 清单 → 同版本 → 同样被拒。结果是鸿蒙 OTA 对 5.3.9 **双向都不推进**。
- 建议：发布前用 `scripts/harmony-ota-publish.ps1 -BaseUrl <真实域名> -KeyFile keys/ota-ed25519.key` 重签 5.3.9 清单，并把该清单纳入 `SHA256SUMS.txt`（目前只纳入了 android 清单）。

**P1-2　发布用 HAP 是 debug 构建、且由"用户目录下的调试证书"签名（不可复现）**
- 证据：HAP 内 `module.json` → `"debug": true`、`"buildMode": "debug"`；`harmony/build-profile.json5` 的 `signingConfigs[0].material` → `keyAlias: "debugKey"`、`certpath/profile/storeFile` 全部指向本机用户目录 `C:\Users\ZhenAn\.ohos\config\default_harmony_aZNHxyDaW4BbeOPF95qvVAR2d7rOPfaDaQvrNvnE3ec=.*`（该文件在本机 `Test-Path` = True，换机/换人即失效）；门禁包装脚本 `tools/build-harmony-guarded.ps1:137` 执行 `hvigorw assembleHap --no-daemon`（默认 debug 模式，无 `-p buildMode=release`）。
- 澄清（防误判 P0）：该 HAP **确有签名**——本地文件头区与中央目录之间存在 **97,002 B** 签名块（`entry-default-unsigned.hap` 的同一位置 GAP = 0），不是"未签名裸 zip"。
- 影响：debug 包带调试属性；调试证书随机器不同 → 他机重构建产出的 HAP 无法覆盖安装在本机签出的 HAP 之上（OTA 覆盖升级会因证书不一致失败）；发布物不可复现。
- 建议：release 口径改为 `-p buildMode=release` + 项目级发布证书（证书/口令走环境变量，不入库），并对 `entry-default-signed.hap` 用官方 `hap-sign-tool verify-app` 留证。

**P1-3　`SHA256SUMS.txt` 无法被标准工具复算（BOM + 名称非真实路径 + 未入库）**
- 见第 6 项三条硬证据。摘要值本身 7/7 正确，但"可复算"要求第三方拿到仓库即可 `sha256sum -c` 通过，当前不成立。
- 建议：以 UTF-8 **无 BOM** 重写；名称写成真实相对路径（`android/app/build/outputs/apk/release/app-release.apk`、`harmony/entry/build/default/outputs/default/entry-default-signed.hap`、`dist/ota/android/manifest.json`、`harmony/entry/libs/...`），并与发布物一起提交。

**P1-4　android OTA 清单的 `apkUrl` 仍是占位域名 `ota.example.com`，且已进入签名与被 SUMS 登记的对外产物**
- 证据：`dist/ota/android/manifest.json` → `"apkUrl": "https://ota.example.com/ota/android/app-release.apk"`；来源为 `scripts/android-ota-publish.ps1:71` 的默认值 `[string]$BaseUrl = 'https://ota.example.com/ota/android/'`（生成时未传 `-BaseUrl`）。
- 影响：该清单是**已签名**的（新公钥验签通过），一旦按原样发布，客户端 `ota_check` 通过后 `ota_download` 会去 `ota.example.com` 拉 APK → 必然失败（把"升级可用"变成"升级报错"）；同时该签名无法事后"就地改域名"，改域名必须重签并换摘要。
- 附带：该清单 `notes`（3,597 字符）正文含"**草稿待定稿**"字样，属对外文案未定稿。

### P2（4 项）

**P2-1　`VERSION` 文件带 UTF-8 BOM**
- raw = `EF BB BF 35 2E 33 2E 39`（`\xef\xbb\xbf5.3.9`）。PowerShell `Get-Content` 能容忍，但 bash `$(cat VERSION) == "5.3.9"` 之类的严格比较会失败（首字符为 U+FEFF）。与工作区规范"生成的 `.txt` 用 UTF-8 无 BOM"同源，一并整改。

**P2-2　APK 只有 v2 签名，无 v3/v3.1**
- `apksigner verify`：v2 = true，v1/v3/v3.1/v4 = false。minSdk 26 下 v1 缺失无碍安装；但缺 v3 意味着后续若需"签名密钥轮换"（rotation lineage）无路径，届时只能要求用户手动重装。建议 release 显式开启 v3。

**P2-3　`SHA256SUMS.txt` 第 6/7 行记录的是"未 strip"的 `entry/libs` 副本，且路径名与实际不符**
- 清单名 `harmony/libs/arm64-v8a/…`，真实路径是 `harmony/entry/libs/arm64-v8a/…`（`harmony/libs` 不存在）。
- 值 `a0619be2…`/`c2b14db0…` 对应 3,587,032 / 4,194,944 B 的**未 strip** 副本；HAP 内实际是 strip 后 3,586,792 / 4,194,704 B（摘要 `30670bd5…`/`99369de3…`）。虽可解释为"构建输入摘要"，但对外清单若被理解为"发行字节摘要"会误判。建议改名（如 `harmony/entry/libs/...`）+ 增加一行记录 HAP 内 strip 后实体的摘要，或在注释里写明"未 strip 构建输入"。

**P2-4　可点性门禁的 G1 覆盖面窄于 AGENTS.md 的表述，仍有 6 处普通 `Text.onClick` 只是 G2**
- `lint-harmony-clickable.py` 输出中 `[G2-Text]` 共 6 处：`pages/terminal/FindBar.ets:51/61/71`、`terminal/InputBar.ets:30`、`terminal/QuickChips.ets:49/84`。G1 规则是"**Text.onClick 且位于 @Builder / bindContentCover**"，普通场景的 `Text.onClick` 一律归 G2 不阻断。
- 而 `AGENTS.md:155` 写的是"`tools/lint-harmony-clickable.py` 只能保证'不是 Text.onClick'"——实际它保证的只是"不是 @Builder/弹层内的 Text.onClick"。F-19/F-31/F-38 三次事故正是 Text.onClick 不触发，故此处存在"规范表述 > 门禁实际"的落差，容易被误当作已全覆盖。建议：要么把 `terminal/` 下 6 处一并改 `Row{Text}`，要么把 AGENTS 表述改为"仅覆盖 @Builder/弹层内"。

---

## 四、未覆盖项（本轮未验证，不得视为通过）

1. **真机安装/升级验证**：未占用 CH-A/CH-B，未验证"5.3.8 → 5.3.9 覆盖安装"、APK/HAP 在真机上的实际可装性与 OTA 端到端；本轮全部为静态 + 字节级证据。
2. **未跑构建/单测**：未执行 `cargo test`、`gradlew`、`hvigorw`（只读评审，避免覆盖 07:30/07:40 产物）。文中引用的两端单测（`version_guard_*`）仅按源码断言内容判断，未实际运行。
3. **HAP 签名链信任性**：仅按"签名块存在 + build-profile 材质指向本机 debugKey + 包内 `Debug` 字样"判定为调试证书签名，**未**用官方 `hap-sign-tool verify-app` 做信任链校验。
4. **鸿蒙 OTA 端到端**：未验证 `ota_download` → 安装链路（需真实服务器 + 真机）。
5. **`dist/ota/harmony/manifest.json` 是否仍被当作现行发布清单**：本轮只读代码与产物，未读 `DELIVERY.md`/`docs/`其余文档/需求池（受"只读代码+产物+门禁+AGENTS"约束），故 P1-1 的"是否声明开通"留待 lead 按发布口径裁定；若本版并不宣称鸿蒙 OTA 可用，P1-1 可降为 P2。
6. **APK 与设备已装版本签名一致性**（同证书覆盖安装）未验证。

---

## 五、实际读过的文件清单（只读）

源/规范：
1. `EasySSH/AGENTS.md`（全文 189 行）
2. `crates/easyssh-android/src/ota.rs`（L115-299 精读 + 全文关键行 grep）
3. `crates/easyssh-android/src/ota_canon.rs`（L1-39、L40-109、L125-184）
4. `crates/easyssh-ohos/src/ota.rs`（L190-279、L477-576 精读 + 全文关键行 grep）
5. `android/app/src/main/java/cn/easyssh/app/ui/pages/MeScreen.kt`（L1470-1589 精读 + 关键行 grep）
6. `android/app/build.gradle.kts`（L10-41 + 关键行 grep）
7. `tools/build-harmony-guarded.ps1`（全文 146 行）
8. `harmony/build-profile.json5`（头部 30 行）
9. `harmony/entry/build-profile.json5`（头部 40 行）
10. `harmony/AppScope/app.json5`（version/bundleName 行）
11. `.gitignore`（key/keystore 相关行）
12. `keys/ota-ed25519.key`（仅结构 + 派生比对，**未打印任何私钥字节**）
13. `scripts/ota-embedded-pubkey-selftest.ps1`（L1-60）
14. `scripts/android-ota-publish.ps1`（仅 grep `ota.example.com`/`apkUrl`/`BaseUrl`）
15. `VERSION`（raw bytes）

产物（字节级）：
16. `android/app/build/outputs/apk/release/app-release.apk`（zip 成员表、so 字节、dex 扫描、aapt2 badging、apksigner）
17. `harmony/entry/build/default/outputs/default/entry-default-signed.hap`（成员表、so 字节、abc/so 扫描、EOCD 算术、签名块 GAP、module.json/pack.info）
18. `harmony/entry/build/default/outputs/default/entry-default-unsigned.hap`（对照 GAP=0）
19. `android/app/src/main/jniLibs/{arm64-v8a,armeabi-v7a,x86_64}/libeasyssh_android.so`
20. `harmony/entry/libs/{arm64-v8a,x86_64}/libeasyssh_napi.so`
21. `harmony/entry/build/default/intermediates/stripped_native_libs/default/{arm64-v8a,x86_64}/libeasyssh_napi.so`（仅文件清单）
22. `dist/ota/android/manifest.json`（全文 JSON + Ed25519 验签复算）
23. `dist/ota/harmony/manifest.json`（version/versionCode/url/sha256/releaseDate）
24. `dist/ota/harmony/entry-default-signed.hap`（摘要与 EOCD 结构对照）
25. `android/app/build/outputs/apk/release/output-metadata.json`
26. `SHA256SUMS.txt`（全文 + raw bytes + `git show HEAD:SHA256SUMS.txt` 对比）

执行过的门禁/工具：
27. `python tools/lint-harmony-clickable.py`（含 `--list`）
28. `python tools/lint-harmony-overlay-order.py`
29. `powershell -File scripts/ota-embedded-pubkey-selftest.ps1`
30. `sha256sum -c SHA256SUMS.txt`（coreutils）与逐行 Python 重算
31. `aapt2 dump badging` / `apksigner verify --print-certs`（build-tools 34.0.0）
32. `git log/status/diff`、`Get-ChildItem` 时间线

> 未读：任何交付回报/子代理自述/`coord/` 目录/`review-*.md`/`DELIVERY.md`/其他 docs 正文（按禁读约束）。

---

## 六、复现命令附录

```powershell
cd B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH

# 1) mtime 链
Get-Item android\app\build\outputs\apk\release\app-release.apk,`
         harmony\entry\build\default\outputs\default\entry-default-signed.hap | Select-Object Length,LastWriteTime
Get-ChildItem android\app\src -Recurse -File | Sort-Object LastWriteTime -Desc | Select-Object -First 3
Get-ChildItem harmony -Recurse -File | ? { $_.FullName -notmatch '\\build\\|\\\.hvigor\\' } | Sort-Object LastWriteTime -Desc | Select-Object -First 3

# 2) 换钥：四份 so 检索新旧公钥（python zipfile 读 APK/HAP 内 so，count 字节串）

# 3) 双端闸门
Select-String crates\easyssh-android\src\ota.rs,crates\easyssh-ohos\src\ota.rs -Pattern 'ensure_version_increasing|ERR_VERSION'
Select-String android\app\src\main\java\cn\easyssh\app\ui\pages\MeScreen.kt -Pattern 'VERSION_CODE'

# 4) 探针
$f = Get-ChildItem harmony\entry\src,crates,android\app\src -Recurse -File -Include *.ets,*.kt,*.rs |
     ? { $_.FullName -notmatch '\\build\\|\\target\\' }; $f | Select-String 'easyssh-f38|easyssh-n1'   # 0 命中

# 5) 门禁
python tools\lint-harmony-clickable.py ; python tools\lint-harmony-overlay-order.py

# 6) SUMS
sha256sum -c SHA256SUMS.txt          # 现状：失败（BOM + 路径）
Get-Content VERSION -AsByteStream | Select-Object -First 3     # EF BB BF
```

---

**结论一句话**：产物与代码同源、密钥轮换端到端闭环、双端防回放闸门真实编入发货二进制、探针清零、两道 G1 门禁实跑为 0 —— 这五项可放行；`SHA256SUMS.txt` 的"可复算"不成立（P1-3），另有鸿蒙 OTA 清单滞后（P1-1）、HAP debug/调试证书（P1-2）、android 清单占位域名（P1-4）三项须在正式发布前处置。
