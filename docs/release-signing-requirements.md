# EasySSH 正式发布签名材料要求（release-signing-requirements）

> 权威文件名由 `android/app/build.gradle.kts` 的 `GradleException` 文案引用（`:44`）：缺材料时按此文档准备。
> **纪律：口令与私钥一律经环境变量注入，不入仓库、不入文档明文、不进日志。**
> **路径口径：keystore / OTA 私钥的实际存放位置由运维提供，本文档不写实际路径**（迁出项目树后路径会变，写死即失效）。

## 一、需要四类材料

| # | 材料 | 说明 | 谁持有 |
|---|---|---|---|
| 1 | **release keystore**（`.jks`） | 安卓签名私钥库；RSA2048 / SHA256withRSA；有效期 ≥ 10 年。丢失将无法覆盖升级 | 运维（发布机本地） |
| 2 | **keystore 口令**（storePassword） | 打开 keystore 的口令 | 运维（发布机环境变量） |
| 3 | **密钥别名 + 该别名口令**（keyAlias / keyPassword） | 别名形如 `easyssh-release`；keyPassword 可与 storePassword 不同 | 运维（发布机环境变量） |
| 4 | **OTA 签名私钥**（Ed25519） | 给 `manifest.json` 签名，公钥已内嵌双端 `ota.rs`；仅供发布机持有 | 运维（发布机本地） |

> 鸿蒙（HAP）正式包另需 AppGallery Connect 的发布证书 `.cer` / Profile `.p7b` / 私钥 `.p12` 及别名口令，注入方式同下（前缀 `EASYSSH_HARMONY_*`），同样由运维提供。

## 二、构建读取的四个环境变量（安卓）

| 环境变量 | 内容 |
|---|---|
| `EASYSSH_KEYSTORE_PATH` | release keystore 的绝对路径（**由运维提供**） |
| `EASYSSH_KEYSTORE_PASSWORD` | keystore 口令 |
| `EASYSSH_KEY_ALIAS` | 密钥别名 |
| `EASYSSH_KEY_PASSWORD` | 该别名密钥口令 |

注入示例（口令只进当前进程环境，不落盘、不回显）：

```powershell
$env:EASYSSH_KEYSTORE_PATH     = '<keystore 绝对路径，由运维提供>'
$env:EASYSSH_KEYSTORE_PASSWORD = (Read-Host -AsSecureString | ConvertFrom-SecureString -AsPlainText) # 或由运维注入
$env:EASYSSH_KEY_ALIAS         = '<别名>'
$env:EASYSSH_KEY_PASSWORD      = '<别名口令>'
cd android; .\gradlew.bat assembleRelease
```

## 三、缺失时的行为（硬失败，禁止回落）

`android/app/build.gradle.kts:42-45`：只要构建任务名含 `Release`，而四个变量任一缺失或 `EASYSSH_KEYSTORE_PATH` 指向的文件不存在，**直接 `throw GradleException`**（文案见 `:44`），构建立即失败。

```kotlin
// build.gradle.kts:41-46（原文关键行）
val releaseTaskRequested = gradle.startParameter.taskNames.any { it.contains("Release", ignoreCase = true) }
if (releaseTaskRequested && (ksPath == null || !file(ksPath).exists() || ksPassword == null || ksAlias == null || ksKeyPassword == null)) {
    throw GradleException("缺少生产签名材料：需设置 EASYSSH_KEYSTORE_PATH / ... ")
}
```

- **禁止回落 debug 签名**：正式发布链路上一律不得用 `debug.keystore` 签出的包充数；`signingConfigs.release` 中的 debug 兼容分支（`:52-60`）与 `buildTypes.release` 的选择逻辑（`:74`）**仅在非 Release 任务的 debug 构建/CI 烟测中可达**，Release 任务已由 `:42-45` 拦死。
- 判定「签名是否真生效」用 `gradlew signingReport`：release 变体必须显示 `Store` = 运维提供的 keystore 路径、`Alias` = 生产别名、证书指纹为生产指纹；指纹为 `AndroidDebugKey` 即视为**未生效**。

## 四、验收与备份

1. **验收**：`gradlew signingReport` 的 `Variant: release` 段 + `assembleRelease` 产出的 APK 路径/大小/时间三者记录在发布单；
2. **备份**：keystore 与 OTA 私钥至少两份（发布机一份 + 离线介质一份），备份位置由运维登记，**不写进本仓库**；
3. **轮换**：口令轮换后需重建签名材料与 OTA 清单，并同步更新发布单中的证书指纹。

## 五、迁移现状（2026-12-13）

- 原 `keys/` 目录中的三份发布材料已迁出项目树（目标位置由运维提供，见运维台账），项目树内保留原件待 LEAD 决定删除；
- 仓库 `.gitignore` 已排除 `keys/*.jks`、`keys/*.credentials.txt`、`ota-ed25519.key*`（`:54`/`:57`/`:93`），三份材料经 `git log --all` 与 `rev-list --all --objects` 双查**从未进入 git 历史**；
- 后续任何人不得把材料复制回项目树，也不得在文档/脚本里写死实际路径。
