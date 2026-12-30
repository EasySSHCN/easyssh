# EasySSH Android 5.4.0 正式签名 Release 构建报告（2026-12-20）

- 角色：android-build 子代理（EasySSH Android 收口构建）
- 工作目录：`B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH`
- 执行时间：2026-12-20 07:33:28 ～ 07:59:07（Asia/Shanghai）
- 范围：Rust release 原生构建 + UniFFI 绑定重生 + Gradle `assembleRelease` + 产物复制到 `dist\release` + 签名/元数据/so 验证。
- 未做：发布、上传、连真机/模拟器、改业务源码、`git add/commit`、清理/删除产物。
- 并发确认：07:33:28 开工前检查无可运行中的 `cargo/rustc/java/gradle/hvigor` 进程（`NO_BUILD_EXECUTABLES_RUNNING`），匹配 EasySSH 构建进程列表为空。构建期间另有 Jmail 的 Gradle/Kotlin 进程（见第 7 节），与 EasySSH 无关。

---

## 1. 命令与退出码

| # | 工作目录 | 命令 | 退出码 | 结果 |
|---|---|---|---|---|
| 1 | `EasySSH` | `powershell -NoProfile -ExecutionPolicy Bypass -File android\build-rust.ps1` | `0` | release 三 ABI so + UniFFI Kotlin 绑定生成/集成成功 |
| 2 | `EasySSH\android` | `.\gradlew.bat :app:assembleRelease --no-daemon`（同一进程内先注入四个签名环境变量） | `0` | `BUILD SUCCESSFUL in 7m 31s`（50 tasks: 28 executed, 1 from cache, 21 up-to-date） |

临时日志（未删除）：
- `C:\Users\ZhenAn\AppData\Local\Temp\easyssh-android-rust-release-20261220.log`
- `C:\Users\ZhenAn\AppData\Local\Temp\easyssh-android-gradle-assembleRelease-20261220.log`

### 1.1 命令 1 输出末 60 行

```text
   --> src\ssh.rs:560:29
    |
560 | ...                   closed_sent = true;
    |                       ^^^^^^^^^^^^^^^^^^
    |
    = help: maybe it is overwritten before being read?

warning: constant `CONNECT_TIMEOUT` is never used
  --> src\ssh.rs:28:7
   |
28 | const CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
   |       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^

warning: constant `SFTP_PART_SUFFIX` is never used
  --> src\ssh.rs:52:7
   |
52 | const SFTP_PART_SUFFIX: &str = ".part";
   |       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^

warning: constant `SFTP_PROGRESS_STEP` is never used
  --> src\ssh.rs:54:7
   |
54 | const SFTP_PROGRESS_STEP: u64 = 512 * 1024;
   |       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^

warning: constant `TRANSFER_CANCELED` is never used
  --> src\ssh.rs:56:7
   |
56 | const TRANSFER_CANCELED: &str = "TRANSFER_CANCELED";
   |       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^

warning: associated function `remote_size` is never used
   --> src\ssh.rs:806:14
    |
639 | impl SshSession {
    | --------------- associated function in this implementation
...
806 |     async fn remote_size(sftp: &SftpSession, path: &str) -> Option<u64> {
    |              ^^^^^^^^^^^

warning: `easyssh-android` (lib) generated 12 warnings (run `cargo fix --lib -p easyssh-android` to apply 2 suggestions
)
    Finished `release` profile [optimized] target(s) in 4m 51s
== [3/4] uniffi-bindgen generate Kotlin ==
    Finished `dev` profile [unoptimized + debuginfo] target(s) in 1.86s
     Running `target\debug\uniffi-bindgen.exe generate --library B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\crates\easyssh-android\target\release\easyssh_android.dll --language kotlin --out-dir bindings\android`
Warning: Unable to auto-format easyssh_android.kt using ktlint: Error { kind: NotFound, message: "program not found" }
== [4/4] 集成：so → jniLibs，Kotlin → app src java ==
  copied arm64-v8a/libeasyssh_android.so
  copied armeabi-v7a/libeasyssh_android.so
  copied x86_64/libeasyssh_android.so
  copied kotlin bindings → app\src\main\java\uniffi\
== build-rust.ps1 done ==
== [3.5/4] llvm-strip 剥离 so 符号 ==
   libeasyssh_android.so: 3.3MB -> 3.3MB
   libeasyssh_android.so: 2.4MB -> 2.4MB
   libeasyssh_android.so: 3.9MB -> 3.9MB
```

### 1.2 命令 2 签名环境注入（只输出 bool，不含任何值）

```text
ENV_EASYSSH_KEYSTORE_PATH_SET=True
ENV_EASYSSH_KEYSTORE_PASSWORD_SET=True
ENV_EASYSSH_KEY_ALIAS_SET=True
ENV_EASYSSH_KEY_PASSWORD_SET=True
```

注入方式：从 `P:\EasySSH-keys\easyssh-release.credentials.txt` 仅匹配导入 `EASYSSH_KEYSTORE_PASSWORD`、`EASYSSH_KEY_ALIAS`、`EASYSSH_KEY_PASSWORD` 三行；不导入文件中的 `EASYSSH_KEYSTORE_PATH` 行；随后在脚本内显式设 `EASYSSH_KEYSTORE_PATH='P:\EasySSH-keys\easyssh-release.jks'`，并校验文件存在后才启动 Gradle。

### 1.3 命令 2 输出末 60 行

```text
> Task :app:packageReleaseResources
> Task :app:parseReleaseLocalResources FROM-CACHE
> Task :app:createReleaseCompatibleScreenManifests
> Task :app:extractDeepLinksRelease UP-TO-DATE
> Task :app:mergeReleaseResources
> Task :app:processReleaseMainManifest
> Task :app:processReleaseManifest
> Task :app:javaPreCompileRelease UP-TO-DATE
> Task :app:extractProguardFiles UP-TO-DATE
> Task :app:mergeReleaseJniLibFolders
> Task :app:processReleaseManifestForPackage
> Task :app:mergeReleaseNativeLibs

> Task :app:stripReleaseDebugSymbols
Unable to strip the following libraries, packaging them as they are: libeasyssh_android.so.

> Task :app:checkReleaseDuplicateClasses UP-TO-DATE
> Task :app:desugarReleaseFileDependencies UP-TO-DATE
> Task :app:mergeReleaseStartupProfile UP-TO-DATE
> Task :app:extractReleaseNativeSymbolTables
> Task :app:mergeExtDexRelease UP-TO-DATE
> Task :app:mergeReleaseNativeDebugMetadata NO-SOURCE
> Task :app:mergeReleaseArtProfile UP-TO-DATE
> Task :app:mergeReleaseShaders UP-TO-DATE
> Task :app:compileReleaseShaders NO-SOURCE
> Task :app:generateReleaseAssets UP-TO-DATE
> Task :app:mergeReleaseAssets UP-TO-DATE
> Task :app:compressReleaseAssets UP-TO-DATE
> Task :app:extractReleaseVersionControlInfo UP-TO-DATE
> Task :app:collectReleaseDependencies UP-TO-DATE
> Task :app:sdkReleaseDependencyData UP-TO-DATE
> Task :app:validateSigningRelease UP-TO-DATE
> Task :app:writeReleaseAppMetadata UP-TO-DATE
> Task :app:writeReleaseSigningConfigVersions UP-TO-DATE
> Task :app:processReleaseResources
> Task :app:optimizeReleaseResources
> Task :app:compileReleaseKotlin
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/bridge/OtaInstaller.kt:67:92 'field versionCode: Int' is deprecated. Deprecated in Java.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/ui/EasySSHNav.kt:124:39 'val Icons.Filled.List: ImageVector' is deprecated. Use the AutoMirrored version at Icons.AutoMirrored.Filled.List.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/ui/pages/TerminalScreen.kt:203:42 'val Icons.Filled.KeyboardArrowLeft: ImageVector' is deprecated. Use the AutoMirrored version at Icons.AutoMirrored.Filled.KeyboardArrowLeft.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/ui/pages/TerminalScreen.kt:505:39 'val Icons.Filled.KeyboardArrowLeft: ImageVector' is deprecated. Use the AutoMirrored version at Icons.AutoMirrored.Filled.KeyboardArrowLeft.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/ui/pages/TerminalScreen.kt:508:39 'val Icons.Filled.KeyboardArrowRight: ImageVector' is deprecated. Use the AutoMirrored version at Icons.AutoMirrored.Filled.KeyboardArrowRight.

> Task :app:compileReleaseJavaWithJavac
> Task :app:generateReleaseLintVitalReportModel
> Task :app:lintVitalAnalyzeRelease
> Task :app:dexBuilderRelease
> Task :app:mergeReleaseGlobalSynthetics UP-TO-DATE
> Task :app:processReleaseJavaRes
> Task :app:mergeReleaseJavaResource
> Task :app:mergeDexRelease
> Task :app:compileReleaseArtProfile
> Task :app:packageRelease
> Task :app:createReleaseApkListingFileRedirect
> Task :app:lintVitalReportRelease
> Task :app:lintVitalRelease
> Task :app:assembleRelease

BUILD SUCCESSFUL in 7m 31s
50 actionable tasks: 28 executed, 1 from cache, 21 up-to-date
```

---

## 2. 产物与复制结果

| 项 | 值 |
|---|---|
| Gradle 原始产物 | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android\app\build\outputs\apk\release\app-release.apk` |
| dist 目标产物 | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\dist\release\EasySSH-android-5.4.0.apk` |
| 字节数 | `16,532,779` |
| mtime（复制保留） | `2026-12-20 07:57:36`（Asia/Shanghai） |
| SHA-256 | `5D5ECD90243B730AED975AB2B2298BD8CF8EB4A0EBE4BC6A2D5581652A846002` |
| 复制结果 | 目标原先不存在；仅复制，未删除任何文件。目标与源大小、mtime、SHA-256 一致 |

旧件保留：`EasySSH-android-5.3.10.apk`（16,424,347 B，2026-12-13 00:52:10）等 `dist\release` 原文件均未动。未复制/修改 `manifest*.json` 或 `SHA256SUMS.txt`，未上传/发布。

---

## 3. apksigner 签名验证原文

命令（在 `EasySSH` 目录执行）：

```powershell
& 'B:\dev\android-sdk\build-tools\36.0.0\apksigner.bat' verify --verbose --print-certs 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\dist\release\EasySSH-android-5.4.0.apk'
```

退出码：`0`。输出：

```text
Verifies
Verified using v1 scheme (JAR signing): false
Verified using v2 scheme (APK Signature Scheme v2): true
Verified using v3 scheme (APK Signature Scheme v3): false
Verified using v3.1 scheme (APK Signature Scheme v3.1): false
Verified using v4 scheme (APK Signature Scheme v4): false
Verified for SourceStamp: false
Number of signers: 1
Signer #1 certificate DN: CN=EasySSH, OU=Mobile, O=EasySSH, L=CN, ST=CN, C=CN
Signer #1 certificate SHA-256 digest: 6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475
Signer #1 certificate SHA-1 digest: cceaa01125dbaa1e0dae47775283ded07d541dd0
Signer #1 certificate MD5 digest: 89a8bf5a051906f76f007685e1a2a91f
Signer #1 key algorithm: RSA
Signer #1 key size (bits): 2048
Signer #1 public key SHA-256 digest: 871397225107132b11271cf479eb230889d31d1e8e07a85c2d4ca55aacbd73b7
Signer #1 public key SHA-1 digest: b2d469160e00a5b114a65eed88b439e4066ff772
Signer #1 public key MD5 digest: 26021206b94dfce4c9789db9b1fe0cf1
```

- 结论：**签名有效**（APK Signature Scheme v2）。
- 证书 SHA-256：`6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475`，与期望值完全一致。
- 以上为 `apksigner` 结果，未输出任何口令/凭据值。

---

## 4. aapt2 元数据

命令：

```powershell
& 'B:\dev\android-sdk\build-tools\36.0.0\aapt2.exe' dump badging 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\dist\release\EasySSH-android-5.4.0.apk'
```

退出码：`0`。关键行：

```text
package: name='cn.easyssh.app' versionCode='5040000' versionName='5.4.0' platformBuildVersionName='14' platformBuildVersionCode='34' compileSdkVersion='34' compileSdkVersionCodename='14'
...
launchable-activity: name='cn.easyssh.app.MainActivity'  label='' icon=''
...
native-code: 'arm64-v8a' 'armeabi-v7a'
```

核对：
- package：`cn.easyssh.app` ✅
- versionName：`5.4.0` ✅
- versionCode：`5040000` ✅
- native-code：`arm64-v8a`、`armeabi-v7a` ✅

---

## 5. 本次 release 原生库与绑定

### 5.1 绑定（07:50:53 重生）

| 路径 | 字节数 | mtime |
|---|---:|---|
| `crates\easyssh-android\bindings\android\uniffi\easyssh_android\easyssh_android.kt` | 124,781 | 2026-12-20 07:50:53.5009661 +08:00 |
| `android\app\src\main\java\uniffi\easyssh_android\easyssh_android.kt` | 124,781 | 2026-12-20 07:50:53.5009661 +08:00 |

### 5.2 三 ABI release so（07:50:55 生成，已由 build-rust.ps1 strip）

| ABI | 路径 | 字节数 | mtime | SHA-256 |
|---|---|---:|---|---|
| arm64-v8a | `android\app\src\main\jniLibs\arm64-v8a\libeasyssh_android.so` | 3,466,600 | 2026-12-20 07:50:55.7399692 +08:00 | `C4D21A53DF4FF019B80129D4D509CE928A7F3CB34D6FFA6227EE083F6D33E70E` |
| armeabi-v7a | `android\app\src\main\jniLibs\armeabi-v7a\libeasyssh_android.so` | 2,563,200 | 2026-12-20 07:50:55.8759673 +08:00 | `12DE92CF4B35748B823C27BDB7FD673E7224CB394C83F0B558A68928B7BCCF19` |
| x86_64 | `android\app\src\main\jniLibs\x86_64\libeasyssh_android.so` | 4,086,488 | 2026-12-20 07:50:55.9729669 +08:00 | `6B10DDFA8D302AD0B74B145DFCF74FEB8DF3AA91BFBFCD2577E275C6F3C7BA8A` |

说明：release 按 `abiFilters` 只打包 arm64-v8a / armeabi-v7a；x86_64 so 已生成但未进 release APK（符合构建配置）。

### 5.3 APK 内原生库核对（解压字节与当前 jniLibs 比对）

```text
lib/arm64-v8a/libeasyssh_android.so   | uncompressed=3466600 | sha256=C4D21A53DF4FF019B80129D4D509CE928A7F3CB34D6FFA6227EE083F6D33E70E
lib/armeabi-v7a/libeasyssh_android.so | uncompressed=2563200 | sha256=12DE92CF4B35748B823C27BDB7FD673E7224CB394C83F0B558A68928B7BCCF19
```

- APK 内两个 ABI 的 `libeasyssh_android.so` 解压后字节数/SHA-256 与本次 07:50:55 生成的 release so **逐项一致**，确认进包的是本次 release 原生库（不是 12-19 debug 的 13.6MB/8.1MB 版本，也不是旧 5.3.10 包内库）。
- APK 内其他 `.so`：`libandroidx.graphics.path.so`、`libdatastore_shared_counter.so`、`libjnidispatch.so`（两 ABI），均为依赖库。
- APK 内条目 ZIP 时间显示为 `1981-01-01T01:01:02`（可复现打包时间戳规范化），因此以解压字节的 SHA-256 与本次库哈希一致作为“本次 release so”判据；APK mtime（07:57:36）晚于绑定与 so 生成时间（07:50:53/07:50:55）。

---

## 6. 编译结论与警告

- **正式签名 Release 构建成功，无编译错误。**
- 非阻塞警告：
  - Rust：`easyssh-android (lib) generated 12 warnings`（未使用常量/函数等）。
  - UniFFI：`ktlint` 未找到，跳过自动格式化（绑定仍正常生成并被编译）。
  - Gradle：`compileReleaseKotlin` 5 条 deprecation 警告（见日志）；`stripReleaseDebugSymbols` 提示 `libeasyssh_android.so` 无法再剥离，按原样打包（脚本已先执行 llvm-strip）。
- 未改任何业务源码、构建脚本、清单文件。

---

## 7. 改动清单 / 进程状态

### 7.1 本代理产生/修改

- `dist\release\EasySSH-android-5.4.0.apk`（新建，只复制）
- `android\app\src\main\java\uniffi\easyssh_android\easyssh_android.kt`（构建脚本重生，M）
- `crates\easyssh-android\bindings\android\uniffi\easyssh_android\easyssh_android.kt`（构建脚本重生，M）
- `crates\easyssh-android\Cargo.lock`（cargo release 构建期间可能更新；构建前工作区已为 M 状态，本代理未手工编辑）
- `android\app\src\main\jniLibs\**\libeasyssh_android.so`（release 产物，被 .gitignore 忽略）
- `android\app\build\**`（Gradle 中间产物与 `app-release.apk`，被 .gitignore 忽略）
- `docs\ota-android-release-build-20261219.md`（本报告，未跟踪）
- 未执行 `git add` / `git commit` / `git clean`；未删除任何旧产物或目录。

### 7.2 工作区其他修改（非本代理，工作区原有/并发改动）

收工时 `git status --short` 仍显示大量既有修改与未跟踪文件（含 `VERSION`、`android/app/build.gradle.kts`、`MainActivity.kt`、`OtaInstaller.kt`、`SshBridge.kt`、`DataStoreSettings.kt`、`EasySSHNav.kt`、`MeScreen.kt`、各语言 `strings.xml`、`crates/easyssh-android/src/*`、`crates/easyssh-ohos/src/ota.rs`、harmony 相关文件、scripts/site-server 文件及 docs/coord 新文件等），均非本代理修改。完整 `git status --short`：

```text
 M README.md
 M VERSION
 M android/app/build.gradle.kts
 M android/app/src/main/java/cn/easyssh/app/MainActivity.kt
 M android/app/src/main/java/cn/easyssh/app/bridge/OtaInstaller.kt
 M android/app/src/main/java/cn/easyssh/app/bridge/SshBridge.kt
 M android/app/src/main/java/cn/easyssh/app/ui/DataStoreSettings.kt
 M android/app/src/main/java/cn/easyssh/app/ui/EasySSHNav.kt
 M android/app/src/main/java/cn/easyssh/app/ui/pages/MeScreen.kt
 M android/app/src/main/java/uniffi/easyssh_android/easyssh_android.kt
 M android/app/src/main/res/values-en/strings.xml
 M android/app/src/main/res/values-ko/strings.xml
 M android/app/src/main/res/values-zh-rTW/strings.xml
 M android/app/src/main/res/values/strings.xml
 M crates/easyssh-android/Cargo.lock
 M crates/easyssh-android/bindings/android/uniffi/easyssh_android/easyssh_android.kt
 M crates/easyssh-android/src/lib.rs
 M crates/easyssh-android/src/ota.rs
 M crates/easyssh-android/src/ota_canon.rs
 M crates/easyssh-ohos/src/ota.rs
 M harmony/AppScope/app.json5
 M harmony/entry/src/main/ets/common/i18n.ets
 M harmony/entry/src/main/ets/common/i18n.pseudo.ets
 M harmony/entry/src/main/ets/easyssh-napi.d.ts
 M harmony/entry/src/main/ets/pages/Me.ets
 M scripts/harmony-ota-publish.ps1
 M scripts/notify-email.ps1
 M scripts/release-check.ps1
 M site-server/DEPLOY-SECURITY.md
 M site-server/seo-bak-20261128/assets/data/site-updates.json.bak-20261128
 M site-server/site/ab-admin-events.js
 M site-server/site/admin.html
 M site-server/site/api/feedback/ab_events.php
 M site-server/site/assets/data/site-updates.json
 M site-server/site/assets/js/site.js
 M "site-server/\345\256\230\347\275\221\346\233\264\346\226\260\345\216\206\345\217\262\350\256\260\345\275\225.md"
 M "site-server/\345\256\230\347\275\221\346\233\264\346\226\260\345\216\206\345\217\262\350\256\260\345\275\225.md.bak-20261128"
 M src-tauri/Cargo.toml
 M src-tauri/tauri.conf.json
 M "\347\275\221\347\253\231\347\253\257/current/\344\272\247\347\211\251/admin.html"
 M "\347\275\221\347\253\231\347\253\257/current/\344\272\247\347\211\251/assets/data/site-updates.json"
 M "\347\275\221\347\253\231\347\253\257/current/\344\272\247\347\211\251/assets/js/site.js"
?? android/app/src/main/java/cn/easyssh/app/ui/ota/
?? coord/
?? docs/it-v535b/ch-d-baseline-plan.md
?? docs/it-v535b/harmony-ota-disabled-20261213.md
?? docs/ota-android-build-20261219.md
?? docs/ota-harmony-ui-20261219.md
?? docs/ota-m0-android-baseline-20261219.md
?? docs/ota-m0-manifest-harmony-baseline-20261219.md
?? docs/ota-mobile-publish-20261219.md
?? docs/ota-review-1-20261219.md
?? "docs/\350\275\257\344\273\266\347\253\257\344\270\212\346\212\245\344\270\232\345\212\241\351\200\273\350\276\221-20261214.md"
?? harmony/entry/libs/arm64-v8a/libeasyssh_napi.so.bak-prescrub-20261214
?? harmony/entry/libs/x86_64/libeasyssh_napi.so.bak-prescrub-20261214
?? scripts/lib/
?? scripts/mobile-ota-publish.ps1
?? scripts/mobile-ota-verify-live.ps1
?? scripts/pool-sync-releaseversion-20261214.ps1
?? scripts/release-check.ps1.bak-20261215
?? site-server/site/.backup-icp-20261215/
?? site-server/site/admin-icp.html
?? site-server/site/api/icp/
?? site-server/site/assets/data/site-config.json
```

### 7.3 残留构建进程 / 是否仍在运行

- **本代理 EasySSH 构建：无残留、未在运行。** 两条命令均已退出，后台工具任务 `pwsh-d0b6f292c44d48c5` 已 `completed` / exit 0；未启动新的后台作业。
- 收工检查（07:59:07）仍有 2 个 `java.exe`，均与 **Jmail** 并发任务有关，而非 EasySSH：
  - PID 22316：Gradle 9.9.2 `GradleDaemon`（07:41:34 启动）
  - PID 19308：`KotlinCompileDaemon`（07:47:23 启动），命令行标记 `kotlin-compiler-in-jmailandroid-...`
- 按 EasySSH 路径/命令匹配的 cargo/gradle/hvigor 进程列表为空；本代理未终止任何其他项目进程。本代理 Gradle 使用 `--no-daemon`。
- 本代理当前无任务在跑。

## 8. 后续待修项 / 风险

1. 无编译或签名阻塞项；本报告未涉及发布/上传，`manifest*.json`/`SHA256SUMS.txt` 未更新（留给主会话发布环节）。
2. 发布环节需按项目规则另行生成 OTA 清单/校验文件并做线上回读；本报告中的 APK SHA-256 为本次构建当次产物哈希，不应当作跨构建固定基准。
3. 现有非阻塞警告（Rust 12 条、Kotlin 5 条 deprecated、ktlint 缺失）留作后续清理，不阻塞本次 Release 产物。
4. `Cargo.lock` 及工作区既有大量修改需由主会话统一核对后显式选路径提交，本代理未做任何暂存/提交。
