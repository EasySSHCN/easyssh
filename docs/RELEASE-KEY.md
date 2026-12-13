# EasySSH 发布签名密钥记录（RELEASE-KEY）

> **警示：keystore 丢失 = 已发布版本永久无法覆盖升级。** 请勿删除、勿重置、勿重生成。

## 安卓（APK）

| 项 | 值 |
|---|---|
| keystore | `keys/easyssh-release.jks`（**不入库**，.gitignore 排除） |
| 别名 | `easyssh-release` |
| 算法 | RSA 2048 / SHA256withRSA |
| 有效期 | 9125 天（≈25 年） |
| **证书 SHA-256 指纹** | `66:16:97:9D:AF:2C:67:75:8C:64:B4:CD:B5:97:F0:75:4A:89:5B:70:2D:DA:47:4D:4F:E5:8A:8A:58:86:C4:75` |
| 有效期文本 | 自 2026-12-12 起 9125 天（≈25 年，至 2051-12-10 前后） |
| 口令 | 存 `keys/easyssh-release.credentials.txt`（不入库），并以环境变量注入构建 |

环境变量（构建时必须设置，缺失则 release 构建**直接失败**）：
`EASYSSH_KEYSTORE_PATH` / `EASYSSH_KEYSTORE_PASSWORD` / `EASYSSH_KEY_ALIAS` / `EASYSSH_KEY_PASSWORD`

## 备份

1. 仓库内备份：`dist/bak/keys-backup/`（本机）
2. 归档盘备份：`O:\EasySSH-keys\`（若归档盘不在线，须在恢复后立即补做）
3. 建议再留一份离线介质（LB 保管）

## OTA（安卓 + 鸿蒙，Ed25519 清单签名）

> 私钥**只**存 `keys/ota-ed25519.key`（`.gitignore` 的 `keys/ota-ed25519*` 排除，**永不入库**）。
> 本节只记录**公钥**与**指纹**（可公开，可进文档/发布说明）。

| 项 | 值 |
|---|---|
| 私钥文件 | `keys/ota-ed25519.key`（格式：`#` 注释行 + 单行 base64 的 32 字节种子，不入库） |
| 算法 | Ed25519（RFC 8032），纯 PowerShell 实现：`scripts/android-ota-publish.ps1` / `harmony-ota-publish.ps1` |
| **当前公钥 base64** | `8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I=` |
| **公钥 hex** | `f3fc33f86b358c1c365470f0802aec78e37586bfdc6cd357bd2cea05fc9bcfc2` |
| **SHA-256(公钥) 指纹** | `949e8a210e041e467a1b9d07e9e99a493ad25d785bb79e1ad3b02f64587b7322` |
| 指纹（前 16 hex，`pubkey_fingerprint` 口径） | `949e8a210e041e46` |
| 生成命令 | `scripts/android-ota-publish.ps1 -Keygen -KeyFile keys/ota-ed25519.key` |
| 轮换日期 | 2026-12-12（旧钥泄露后整体轮换，见下「轮换与弃用」） |

**内嵌位置（三端同值，缺一即 `OTA_SIG` 全量拒绝）**

| 端 | 文件:行 | 常量 |
|---|---|---|
| 安卓（Rust `so`，Kotlin 经 uniffi 消费） | `crates/easyssh-android/src/ota.rs:47` | `OTA_PUBKEY_B64` |
| 鸿蒙（Rust `so`，ArkTS 经 napi 消费） | `crates/easyssh-ohos/src/ota.rs:75` | `OTA_PUBKEY_B64` |
| 安卓 Kotlin 侧 | 无公钥常量（`OtaInstaller.kt:170` 的 `const val PUBKEY = "OTA_PUBKEY"` 是**错误码 token**，不是密钥）；改 Rust 后重出 `so` 即生效 | — |

> 桌面端（`essh-sign` / `updater.rs`）走独立密钥与独立协议，不在本节范围。

**轮换与弃用（2026-12-12）**

| 项 | 旧钥（**已弃用**） |
|---|---|
| 公钥 base64 | `dCXX0unDhXX380iOBX3F3QJwbNX/MO2ZrbXWgmRrAOY=` |
| 指纹（前 16 hex） | `3d71771fd557cf43` |
| 状态 | **作废（2026-12-12）**。曾随提交 `781bca9`（v5.3.2）进入 Gitee 远端（main/v4-dev/v5-dev 三支 HEAD 均为该提交），即**公开仓库 + raw 直链可取**，Gitee raw 另有缓存/按旧 SHA 可能长期可取 → 按**永久泄露**处置，不再复用。`3bda0e2` 已 `git rm --cached` 并加 `.gitignore`，但历史仍可检出。 |

**旧钥处置建议**：已轮换即视为"事实弃用"，新客户端只信新公钥；历史重写（`filter-repo` + force push）属可选加固项，
需与远端协作方确认后单独执行（会改写 `main/v4-dev/v5-dev` 全部提交 SHA）。不要因为"历史已重写"就重新启用旧钥。

**备份（本机）**：`dist/bak/keys-backup/`
- `ota-ed25519.key.NEW-20261212.ed25519.bak`（当前钥）
- `ota-ed25519.key.OLD-20261210-20261212-063935.bak`（旧钥，仅供取证，勿再用于签名）

**自检**：`scripts/ota-embedded-pubkey-selftest.ps1`

## 鸿蒙（HAP）

当前仅有 DevEco 调试证书（`~/.ohos/config/default_harmony_*.p12/.cer/.p7b`，alias=debugKey）。
**正式发布需华为 AppGallery 发布证书 + Profile**，材料未到位前：只出 `-unsigned-cert` 侧载包，**不得进 OTA 清单/应用市场**。

## 受影响版本区间（旧 OTA 公钥）

| 项 | 内容 |
|---|---|
| 引入提交 | `781bca9`（release: v5.3.2） |
| **受影响已发版本** | **v5.3.2**（该 tag 内嵌旧公钥 `dCXX0unD…`）；v5.3.0 / v5.3.1 的 `ota.rs` 无该常量（未启用内嵌验签）。远端现存 tag：v5.3.0 / v5.3.1 / v5.3.2 / v5.3.9 |
| 内部构建 | v5.3.3–v5.3.8 为内部 debug 构建（未打 tag、未对外发布），同源内嵌旧公钥 |
| 风险 | 凡内嵌旧公钥的客户端会**接受旧私钥签名的清单** → 掌握旧钥者可对这些客户端推送任意 OTA |
| 现状态 | 已轮换；**已安装旧版无法通过 OTA 自我修复**，只能由用户手动升级一次 |
| 防护 | **Rust 侧版本单调校验（2026-12-12 落地，纵深防御）**：验签成功后强制清单版本严格递增，否则 `OTA_VERSION|更新包版本不高于当前版本，已拒绝`。<br>· 安卓：`crates/easyssh-android/src/ota.rs::ensure_version_increasing`（`ota::check` 内、`fetch_and_verify` 之后调用）；当前版本由 Kotlin 传 `BuildConfig.VERSION_NAME/VERSION_CODE`（`SshBridge.otaCheck` → `MeScreen.kt` 调用点）。<br>· 鸿蒙：`crates/easyssh-ohos/src/ota.rs::ensure_version_increasing`（`ota_check` 内、`verify_manifest` 之后调用）；当前版本由 ArkTS `bundleManager` 实读传入（`Me.ets::checkUpdate`）。<br>· 判定：`versionCode` 优先（双方 > 0），清单无 `versionCode` 时退回 `version` 语义化比较。<br>· Kotlin 侧 `MeScreen.kt` 的 versionCode 比较保留为纯 UI 兜底（正常路径已被 Rust 前置拦截）。 |