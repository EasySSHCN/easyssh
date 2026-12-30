# EasySSH Android 调试构建收口报告（2026-12-19）

- 角色：android-build 子代理（本次唯一收口构建者）
- 执行目录：`B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH`
- 时间窗口：2026-12-19 21:37:11 +08:00 ～ 21:52:10 +08:00
- 范围：仅调试构建 / UniFFI 绑定重生 / Gradle 调试编译验证；未发布、未签名 release、未连真机模拟器、未修改业务源码。
- 构建串行化：开工前（21:37:11 / 21:37:36）检查 `Win32_Process`，无正在运行的 `cargo.exe` / `rustc.exe` / `java.exe` / `gradle` / `hvigor` 进程。存在一个 DSH runner 残留包装进程（PID 16700，21:20:13 创建，命令行文本含历史 `cargo test --manifest-path crates/easyssh-android/Cargo.toml --lib ota`），但其无 cargo 子进程、无 build 可执行实例且 CPU 未增长，判定为已完成调用的残留包装，不属于正在运行的构建。收工复检（21:52 左右）同样为 `NO_BUILD_EXECUTABLES_RUNNING`。

---

## 1. 命令与退出码

| # | 工作目录 | 命令原文 | 退出码 | 结果 |
|---|---|---|---|---|
| 1 | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH` | `powershell -NoProfile -ExecutionPolicy Bypass -File android\build-rust.ps1 -Debug` | `0` | 成功：三 ABI 调试 so + 宿主 dll + UniFFI Kotlin 绑定生成/集成 |
| 2 | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android` | `.\gradlew.bat :app:assembleDebug --no-daemon` | `0` | `BUILD SUCCESSFUL in 5m 47s`（37 tasks: 34 executed, 3 from cache） |

> 执行时命令 1 通过 `powershell.exe ... *> <日志>` 收集输出，未改脚本。临时日志：
> - `C:\Users\ZhenAn\AppData\Local\Temp\easyssh-android-rust-debug-20261219.log`
> - `C:\Users\ZhenAn\AppData\Local\Temp\easyssh-android-gradle-assembleDebug-20261219.log`

### 1.1 命令 1 输出末 40 行

```text

warning: constant `SFTP_PROGRESS_STEP` is never used
  --> src\ssh.rs:54:7
   |
54 | const SFTP_PROGRESS_STEP: u64 = 512 * 1024;
   |       ^^^^^^^^^^^^^^^^^^^^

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
    Finished `dev` profile [unoptimized + debuginfo] target(s) in 21.54s
== [3/4] uniffi-bindgen generate Kotlin ==
    Finished `dev` profile [unoptimized + debuginfo] target(s) in 1.81s
     Running `target\debug\uniffi-bindgen.exe generate --library B:\Users\ZhenAn\Documents\deepseek-harness\default-wor
kspace\EasySSH\crates\easyssh-android\target\debug\easyssh_android.dll --language kotlin --out-dir bindings\android`
Warning: Unable to auto-format easyssh_android.kt using ktlint: Error { kind: NotFound, message: "program not found" }
== [4/4] 集成：so → jniLibs，Kotlin → app src java ==
  copied arm64-v8a/libeasyssh_android.so
  copied armeabi-v7a/libeasyssh_android.so
  copied x86_64/libeasyssh_android.so
  copied kotlin bindings → app\src\main\java\uniffi\
== build-rust.ps1 done ==
== [3.5/4] llvm-strip 剥离 so 符号 ==
   libeasyssh_android.so: 153.4MB -> 13.6MB
   libeasyssh_android.so: 138.8MB -> 8.1MB
   libeasyssh_android.so: 155.8MB -> 16.4MB
```

### 1.2 命令 2 输出末 40 行

```text
> Task :app:generateDebugAssets UP-TO-DATE
> Task :app:mergeDebugAssets
> Task :app:desugarDebugFileDependencies
> Task :app:compressDebugAssets
> Task :app:mergeDebugJniLibFolders
> Task :app:validateSigningDebug
> Task :app:writeDebugAppMetadata
> Task :app:writeDebugSigningConfigVersions
> Task :app:processDebugManifestForPackage
> Task :app:mergeDebugNativeLibs
> Task :app:checkDebugDuplicateClasses

> Task :app:stripDebugDebugSymbols
Unable to strip the following libraries, packaging them as they are: libandroidx.graphics.path.so, libdatastore_shared_counter.so, libeasyssh_android.so, libjnidispatch.so.

> Task :app:processDebugResources
> Task :app:mergeExtDexDebug
> Task :app:mergeLibDexDebug
> Task :app:compileDebugKotlin
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/bridge/OtaInstaller.kt:67:92 'field versionCode: Int' is deprecated. Deprecated in Java.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/bridge/TerminalWebBridge.kt:161:13 'var allowFileAccessFromFileURLs: Boolean' is deprecated. Deprecated in Java.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/bridge/TerminalWebBridge.kt:162:13 'var allowUniversalAccessFromFileURLs: Boolean' is deprecated. Deprecated in Java.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/ui/CommonWidgets.kt:113:38 'val Icons.Filled.KeyboardArrowLeft: ImageVector' is deprecated. Use the AutoMirrored version at Icons.AutoMirrored.Filled.KeyboardArrowLeft.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/ui/EasySSHNav.kt:124:39 'val Icons.Filled.List: ImageVector' is deprecated. Use the AutoMirrored version at Icons.AutoMirrored.Filled.List.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/ui/pages/TerminalScreen.kt:203:42 'val Icons.Filled.KeyboardArrowLeft: ImageVector' is deprecated. Use the AutoMirrored version at Icons.AutoMirrored.Filled.KeyboardArrowLeft.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/ui/pages/TerminalScreen.kt:505:39 'val Icons.Filled.KeyboardArrowLeft: ImageVector' is deprecated. Use the AutoMirrored version at Icons.AutoMirrored.Filled.KeyboardArrowLeft.
w: file:///B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH/android/app/src/main/java/cn/easyssh/app/ui/pages/TerminalScreen.kt:508:39 'val Icons.Filled.KeyboardArrowRight: ImageVector' is deprecated. Use the AutoMirrored version at Icons.AutoMirrored.Filled.KeyboardArrowRight.

> Task :app:compileDebugJavaWithJavac
> Task :app:dexBuilderDebug
> Task :app:mergeDebugGlobalSynthetics
> Task :app:processDebugJavaRes
> Task :app:mergeProjectDexDebug
> Task :app:mergeDebugJavaResource
> Task :app:packageDebug
> Task :app:createDebugApkListingFileRedirect
> Task :app:assembleDebug

BUILD SUCCESSFUL in 5m 47s
37 actionable tasks: 34 executed, 3 from cache
```

---

## 2. 编译结论

- **编译通过**：Rust NDK 构建、UniFFI 绑定生成、Gradle `:app:assembleDebug` 全部 exit 0。
- **编译错误：无**（无需主会话派修编译错误）。
- 警告（非阻塞）：
  - Rust：`easyssh-android (lib) generated 12 warnings`（未使用常量/函数等）。
  - UniFFI：`ktlint` 未找到，自动格式化跳过（`program not found`），绑定仍成功生成并被 Gradle 编译通过。
  - Gradle：`compileDebugKotlin` 报 8 条 deprecated 警告（`versionCode`、`allowFileAccessFromFileURLs`、`allowUniversalAccessFromFileURLs`、旧 `Icons.Filled.*`）。
  - `stripDebugDebugSymbols` 未剥离 4 个库（含已由构建脚本预剥离的 `libeasyssh_android.so`），Gradle 按原样打包，非失败。

---

## 3. 生成/修改的绑定与原生库

### 3.1 UniFFI Kotlin 绑定（同一份文件，两处落点）

| 路径 | 字节数 | 修改时间 | SHA256 |
|---|---:|---|---|
| `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\crates\easyssh-android\bindings\android\uniffi\easyssh_android\easyssh_android.kt` | 124,781 | 2026-12-19T21:45:42.2210777+08:00 | 未单独计算（与 app 副本同大小同时间） |
| `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android\app\src\main\java\uniffi\easyssh_android\easyssh_android.kt` | 124,781 | 2026-12-19T21:45:42.2210777+08:00 | `95897CE58CF8F5AB5F6DE6FABBD8B3EBDA70834539DD154E49B7851A851657FD` |

绑定差异：相对 Git HEAD 两边各新增 61 行（`git diff --stat`）。

### 3.2 三 ABI 调试原生库（build-rust.ps1 生成，已 strip）

| ABI | 路径 | 字节数 | 修改时间 | SHA256 |
|---|---|---:|---|---|
| arm64-v8a | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android\app\src\main\jniLibs\arm64-v8a\libeasyssh_android.so` | 14,282,768 | 2026-12-19T21:46:00.5480171+08:00 | `8139CBF2B7813D31A50E5CCA843BE153F32B9F9E4BB33B0631D82189DB52BDBE` |
| armeabi-v7a | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android\app\src\main\jniLibs\armeabi-v7a\libeasyssh_android.so` | 8,518,248 | 2026-12-19T21:46:00.7535650+08:00 | `B667378E966EB5B119DF7CCDAB547FE3C43FCE14162345CA54E533473B63D07A` |
| x86_64 | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android\app\src\main\jniLibs\x86_64\libeasyssh_android.so` | 17,147,096 | 2026-12-19T21:46:01.3118014+08:00 | `A857206B1DA9A21DC48F398584425DB4248D8AA2AAC6C5D71531A5B9FE23E8F6` |

APK 内 ZIP 条目 `lib/<abi>/libeasyssh_android.so` 解压后大小与 SHA256 与上表逐项一致，确认新 so 已进包：

```text
lib/arm64-v8a/libeasyssh_android.so   | uncompressed=14282768 | sha256=8139CBF2...BDBE
lib/armeabi-v7a/libeasyssh_android.so | uncompressed=8518248  | sha256=B667378E...D07A
lib/x86_64/libeasyssh_android.so      | uncompressed=17147096 | sha256=A857206B...E8F6
```

---

## 4. APK 产物

| 项 | 值 |
|---|---|
| 绝对路径 | `B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\android\app\build\outputs\apk\debug\app-debug.apk` |
| 字节数 | `54,654,144` |
| 修改时间 | `2026-12-19T21:51:57.0334078+08:00` |
| SHA256 | `35C0DCBD4D6619031DC1552E71E08AA103BD6B06DC3ADBC9EBCF870DFB39EEC4` |
| 类型 | 调试包（未发布、未做 release 签名/发布动作） |

产物时间 21:51:57 晚于绑定（21:45:42）、jniLibs（21:46:01）与 Kotlin 编译；APK 内三 ABI so 与源文件哈希一致。

---

## 5. 工作区改动清单（区分生成物与手工源码）

### 5.1 本次构建产生/修改

**被 Git 跟踪的生成文件（M）：**

- `android/app/src/main/java/uniffi/easyssh_android/easyssh_android.kt`（UniFFI 生成，+61 行）
- `crates/easyssh-android/bindings/android/uniffi/easyssh_android/easyssh_android.kt`（UniFFI 生成，+61 行）
- `crates/easyssh-android/Cargo.lock`（cargo 构建时更新依赖解析，mtime 21:37:50，+130 行；涉及 `tracing`/`tracing-subscriber` 等依赖条目，非本代理手工编辑，建议主会话复核）

**被 .gitignore 忽略的构建产物：**

- `android/app/src/main/jniLibs/`（3 个 ABI 的 `libeasyssh_android.so`）
- `android/app/build/`（含上述 APK 与 Gradle 中间产物）
- `crates/easyssh-android/target/`（Rust 中间产物与宿主 dll / uniffi-bindgen）

**本次新写报告（未跟踪）：** `docs/ota-android-build-20261219.md`（本文件）

### 5.2 手工源码

- **本代理未修改任何业务源码、未修改构建脚本。**
- 开工前已存在、非本代理改动（沿用开工时 `git status --short`）：

```text
 M README.md
 M android/app/src/main/java/cn/easyssh/app/MainActivity.kt
 M android/app/src/main/java/cn/easyssh/app/bridge/OtaInstaller.kt
 M android/app/src/main/java/cn/easyssh/app/bridge/SshBridge.kt
 M android/app/src/main/java/cn/easyssh/app/ui/DataStoreSettings.kt
 M android/app/src/main/java/cn/easyssh/app/ui/EasySSHNav.kt
 M android/app/src/main/java/cn/easyssh/app/ui/pages/MeScreen.kt
 M android/app/src/main/res/values-en/strings.xml
 M android/app/src/main/res/values-ko/strings.xml
 M android/app/src/main/res/values-zh-rTW/strings.xml
 M android/app/src/main/res/values/strings.xml
 M crates/easyssh-android/src/lib.rs
 M crates/easyssh-android/src/ota.rs
 M crates/easyssh-android/src/ota_canon.rs
 M crates/easyssh-ohos/src/ota.rs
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
 M "\347\275\221\347\253\231\347\253\257/current/\344\272\247\347\211\251/admin.html"
 M "\347\275\221\347\253\231\347\253\257/current/\344\272\247\347\211\251/assets/data/site-updates.json"
 M "\347\275\221\347\253\231\347\253\257/current/\344\272\247\347\211\251/assets/js/site.js"
?? android/app/src/main/java/cn/easyssh/app/ui/ota/
?? coord/
?? docs/it-v535b/ch-d-baseline-plan.md
?? docs/it-v535b/harmony-ota-disabled-20261213.md
?? docs/ota-m0-android-baseline-20261219.md
?? docs/ota-m0-manifest-harmony-baseline-20261219.md
?? docs/ota-mobile-publish-20261219.md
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

- 构建期间（21:37～21:52）工作区另有**外部并发改动出现**，非本代理操作：`harmony/entry/src/main/ets/common/i18n.ets`、`harmony/entry/src/main/ets/common/i18n.pseudo.ets`、`harmony/entry/src/main/ets/easyssh-napi.d.ts`、`harmony/entry/src/main/ets/pages/Me.ets`（均为 M），以及 `docs/ota-harmony-ui-20261219.md`（??）。本代理未读写这些文件内容、未改动它们。

### 5.3 最终 `git status --short`（收工时原样）

```text
 M README.md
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

---

## 6. 后续待修项 / 风险

1. **编译阻塞：无。** 未发现需要主会话派修的编译错误。
2. `crates/easyssh-android/Cargo.lock` 因本次 cargo 构建新增 130 行依赖条目（`aho-corasick`、`matchers`、`nu-ansi-term`、`regex-automata`、`regex-syntax`、`tracing`/`tracing-subscriber` 依赖边等）。不是手工编辑，但属于 build 引起的跟踪文件变更，主会话需确认是否随 OTA 改动纳入提交。
3. `ktlint` 不在 PATH，UniFFI 绑定自动格式化被跳过；不影响生成与编译。
4. Gradle 报 8 条 Kotlin deprecated 警告；Rust 报 12 条未使用项警告；均为非阻塞。
5. 未做 APK 安装/真机/模拟器验证与 release 构建，按任务范围留后续。

## 7. 是否仍在运行

**否。** 两条命令均已退出；未启动后台作业，未留下 Gradle daemon（`--no-daemon`）。收工前检查无 `cargo`/`rustc`/`java`/`gradle`/`hvigor` 实例在运行。构建期间在跑的子代理：本代理自身；工作区同时出现外部并发改动（见 5.2）。
