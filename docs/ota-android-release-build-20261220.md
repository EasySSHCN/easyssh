# EasySSH Android 5.4.1 (5040100) 正式签名 Release 构建报告（2026-12-20）

- 角色：android-build 子代理（EasySSH Android 收口构建）
- 工作目录：`B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH`
- 执行时间：2026-12-20 07:59:59 ～ 08:03:03（Asia/Shanghai）
- 用途：OTA beta 目标包（5.4.1 / 5040100）
- 范围：release Rust 三 ABI so + UniFFI 绑定、安全注入签名环境、Gradle `assembleRelease --no-daemon`、复制到 `dist\release`、apksigner/aapt2/so 核对。
- 未做：发布、上传、连真机/模拟器、改业务源码、`git add/commit`、清理/删除产物。
- 并发确认：07:59:59 开工前按 EasySSH 路径匹配无 `cargo/gradle/gradlew/hvigor/build-rust/assembleRelease/assembleDebug` 进程；只有两个 Jmail 相关 Java 进程（见第 7 节）。

---

## 1. 命令与退出码

| # | 工作目录 | 命令 | 退出码 | 结果 |
|---|---|---|---|---|
| 1 | `EasySSH` | `powershell -NoProfile -ExecutionPolicy Bypass -File android\build-rust.ps1` | `0` | release 三 ABI so + UniFFI Kotlin 绑定生成/集成成功 |
| 2 | `EasySSH\android` | `.\gradlew.bat :app:assembleRelease --no-daemon` | `0` | `BUILD SUCCESSFUL in 2m 32s`（50 tasks: 18 executed, 32 up-to-date） |

临时日志（未删除）：
- `C:\Users\ZhenAn\AppData\Local\Temp\easyssh-android-rust-release-541-20261220.log`
- `C:\Users\ZhenAn\AppData\Local\Temp\easyssh-android-gradle-assembleRelease-541-20261220.log`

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
   |       ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^

warning: constant `SFTP_PART_SUFFIX` is never used
  --> src\ssh.rs:52:7
   |
52 | const SFTP_PART_SUFFIX: &str = ".part";
   |       ^^^^^^^^^^^^^^^^

warning: constant `SFTP_PROGRESS_STEP` is never used
  --> src\ssh.rs:54:7
   |
54 | const SFTP_PROGRESS_STEP: u64 = 512 * 1024;
   |       ^^^^^^^^^^^^^^^^^^

warning: constant `TRANSFER_CANCELED` is never used
  --> src\ssh.rs:56:7
   |
56 | const TRANSFER_CANCELED: &str = "TRANSFER_CANCELED";
   |       ^^^^^^^^^^^^^^^^^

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
    Finished `release` profile [optimized] target(s) in 0.84s
== [3/4] uniffi-bindgen generate Kotlin ==
    Finished `dev` profile [unoptimized + debuginfo] target(s) in 0.83s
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

### 1.2 命令 2 签名环境注入（只输出 bool）

```text
ENV_EASYSSH_KEYSTORE_PATH_SET=True
ENV_EASYSSH_KEYSTORE_PASSWORD_SET=True
ENV_EASYSSH_KEY_ALIAS_SET=True
ENV_EASYSSH_KEY_PASSWORD_SET=True
```

注入方式：从 `P:\EasySSH-keys\easyssh-release.credentials.txt` 仅导入 `EASYSSH_KEYSTORE_PASSWORD`、`EASYSSH_KEY_ALIAS`、`EASYSSH_KEY_PASSWORD` 三行；不导入文件中的 `EASYSSH_KEYSTORE_PATH` 行；随后显式设 `EASYSSH_KEYSTORE_PATH='P:\EasySSH-keys\easyssh-release.jks'`，检查文件存在后才运行 Gradle。未输出任何口令/凭据值。

### 1.3 命令 2 输出末 60 行

```text
> Task :app:buildKotlinToolingMetadata UP-TO-DATE
> Task :app:checkKotlinGradlePluginConfigurationErrors SKIPPED
> Task :app:preBuild UP-TO-DATE
> Task :app:preReleaseBuild UP-TO-DATE
> Task :app:generateReleaseBuildConfig
> Task :app:checkReleaseAarMetadata UP-TO-DATE
> Task :app:generateReleaseResValues UP-TO-DATE
> Task :app:mapReleaseSourceSetPaths UP-TO-DATE
> Task :app:generateReleaseResources UP-TO-DATE
> Task :app:mergeReleaseResources UP-TO-DATE
> Task :app:packageReleaseResources UP-TO-DATE
> Task :app:parseReleaseLocalResources UP-TO-DATE
> Task :app:createReleaseCompatibleScreenManifests
> Task :app:extractDeepLinksRelease UP-TO-DATE
> Task :app:processReleaseMainManifest
> Task :app:processReleaseManifest
> Task :app:javaPreCompileRelease UP-TO-DATE
> Task :app:extractProguardFiles UP-TO-DATE
> Task :app:mergeReleaseJniLibFolders UP-TO-DATE
> Task :app:mergeReleaseNativeLibs UP-TO-DATE
> Task :app:stripReleaseDebugSymbols UP-TO-DATE
> Task :app:extractReleaseNativeSymbolTables UP-TO-DATE
> Task :app:mergeReleaseNativeDebugMetadata NO-SOURCE
> Task :app:checkReleaseDuplicateClasses UP-TO-DATE
> Task :app:desugarReleaseFileDependencies UP-TO-DATE
> Task :app:mergeReleaseStartupProfile UP-TO-DATE
> Task :app:extractReleaseNativeSymbolTables UP-TO-DATE
> Task :app:mergeExtDexRelease UP-TO-DATE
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
> Task :app:processReleaseManifestForPackage
> Task :app:processReleaseResources
> Task :app:optimizeReleaseResources
> Task :app:compileReleaseKotlin
> Task :app:compileReleaseJavaWithJavac
> Task :app:generateReleaseLintVitalReportModel
> Task :app:dexBuilderRelease
> Task :app:mergeReleaseGlobalSynthetics UP-TO-DATE
> Task :app:processReleaseJavaRes UP-TO-DATE
> Task :app:mergeReleaseJavaResource
> Task :app:mergeDexRelease
> Task :app:compileReleaseArtProfile
> Task :app:packageRelease
> Task :app:createReleaseApkListingFileRedirect
> Task :app:lintVitalAnalyzeRelease
> Task :app:lintVitalReportRelease
> Task :app:lintVitalRelease
> Task :app:assembleRelease

BUILD SUCCESSFUL in 2m 32s
50 actionable tasks: 18 executed, 32 up-to-date
```

---

## 2. APK 产物与 dist 复制

| 项 | 值 |
|---|---|
| Gradle 原始产物 | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android\app\build\outputs\apk\release\app-release.apk` |
| dist 目标产物 | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\dist\release\EasySSH-android-5.4.1.apk` |
| 字节数 | `16,532,779` |
| mtime（复制保留） | `2026-12-20 08:01:45`（Asia/Shanghai） |
| SHA-256 | `4FD0F61F675FE629C3D52E5CD127B94D85F5DEA2292BACCA2C60CDD9E27BA697` |
| 源/目标一致性 | 源与目标大小、mtime、SHA-256 一致；目标原先不存在，仅复制 |

旧产物未覆盖/未删除（`dist\release` 当前）：
- `EasySSH-android-5.3.10.apk`：16,424,347 B，2026-12-13 00:52:10，SHA-256 `3CAB7C37D8BFB7CAD381F89FD1FDAAE011891A9B24FC1567BEE8F97472E910C3`
- `EasySSH-android-5.4.0.apk`：16,532,779 B，2026-12-20 07:57:36，SHA-256 `5D5ECD90243B730AED975AB2B2298BD8CF8EB4A0EBE4BC6A2D5581652A846002`（与 5.4.0 报告一致，未被覆盖）
- `EasySSH-android-5.4.1.apk`：16,532,779 B，2026-12-20 08:01:45，SHA-256 `4FD0F61F675FE629C3D52E5CD127B94D85F5DEA2292BACCA2C60CDD9E27BA697`
- `manifest*.json`、`SHA256SUMS.txt` 未改动。

---

## 3. apksigner 签名验证原文

命令：

```powershell
& 'B:\dev\android-sdk\build-tools\36.0.0\apksigner.bat' verify --verbose --print-certs 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\dist\release\EasySSH-android-5.4.1.apk'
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

- 签名有效（APK Signature Scheme v2）；证书 SHA-256 = `6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475`，与期望 `6616979d…c475` 完全一致。

---

## 4. aapt2 元数据

命令：

```powershell
& 'B:\dev\android-sdk\build-tools\36.0.0\aapt2.exe' dump badging 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\dist\release\EasySSH-android-5.4.1.apk'
```

退出码：`0`。关键行：

```text
package: name='cn.easyssh.app' versionCode='5040100' versionName='5.4.1' platformBuildVersionName='14' platformBuildVersionCode='34' compileSdkVersion='34' compileSdkVersionCodename='14'
launchable-activity: name='cn.easyssh.app.MainActivity'  label='' icon=''
native-code: 'arm64-v8a' 'armeabi-v7a'
```

核对：
- package `cn.easyssh.app` ✅
- versionName `5.4.1` ✅
- versionCode `5040100` ✅
- native-code `arm64-v8a`、`armeabi-v7a` ✅（release 不含 x86_64，符合 abiFilters）

---

## 5. 本次 release 原生库与绑定

### 5.1 绑定（08:00:12 重生）

| 路径 | 字节数 | mtime |
|---|---:|---|
| `crates\easyssh-android\bindings\android\uniffi\easyssh_android\easyssh_android.kt` | 124,781 | 2026-12-20 08:00:12.5407923 +08:00 |
| `android\app\src\main\java\uniffi\easyssh_android\easyssh_android.kt` | 124,781 | 2026-12-20 08:00:12.5407923 +08:00 |

### 5.2 三 ABI release so（08:00:13，已 strip）

| ABI | 路径 | 字节数 | mtime | SHA-256 |
|---|---|---:|---|---|
| arm64-v8a | `android\app\src\main\jniLibs\arm64-v8a\libeasyssh_android.so` | 3,466,600 | 2026-12-20 08:00:13.1437980 +08:00 | `C4D21A53DF4FF019B80129D4D509CE928A7F3CB34D6FFA6227EE083F6D33E70E` |
| armeabi-v7a | `android\app\src\main\jniLibs\armeabi-v7a\libeasyssh_android.so` | 2,563,200 | 2026-12-20 08:00:13.1907939 +08:00 | `12DE92CF4B35748B823C27BDB7FD673E7224CB394C83F0B558A68928B7BCCF19` |
| x86_64 | `android\app\src\main\jniLibs\x86_64\libeasyssh_android.so` | 4,086,488 | 2026-12-20 08:00:13.2398009 +08:00 | `6B10DDFA8D302AD0B74B145DFCF74FEB8DF3AA91BFBFCD2577E275C6F3C7BA8A` |

说明：本次 Rust release 构建命中缓存（`Finished release in 0.84s`），so 内容与 5.4.0 构建一致；仍重新执行了拷贝/集成并刷新 jniLibs mtime 至 08:00:13。x86_64 so 已生成但未进 release APK。

### 5.3 APK 内原生库核对

```text
lib/arm64-v8a/libeasyssh_android.so   | uncompressed=3466600 | sha256=C4D21A53DF4FF019B80129D4D509CE928A7F3CB34D6FFA6227EE083F6D33E70E
lib/armeabi-v7a/libeasyssh_android.so | uncompressed=2563200 | sha256=12DE92CF4B35748B823C27BDB7FD673E7224CB394C83F0B558A68928B7BCCF19
```

APK 内两个 ABI 的 `libeasyssh_android.so` 解压后大小/SHA-256 与 08:00:13 当前 jniLibs release so 完全一致。APK mtime（08:01:45）晚于绑定（08:00:12）与 so（08:00:13）生成时间。

---

## 6. 编译结论与警告

- **5.4.1 / 5040100 正式签名 Release 构建成功，无编译错误。**
- 非阻塞提示/警告：
  - Rust：`easyssh-android (lib) generated 12 warnings`（未使用常量/函数等）。
  - UniFFI：`ktlint` 未找到，跳过自动格式化。
  - `stripReleaseDebugSymbols UP-TO-DATE`（上一轮已处理，按原样打包预先 strip 的 so）；Gradle 输出中无弃用警告/错误。
- 未改任何业务源码、构建脚本或清单文件。

---

## 7. 改动清单 / 残留进程

### 7.1 本代理产生/修改

- `dist\release\EasySSH-android-5.4.1.apk`（新建，仅复制；5.4.0/5.3.10 保留且哈希未变）
- `android\app\src\main\java\uniffi\easyssh_android\easyssh_android.kt`（构建脚本 08:00:12 重生）
- `crates\easyssh-android\bindings\android\uniffi\easyssh_android\easyssh_android.kt`（同上）
- `android\app\src\main\jniLibs\**\libeasyssh_android.so`（release 产物，.gitignore 忽略）
- `android\app\build\outputs\apk\release\app-release.apk` 及 Gradle 中间产物（.gitignore 忽略）
- `docs\ota-android-release-build-20261220.md`（本报告，新建；未覆盖 20261219 报告）
- 未执行 `git add` / `git commit` / `git clean`，未删除任何产物或目录。

### 7.2 工作区其他修改

工作区原有大量来自主线/其他会话的 `M/??` 改动（`VERSION`、`android/app/build.gradle.kts`、Kotlin 业务源码、`crates` 源码、harmony、scripts、site-server、docs 等），非本代理修改；本代理只重生绑定与构建产物。收工 `git status --short` 仍显示这些条目（含 `?? docs/ota-android-release-build-20261219.md`、`?? docs/ota-android-release-build-20261220.md` 等），未做任何暂存。

### 7.3 残留构建进程 / 是否仍在运行

- **本代理 EasySSH 构建：无残留、未在运行。** 两条命令均已完成并退出（exit 0）；未启动后台任务；Gradle 使用 `--no-daemon`。
- 收工（08:03:03）检查：
  - 按 EasySSH 路径匹配的 cargo/gradle/hvigor 构建进程：无（`NO_EASYSSH_BUILD_PROCESS_MATCH`）
  - `cargo` / `rustc` 进程：无（`NO_CARGO_OR_RUSTC_RUNNING`）
  - 仍有 2 个 Java 进程：PID 22316（Gradle 9.9.2 daemon，07:41:34 启动）与 PID 19308（KotlinCompileDaemon，07:47:23 启动，命令行提示 `jmail`），均属 Jmail 并发任务，不是 EasySSH，也未由本代理启动/终止。

## 8. 后续事项

1. 本报告仅覆盖构建与校验；OTA manifest / SHA256SUMS / 发布上传由主会话另行处理；当前 `dist\release` 的 `manifest*.json`、`SHA256SUMS.txt` 仍为旧内容，未更新。
2. 任务要求的签名、版本、ABI 均已通过；无编译或签名阻塞项。
3. 非阻塞告警（Rust 12 warnings、ktlint 缺失）留后续清理。
