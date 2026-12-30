# EasySSH Android OTA M0 基线核查报告（2026-12-19）

- **任务**：只读核查 EasySSH Android 现有 OTA 全链路，为后续实施提供 M0 基线。
- **范围**：`crates/easyssh-android`、`android/`、`scripts/android-ota-publish.ps1`、本地现存发布物与相关文档。
- **方法**：源码与文档静态阅读；本地文件哈希/签名只读校验；未联网、未连真机、未构建、未运行测试、未读取私钥或 credentials 明文。
- **结论先行**：现有 Android OTA 主链路已经具备“清单拉取→Ed25519 验签→versionCode 单调校验→下载→SHA-256→FileProvider→系统安装器”，但仍是**手工检查、占位默认地址、旧版单平台清单**；距离方案 §2 的统一移动清单、自动检查、安装前 APK 校验和完整失败体验仍有明确缺口。

## 0. 关键发现（摘要）

1. **已存在可工作的 OTA 代码骨架**：检查、下载、SHA-256、未知来源授权、FileProvider 安装器均已接线；真实 Ed25519 公钥已内嵌（指纹 `949e8a210e041e46`）。
2. **极重要的用户路径缺陷**：用户已是最新版本时，Rust 的 `OTA_VERSION` 单调闸门会直接抛错，Kotlin 走错误提示而非“已是最新版本”；`MeScreen.kt:1502-1505` 的“已是最新”分支在正常调用链上基本不可达。自动检查上线前必须先修这个问题。
3. **新装用户默认不可用**：默认清单是占位 `https://ota.example.com/ota/android/manifest.json`，普通用户必须手工输入官方地址；地址输入框对用户可见可改，且检查前就先保存（即使检查失败）。
4. **无自动检查/频率/重试/断点续传**：没有启动检查、WorkManager 定时任务、每日节流或重试退避；`.part` 每次重新创建，未使用 HTTP Range；下载进度仅在当前页面 Composable 状态中。
5. **安装前没有 APK 包名/签名证书/versionCode 校验**：`OtaInstaller.install` 只检查文件存在、非空、未知来源权限、FileProvider 和 `ACTION_VIEW`；`selfVersionCode()` 定义后未被任何调用使用。系统安装器会在安装阶段兜底检查，但客户端没有预检和清晰失败原因。
6. **发布协议仍是旧版单平台 7 字段**：`version/versionCode/apkUrl/sha256/notes/releaseDate/signature`，签名对象是规范化字符串而非清单原始字节 + 独立 `.sig`；缺少 §2 要求的 `appId/abi/minSdk/size/channel/minVersion/rolloutPercent/schema` 等。
7. **构建签名现状与部分文档表述不一致**：`build.gradle.kts` 对任何任务名含 `Release` 的构建，缺四个 `EASYSSH_*` 环境变量就直接失败；`RELEASE_SIGNING_REQUIRED` 只存在于注释，不是实际开关。发布脚本和文档需要按真实行为统一口径。
8. **本地 5.3.10 清单可验证，但文档有旧哈希残留**：本地 `dist/release/manifest-android.json` 为 880B，SHA-256 `42ec8d7f…a275cb`，用内嵌公钥验证 Ed25519 签名通过；`DELIVERY.md:115` 仍记 778B 的旧 manifest 哈希 `f51ddd16…`，属于历史记录与当前文件的漂移，实施时需明确以哪一份为准。

---

## 1. 现状证据表

### 1.1 OTA 主链路（Rust / Kotlin）

| 检查项 | 证据（文件:行号） | 简短结论 |
|---|---|---|
| 清单地址默认值 | `android/app/src/main/java/cn/easyssh/app/ui/DataStoreSettings.kt:50-54` | 默认占位域名 `https://ota.example.com/ota/android/manifest.json`。 |
| 清单地址存储 | `DataStoreSettings.kt:44,82,98,161-162,192,211,227,243` | DataStore key `ota_manifest_url`；Preferences/内存实现均支持读写。 |
| 清单拉取上限与流程 | `crates/easyssh-android/src/ota.rs:196-231` | GET 清单，512KB 上限；解析 JSON → validate → Ed25519 verify。 |
| 清单字段/协议 | `crates/easyssh-android/src/ota_canon.rs:30-65,67-99` | 旧协议 `ESSH-ANDROID-OTA-MANIFEST-SIG-V1`，7 字段；无 appId/ABI/minSdk/size/channel/minVersion 等。 |
| 规范化消息与验签 | `ota_canon.rs:30-82,101-121` | 对“协议行 + 6 个字段行”重新拼接的规范化字符串验签，不是对原始清单字节验签；notes 做单行转义。 |
| 内嵌公钥 | `ota.rs:43-54`；`docs/RELEASE-KEY.md:35-38` | 真实 Ed25519 公钥，base64 `8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=`，指纹前 16 hex `949e8a210e041e46`。 |
| 版本单调校验 | `ota.rs:159-193,251-292`；`crates/easyssh-android/src/lib.rs:264-273` | 验签后要求 `versionCode` 严格递增；不高于本机直接返回 `OTA_VERSION` 错误。 |
| “已是最新”处理 | `MeScreen.kt:1465-1517,1502-1505`；`ota.rs:180-193` | Rust 对同版/旧版抛错 → Kotlin 进入错误提示；Kotlin 第 1502 行的 `<=` 判断正常路径几乎走不到，“已是最新版本”文案不可达。 |
| 下载与 SHA-256 | `ota.rs:335-435` | 流式写入 `<name>.part`，边下边算 SHA-256；长度/摘要不符删除 `.part`，成功后 rename；对已存在且摘要一致的 final 文件直接复用（`:354-366`）。 |
| 断点续传 | `ota.rs:352-405` | 每次 `File::create(&part_path)` 截断重写；无 Range/If-Range 逻辑，不是真正断点续传。 |
| 网络超时/重试 | `ota.rs:72-80` | 连接 15s、读 60s、写 30s；未看到显式重试/退避逻辑。 |
| 进度回调 | `ota.rs:62-70,389-405`；`SshBridge.kt:387-405`；`MeScreen.kt:1684-1699` | 有百分比进度；只在当前页面状态中，不持久化、无字节数/速率/断点信息。 |
| 错误分类 | `OtaInstaller.kt:167-201`；`MeScreen.kt:1439-1454` | Rust `OTA_*|` 分类 + 本地化标题 + 原始说明；覆盖 ARG/PUBKEY/NET/FORMAT/SIG/VERSION/HASH/IO。 |
| 下载失败提示位置 | `MeScreen.kt:1519-1540,1653-1718` | 下载异常写入页面 `notice`，但 `updateInfo` 对话框仍在，错误文案位于弹窗下层；弹窗内没有错误行/重试按钮。 |
| 安装器拉起 | `OtaInstaller.kt:100-122` | 只做 `isFile`、长度 >0、`canInstall`、FileProvider URI、`ACTION_VIEW`；无 APK 内容校验。 |
| APK 包名/证书/versionCode 预检 | `OtaInstaller.kt:53-61,100-122`（并检索整个 `android/app/src/main/java/cn/easyssh/app`：`getPackageArchiveInfo`/`GET_SIGNATURES`/`GET_SIGNING_CERTIFICATES` 为 0 命中） | **缺失**；`selfVersionCode()` 仅定义未被调用。 |
| 未知来源授权 | `OtaInstaller.kt:67-94`；`AndroidManifest.xml:21-24` | 已声明 `REQUEST_INSTALL_PACKAGES`；Android 8+ 通过 `canRequestPackageInstalls` 检查并跳授权页；失败有回退与提示。 |
| FileProvider 路径 | `AndroidManifest.xml:50-61`；`res/xml/file_paths.xml:13-15`；`OtaInstaller.kt:32-51` | authority `${applicationId}.fileprovider`，`exported=false`，只暴露 `filesDir/ota/`。 |

### 1.2 设置、入口与用户体验

| 检查项 | 证据（文件:行号） | 简短结论 |
|---|---|---|
| 设置入口 | `MeScreen.kt:173-196`；`ui/EasySSHNav.kt:303-305` | “升级”和“关于”都进入同一个 AboutScreen。 |
| 检查更新 UI | `MeScreen.kt:1556-1606` | 显示可编辑清单地址 + 保存 + 检查更新；无自动检查、渠道、仅 Wi-Fi、频率等控件。 |
| 清单地址保存时机 | `MeScreen.kt:1479,1564-1590` | “检查更新”在请求前就 `setOtaManifestUrl(url)`；失败地址仍会被保存。 |
| 新版本对话框 | `MeScreen.kt:1653-1718` | 显示版本名、versionCode、日期、大小（HEAD 探测）、notes、公钥指纹、百分比进度；有下载/取消。 |
| 官网手动下载入口 | `MeScreen.kt:1556-1742`（OTA 区域无该入口）；仅 `FeedbackScreen.kt:52-53,120` 打开 `https://easyssh.cn` | OTA 页面没有“官网手动下载”按钮/兜底链接。 |
| 自动检查 | 全 `android/app/src/main/java/cn/easyssh/app` 检索：`otaCheck(` 仅 `MeScreen.kt:1482` 一个业务调用点；无 WorkManager/PeriodicWork/启动检查 | 当前只有手工检查；虽然 `build.gradle.kts:135` 已引入 WorkManager，但源码中未使用。 |
| 检查频率/上次检查 | `DataStoreSettings.kt:29-54`（无相关 key）；`MeScreen.kt:1425-1437`（无相关状态） | 无频率、上次检查时间、忽略版本、beta 渠道等持久化字段。 |
| 自动重试/退避 | `ota.rs:72-80,368-405`（无重试循环） | 失败后用户只能手动再点；无网络错误退避重试。 |
| 已下载包保留 | `MeScreen.kt:1433,1615-1628` | 仅 Composable 内 `downloadedPath`；离开页面/进程重建后入口消失，文件仍在磁盘。 |
| 安装结果回执 | `OtaInstaller.kt:115-122` | 只记录 `startActivity` 是否成功；没有系统安装完成/取消结果回调。 |

### 1.3 构建配置、签名、权限、ABI

| 检查项 | 证据（文件:行号） | 简短结论 |
|---|---|---|
| 包名/版本 | `android/app/build.gradle.kts:14-19` | `applicationId = cn.easyssh.app`；`versionName = "5.3.10"`；`versionCode = 5031000`；minSdk 26 / targetSdk 34 / compileSdk 34。 |
| ABI | `build.gradle.kts:21-30` | Release 任务只打 `arm64-v8a` + `armeabi-v7a`；debug 额外含 `x86_64`。未配置 ABI split，单 APK 含两个 release ABI。 |
| Release 签名 | `build.gradle.kts:33-63` | 使用 `EASYSSH_KEYSTORE_PATH/PASSWORD/KEY_ALIAS/KEY_PASSWORD`；任务名含 `Release` 且材料缺失时直接 `GradleException`（`:41-46`）。 |
| `RELEASE_SIGNING_REQUIRED` 口径 | `build.gradle.kts:40` | 仅注释提到，代码没有读取该环境变量；实际行为已对所有 Release 任务硬失败。 |
| 回落 debug 分支 | `build.gradle.kts:52-60,69-75`；`docs/release-signing-requirements.md:37-50` | 代码保留 debug keystore 回落，但 Release 任务已被前面的异常拦截，正常 `assembleRelease` 不可达；文档口径与代码一致。 |
| Release 证书指纹（文档记录） | `docs/RELEASE-KEY.md:5-14`；`DELIVERY.md:14,113` | 文档记录 alias `easyssh-release`、RSA 2048/SHA256withRSA、证书 SHA-256 `6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475`；本轮未跑 `apksigner` 复核本地 APK。 |
| 权限 | `AndroidManifest.xml:7-24` | `INTERNET`、`ACCESS_NETWORK_STATE`、`FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_DATA_SYNC`、`POST_NOTIFICATIONS`、`USE_BIOMETRIC`、`REQUEST_INSTALL_PACKAGES`。 |
| FileProvider | `AndroidManifest.xml:50-61`；`res/xml/file_paths.xml:13-15` | 配置完整，安装 URI 权限与目录暴露面符合现有设计。 |
| 原生桥构建 | `android/build-rust.ps1:19-65` | 构建 arm64-v8a / armeabi-v7a / x86_64 三套 `.so` 并拷贝；生成并覆盖 `android/app/src/main/java/uniffi/easyssh_android/easyssh_android.kt`。修改 Rust 导出签名后必须重跑此脚本。 |
| 依赖 | `build.gradle.kts:128,135` | DataStore Preferences、WorkManager 依赖已在；WorkManager 当前未用于 OTA。 |

### 1.4 发布脚本、本地产物与测试记录

| 检查项 | 证据（文件:行号） | 简短结论 |
|---|---|---|
| 发布清单契约 | `scripts/android-ota-publish.ps1:9-37` | 旧版 `/ota/android/manifest.json` 7 字段；Ed25519 签名覆盖除 `signature` 外 6 字段。 |
| 默认 BaseUrl | `android-ota-publish.ps1:62-75`（`:71`） | 默认 `https://ota.example.com/ota/android/` 占位，必须显式传 `-BaseUrl` 才能产出正式 URL。 |
| 版本号来源 | `android-ota-publish.ps1:455-486` | 未传 `-Version/-VersionCode` 时从 `build.gradle.kts` 读取；若 `-Version` 与 gradle versionName 不一致，则 versionCode 按 `major*1000000+minor*10000+patch*100` 推导。**没有核对输入 APK 的实际 versionName/versionCode。** |
| 签名与落盘 | `android-ota-publish.ps1:497-549` | 计算 APK SHA/大小，签名 manifest，写 UTF-8 无 BOM，复制 APK，回读验签并复核输出 APK SHA。 |
| 密钥来源 | `android-ota-publish.ps1:320-326` | 仅支持 `-KeyFile` 或 `EASYSSH_OTA_KEY_FILE`；仓库内默认路径已移除；不读默认项目内私钥。 |
| 发布上传/线上回读 | `android-ota-publish.ps1:575-593` | 仅打印 `scp`/`curl` 指引；脚本本身不上传、不读回线上、不检查 `Cache-Control`。 |
| 线上版本门禁 | `scripts/verify-version-l3.ps1:196-209` | Publish 阶段仅比对线上 `/ota/android/manifest.json` 的 `version` 与目标版本；不验签、不比对 SHA/大小/签名。 |
| Ed25519 自检 | `android-ota-publish.ps1:350-398` | 含 RFC 8032 TEST1/2 及与 Rust `ota_canon` 的跨实现定标向量，`-SelfTest` 可离线运行。 |
| 内嵌公钥自检 | `scripts/ota-embedded-pubkey-selftest.ps1:1-147` | 设计上会读私钥种子重导公钥；本轮按限制**未执行**、未读私钥。 |
| Rust 单测 | `ota_canon.rs:195-290`；`ota.rs:451-578` | 覆盖签验/篡改阻断、notes 转义、字段校验、versionCode 单调、版本解析、APK 文件名清洗、复用摘要一致文件、内嵌公钥稳定性；未覆盖 HTTP 拉取、下载中途断流、大小不匹配删除路径等真实 I/O 分支。 |
| Android 测试目录 | `android/app/src` 仅 `main`；`android/app/src/test`、`androidTest` 均不存在 | 无 Android 单测/仪器测试可执行；需新增 JVM 纯逻辑测试与设备测试。 |
| 本地 5.3.10 清单 | `dist/release/manifest-android.json`（880B，mtime 2026-12-13 01:21:30，SHA-256 `42ec8d7f84facf5c54fd0d119482ab34ed1cbe37dbdb548bb60a85cda6a275cb`） | 字段为旧版 7 字段；`version=5.3.10/versionCode=5031000`，`apkUrl=https://easyssh.cn/ota/android/EasySSH-android-5.3.10.apk`。用内嵌公钥只读验证签名：**PASS**。 |
| 本地 5.3.10 APK | `dist/release/EasySSH-android-5.3.10.apk`（16,424,347B，SHA-256 `3cab7c37d8bfb7cad381f89fd1fdaae011891a9b24fc1567bee8f97472e910c3`） | 与 `dist/release/SHA256SUMS.txt`、manifest `sha256` 一致（本轮重算）。 |
| `dist/ota/android/` 现状 | 仅 `app-release.apk` 与 `EasySSH-android-5.3.9.apk`（均 16,424,351B，mtime 2026-12-12 07:30:10），无 `manifest.json` | 发布脚本默认 `OutDir=dist/ota/android`，但当前 5.3.10 清单在 `dist/release/`；本地路径口径不统一，易误取旧件。 |
| 文档哈希漂移 | `DELIVERY.md:115` vs 本地 `dist/release/manifest-android.json` | 文档仍记 778B、`f51ddd16…`；当前文件 880B、`42ec8d7f…`。`DELIVERY.md:112-117` 的发布记录与后续 01:21 重签事实未完全统一。 |
| 已知验证记录 | `docs/review-v5.3.9-final.md:16-17,94-95,207-212`；`docs/release-verification-matrix-v5.3.9.md:23-30` | 有密钥轮换/防回放/产物内字符串的静态+字节级验证；明确记录未做真机 OTA 端到端、未验证 APK 与设备已装版本签名一致性。矩阵中 Android 真机 PASS 列表未包含 OTA 检查→下载→安装闭环。 |

---

## 2. 已实现 / 缺口 / 风险

### 2.1 已实现

- 清单 GET、512KB 上限、JSON 字段校验、Ed25519 验签、真实公钥内嵌、验签失败 fail-closed。
- 验签后的 versionCode 严格递增校验，能阻断同版本/旧版本清单回放安装。
- APK 流式下载、边下边算 SHA-256、大小/摘要不符删除临时包、校验通过后 rename。
- `OtaInstaller`：未知来源权限检测与设置页跳转、FileProvider 仅暴露 `filesDir/ota/`、`ACTION_VIEW` 拉起系统安装器。
- 手动入口“我的 → 升级/关于 → 检查更新”，新版本对话框、notes、版本、大小、公钥指纹、百分比进度、下载/安装按钮和本地化错误分类。
- 发布侧纯 PowerShell Ed25519 签名与自检向量；本地 manifest 签名和 APK 哈希可复算。

### 2.2 缺口

| 缺口 | 证据/影响 |
|---|---|
| 默认清单为占位地址且用户可改 | 新装用户不手工改地址就检查失败；检查失败仍保存错误地址；与“官网为唯一源”目标不符。 |
| “已是最新”被当作错误 | Rust 同版/旧版统一抛 `OTA_VERSION`；用户点击检查更新在最新版本上看到红色阻断错误，自动检查会每天产生假失败。 |
| 无自动检查/频率/渠道设置 | 无启动延迟检查、每日节流、每周/关闭选项；无 beta 渠道/灰度字段。 |
| 无失败重试与断点续传 | 网络失败无退避重试；`.part` 每次截断，20MB 级包也不会继续下载。 |
| 安装前无 APK 元数据校验 | 不检查下载包 `applicationId`、签名证书 SHA-256、APK 内实际 `versionCode`；`selfVersionCode()` 为未使用代码。 |
| 发布清单仍是旧版单平台格式 | 无 `schema/generatedAt/platforms.android{appId,variants[]}`、`abi/minSdk/size/channel/minVersion/rolloutPercent`；不会按 ABI/minSdk 选包。 |
| 签名对象不是原始字节 | 现有规范化字符串不覆盖未来新增未知字段；方案要求“先验清单原始字节签名，再解析”。 |
| 发布脚本不核对 APK 元数据 | 可能产出与 APK 实际包名/versionCode/证书不一致的清单，且不自动产出新 schema 与 `.sig`。 |
| 无安装结果/自动检查状态持久化 | 只保存清单 URL；无上次检查时间、已忽略版本、已下载包路径、安装结果。 |
| 无官网手动下载兜底 | OTA UI 无“官网下载”按钮；权限被驳回、验签失败、下载失败后只剩手工重试或自行找官网。 |
| 下载错误显示在弹窗下层 | 下载失败后 `updateInfo` 对话框仍在，错误 `notice` 被遮挡，用户可能只看到按钮恢复可点而不知道失败原因。 |
| 自动检查基础设施未使用 | WorkManager 依赖已在，但无 Worker/调度代码；下载也未用前台服务或 WorkManager，页面销毁会丢状态。 |
| 测试覆盖不足 | Rust 单测偏协议/纯函数；无 HTTP/下载中断/缓存/安装校验测试；Android 无单测/仪器测试。 |

### 2.3 风险

- **自动检查上线风险**：若不先修复“同版被当错误”，每日自动检查会在所有最新用户上产生失败提示，严重影响体验。
- **安全纵深风险**：清单验签 + SHA 只保证字节完整性；若发布密钥或清单源失守/配置错误，客户端安装前不检查 APK 包名/证书/versionCode，错误或跨包 APK 会直接交给系统安装器，只能在系统安装阶段失败。
- **传输与地址风险**：客户端接受 `http://` 清单/APK URL；虽然清单验签+SHA 可发现篡改，但官方源应固定 HTTPS、普通用户不可改地址。
- **缓存/发布风险**：现有文档记录线上 `Cache-Control` 曾为空（`DELIVERY.md:240`、`docs/it-v535b/backlog-20261213.md:165`）；若 CDN/中间层缓存旧 manifest，清单与 APK 可能短时不一致。本轮未联网，当前线上头状态尚待确认。
- **生命周期风险**：下载运行在 Composable 协程中；切后台/配置变化/进程回收会中断，用户返回后状态丢失，已下载文件也不会显示“安装”入口。
- **可复算风险**：`DELIVERY.md` 中 778B/旧哈希与当前 880B 清单不一致；`dist/ota/android` 与 `dist/release` 两处发布物不一致。后续验收若照旧文档取哈希会误判。
- **文档口径风险**：`RELEASE_SIGNING_REQUIRED` 仅注释存在，若实施者按旧方案“设置该开关”会误解；实际应以 `build.gradle.kts:41-46` 和 `release-signing-requirements.md:37-50` 为准。

---

## 3. 建议的最小改动清单（按文件分组，供主会话拆任务）

> 建议先做 **P0 收口**（不推翻现有旧协议，让新装用户可用、最新版本提示正确、安装前可预检），再做 **P1 统一 mobile 清单/发布链**。同一文件被多条任务涉及，已标 `【共享】`；`MeScreen.kt` 与 `DataStoreSettings.kt` 建议只指定一个收口实现者，避免 UI/调度两人并行覆盖。

### P0：现有 OTA 闭环最小修复

| 文件 | 共享 | 最小改动 | 验收点 |
|---|---|---|---|
| `crates/easyssh-android/src/ota.rs` | 【共享：协议/Android 桥】 | 拆分“检查结果”和“安装闸门”：验签通过但清单不高于本机时返回 `ok:true, updateAvailable:false`（附当前/最新版本），不要抛 `OTA_VERSION`；保留安装闸门对旧清单的阻断。新增显式重试（网络错误有限次指数退避，可按需后置）。 | 当前已是最新：返回 `updateAvailable:false`，UI 显示“已是最新”；旧版/篡改清单仍不会进入安装。 |
| `crates/easyssh-android/src/ota.rs` | 【共享：协议/Android 桥】 | 强制官方清单/下载 URL 策略可配置为 HTTPS-only（至少在官方渠道下）；下载继续使用现有 SHA 校验；若做续传，增加 Range/`.part` 复核，失败清理。 | `http://` 被阻断或仅在显式开发模式允许；`.part` 不完整时不会 rename；续传后最终 SHA 一致。 |
| `crates/easyssh-android/src/lib.rs` | 【共享：Rust 导出；改后必须重生 Kotlin 绑定】 | 若改变 `ota_check` 返回结构，同步更新 UniFFI 导出并运行 `android/build-rust.ps1` 重新生成 `android/app/src/main/java/uniffi/easyssh_android/easyssh_android.kt`。 | 新绑定与 `.so` 一致；无运行期 `InternalException`。 |
| `android/app/src/main/java/cn/easyssh/app/bridge/SshBridge.kt` | 【共享：桥接/UI】 | `otaCheck` 结果增加 `updateAvailable/latestVersion` 等字段透传；保留错误分类；不把 URL/日志中的敏感信息写入日志。 | Kotlin 能区分“检查成功但无更新”“检查失败”“有更新”。 |
| `android/app/src/main/java/cn/easyssh/app/ui/DataStoreSettings.kt` | 【共享：设置/UI】 | 默认地址改 `https://easyssh.cn/ota/android/manifest.json`（切换统一 mobile 清单后改为新地址）；新增 `autoCheckPolicy`（默认 `daily`，可选 `startup/daily/weekly/off`）、beta 渠道开关、`lastCheckAt`、`ignoredVersionCode`；普通 UI 不允许改官方地址，保留 hidden/debug 覆盖。 | 新装首次检查无需手工输入；策略可持久化；升级后配置不丢。 |
| `android/app/src/main/java/cn/easyssh/app/ui/pages/MeScreen.kt` | 【共享：设置/UI/失败体验】 | ① 用新结果渲染“已是最新”；② 下载失败在对话框内显示具体原因和“重试”；③ 新增“官网手动下载”按钮，`ACTION_VIEW` 打开 `https://easyssh.cn/download.html`；④ 普通模式隐藏清单地址输入框；⑤ 检查失败不得显示“已是最新”。 | 最新版本无红色错误；断网/验签失败/摘要失败/权限失败均有清晰原因与下一步；官网兜底可点。 |
| `android/app/src/main/java/cn/easyssh/app/bridge/OtaInstaller.kt` | 【共享：安装器/UI】 | 在 `install` 前新增 `verifyApk(context, apkPath, expectedVersionCode)`：`getPackageArchiveInfo` 读取候选 APK 的 `packageName/versionCode` 与签名证书；包名必须 `cn.easyssh.app`，证书 SHA-256 必须等于 release 证书指纹，APK 实际 versionCode 必须等于清单值且高于当前。API 28+ 用 `GET_SIGNING_CERTIFICATES`，26–27 用 `GET_SIGNATURES` 兼容。删除或实际使用 `selfVersionCode()`。 | 错包名/错证书/错 versionCode 在拉起系统安装器前被拦下，返回可读错误；正确包仍可拉起。 |
| `android/app/src/main/AndroidManifest.xml` | 【共享：构建/系统入口】 | P0 现有链路无需改动；自动检查若用 WorkManager，不需要新增权限；不要增加未经确认的安装/开机权限。 | 权限最小化，FileProvider 仍只暴露 `filesDir/ota/`。 |
| `android/app/src/main/java/cn/easyssh/app/MainActivity.kt`（或新增 `ui/ota/` 管理器） | 【共享：启动生命周期/设置】 | 增加启动后延迟检查入口（如 10s 后），按 `autoCheckPolicy` 节流；手动入口保留；避免每次 resume 重复请求。 | 启动后每天最多一次自动检查；关闭/每周选项生效；手动检查不被节流阻断。 |
| `android/app/src/main/java/cn/easyssh/app/ui/EasySSHNav.kt` | 【共享：导航；通常无需改】 | 若新增独立更新页才变更；P0 复用 AboutScreen 可保持不变。 | 入口仍可达。 |
| `android/app/src/main/res/values*/strings.xml` | 【共享：本地化】 | 新增/调整“已是最新”“自动检查频率”“官网手动下载”“APK 校验失败原因”等文案；至少同步 zh-CN/zh-TW/en/ko，`values-en-rXA` 如参与构建需按现有规则处理。 | 四语不缺键；无乱码。 |

### P1：统一 mobile 清单与发布链（按 `docs/六项目手机端OTA方案-20261219.md` §2 / `docs/ota-plan-easyssh-easyrdp-20261219.md` §2）

| 文件 | 共享 | 最小改动 | 验收点 |
|---|---|---|---|
| `crates/easyssh-android/src/ota_canon.rs` | 【共享：协议/发布脚本/测试】 | 新增 `easymobile-ota-v1` 解析与 `manifest.json` 原始字节 + `manifest.json.sig` 验签；字段含 `schema/generatedAt/platforms.android{appId,variants[]}`；variant 含 `version/versionCode/url/sha256/size/abi/minSdk/channel/minVersion/notes/publishedAt/rolloutPercent`；旧 V1 保持只读兼容至少 2 个版本。 | 新清单验签先于解析；缺字段/未知平台/ABI 不匹配/签名失败一律阻断；旧清单仍可读。 |
| `crates/easyssh-android/src/ota.rs` | 【共享：协议/桥】 | 按 `Build.SUPPORTED_ABIS` 选 variant；校验 `appId/abi/minSdk/channel`、`versionCode > current`、`version >= minVersion`、下载后 `size` 与 SHA-256；清单/包 URL 仅 HTTPS官方源。 | 多 ABI 选择正确；低于 minVersion 阻断；size 不符删除包；HTTPS 之外一律阻断。 |
| `scripts/android-ota-publish.ps1` | 【共享：发布/协议/产物校验】 | 从实际 APK 读取包名、versionName、versionCode、签名证书指纹（用现有 Android SDK 的 `aapt2`/`apksigner` 或可靠 ZIP/签名解析）；强制校验与输入参数及生产证书一致；并行生成新 `/ota/mobile/manifest.json` + `manifest.json.sig`（原始字节签名）并保留旧 `/ota/android/manifest.json`；BaseUrl 无默认占位；输出 APK SHA/大小。 | 错误 APK/调试证书/versionCode 不一致直接失败；新旧清单均可被对应客户端验证；同一版只签一次。 |
| `scripts/verify-version-l3.ps1`（或新增 `scripts/verify-android-ota.ps1`） | 【共享：发布门禁】 | Publish 阶段除版本外，再验 mobile manifest 签名、variant `sha256/size`、线上回读；检查 `Cache-Control: no-cache, must-revalidate`。 | 线上清单/APK/签名三方一致；缓存头实测通过；失败即阻断发布。 |
| `android/app/build.gradle.kts` | 【共享：构建/发布/版本】 | P0 不必改；清理/修正 `RELEASE_SIGNING_REQUIRED` 注释或显式加同义门禁保持真实行为；若采用 BuildConfig 注入期望证书指纹，则新增字段。版本 bump 只在发布任务做，避免并行修改。 | `assembleRelease` 缺材料必失败；`signingReport` 显示生产证书；无 debug 回落。 |
| `scripts/ota-embedded-pubkey-selftest.ps1` | 【共享：发布/安全】 | 若新增原始字节签名，补充新协议验签；该脚本读取私钥，应仅由发布机运行，CI 只跑公开可验证的验签/定标向量。 | 公钥、指纹与新签名协议一致；私钥不进入仓库/日志。 |

> 共享文件提醒：`MeScreen.kt`、`DataStoreSettings.kt`、`SshBridge.kt`、`OtaInstaller.kt`、`ota.rs`、`ota_canon.rs`、`android-ota-publish.ps1` 是主要冲突面。建议主会话按“协议/发布”和“Android UI/调度/安装校验”拆两条线，但 Rust 导出签名、错误码、设置 key 先定契约，再各自实现；最终由唯一收口者重跑 `build-rust.ps1` 与 release 构建。

---

## 4. 测试与验收建议

> 本轮未构建、未运行测试，以下为后续实施验收清单；命令中的构建/测试需在允许构建的会话执行。

| 层级 | 测试/检查 | 通过判据 |
|---|---|---|
| Rust 单测 | `crates/easyssh-android` 下运行 `cargo test --manifest-path crates/easyssh-android/Cargo.toml --lib`（或进入独立 crate 后 `cargo test --lib`） | 现有签验/版本/文件名测试全绿；新增：已是最新返回 `updateAvailable:false`、旧版本仍阻断安装、原始字节验签失败、未知字段篡改失败、`size` 不符、ABI/minSdk/minVersion 阻断、缺失 `.sig` 阻断。 |
| Rust 下载测试 | 用本地 mock HTTP（或测试替身）覆盖 404/500/超时/截断/Content-Length 不符/SHA 不符/正确包/已有摘要一致文件/`.part` 续传 | 任何失败不留下可安装 final 文件；验证“校验失败删除文件”；重复下载同摘要命中复用；续传后最终 SHA 必须一致。 |
| Kotlin/JVM 单测 | 新增 `android/app/src/test`，对 APK 解析/证书指纹比对/版本策略/策略节流做纯逻辑测试 | 包名不符、证书不符、versionCode 不符/降级、ABI 不匹配均失败；正确包通过；无 Android 设备也可测的逻辑全部可复跑。 |
| APK 构建与签名 | 在受控构建会话运行 `gradlew.bat assembleRelease`；构建前注入生产 `EASYSSH_*`；运行 `gradlew.bat signingReport` | `BUILD SUCCESSFUL`；release 证书指纹 `6616979d…c475`；缺环境变量时构建失败；APK ABI 仅含 arm64-v8a/armeabi-v7a；versionName/versionCode 与 `build.gradle.kts` 一致。 |
| 发布脚本 | 用样本 APK 跑 `scripts/android-ota-publish.ps1 -SelfTest`；再用正式/测试 APK 产出清单与 `.sig` 并回读 | 自检通过；JSON 字段与协议逐项匹配；manifest 原始字节签名可被内嵌公钥验证；APK SHA/大小与清单一致；错误包名/证书/versionCode 被阻断。 |
| 发布门禁 | 对 staging 或线上发布位跑版本/签名/哈希/缓存头校验 | manifest 版本、APK SHA/大小、签名三者一致；`Cache-Control: no-cache, must-revalidate` 实测存在；线上回读与本地发布物逐字节一致。 |
| UI/设置（真机前） | 新装、升级、最新版本、断网、验签失败、摘要失败、取消下载、未知来源授权关闭、授权后重试、返回页面、进程重建 | 新装默认官方地址；最新版本显示“已是最新”；所有失败显示具体原因和重试/官网入口；日志无敏感信息；设置持久化。 |
| 真机验收（需 CH-A 审批后单独窗口） | 当前线上版 → 测试渠道新包：检查→下载→SHA→系统安装确认→启动后版本核对；再测取消/关闭权限/错包拦下；测试后按项目规范收尾（force-stop、clear 数据、保留干净 APP） | 安装器实际拉起；版本升级成功且数据保留；错包/错证书在系统安装前被客户端拦下；无外网外呼；收尾记录完整。 |

**建议的回归优先级**：
1. 先验证“当前版本检查更新不报错、显示已是最新”。
2. 再验证“全新安装不填 URL 也能检查到线上最新”。
3. 再验证“安装前错证书/错包名/错 versionCode 被拦下”。
4. 最后验证自动检查节流与发布脚本新清单/旧清单双轨。

---

## 5. 明确排除项（未查 / 尚待确认 / 原因）

1. **未联网**：未请求 `https://easyssh.cn/ota/android/manifest.json`、`https://easyssh.cn/ota/mobile/manifest.json`、APK 下载 URL 或官网页面；因此**不确认当前线上版本、线上签名、响应头、缓存策略、CDN 状态**。文档中记录的线上值仅作为文档证据引用。
2. **未连真机/模拟器**：未执行 `adb`/`hdc`/安装器操作；本轮不对“真机能否安装、系统权限页实际行为、覆盖安装保留数据”作事实结论。
3. **未构建、未跑测试**：未运行 cargo/gradle、`-SelfTest` 或任何构建/测试命令；测试章节是建议，不代表本轮已通过。
4. **未运行 `apksigner`/`aapt` 复核 APK**：本地 APK 的包名、versionName/versionCode、签名证书指纹来自 `build.gradle.kts`、文档和文件哈希；本轮只复算了 APK/清单哈希并用内嵌公钥验证了本地 manifest 签名，未对 APK 签名块做字节级复核。
5. **未读取/打印私钥与 credentials 明文**：未读取 `keys/ota-ed25519.key`、keystore、credentials 或环境变量中的口令；未执行依赖私钥的 `ota-embedded-pubkey-selftest.ps1`。
6. **未检查 HarmonyOS 与 Windows 桌面 OTA 实现细节**：仅阅读方案文档中与 Android 共享的规范；不属于本任务范围。
7. **未做全仓级“不存在”结论**：关于“无自动检查/无重试/无官网入口”的结论限定在 `EasySSH/android/app/src/main/java/cn/easyssh/app` 的静态检索范围；未对生成代码、第三方库内部行为或所有隐藏资源做穷举。
8. **未修改其它文件**：本轮只写本报告 `EasySSH/docs/ota-m0-android-baseline-20261219.md`；未改源码、脚本、构建产物、配置或数据库。
