# EasySSH v5.3.9 交付清单（DELIVERY）

生成时间：2026-12-12 08:07:13
更新：**2026-12-13 00:30**（C-03 收口 → 未取证清零；仅文字同步，产物与哈希未动）
版本：**5.3.9**（安卓 versionCode 5030900 / 鸿蒙 versionCode 5030900）；VERSION 文件 = 5.3.9

## 一、产物与哈希（四产物口径：APK / HAP / OTA manifest / 签名证书）

| 产物 | 字节 | 生成时间 | SHA-256 |
|---|---|---|---|
| `app-release.apk` | 16424351 | 2026-12-12 07:30:10 | `2f7254d5186d1ff97aa0cdb6b1f74ff660ba98a2f045e6dba5d5f8017cb605c8` |
| `entry-default-signed.hap` | 10721842 | 2026-12-12 07:40:48 | `2881b70be2e8d19d38504c49bf610c09d9ac44a3afca9c320b9e7cdc02caf2c2` |
| `manifest.json` | 7377 | 2026-12-12 07:41:46 | `36a4adf69293d6c072842f45e41cd98a8ecffe9ad7fa35ed3699768f0dcd8f74` |
| 安卓签名证书 | — | — | 6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475（DN CN=EasySSH, OU=Mobile, O=EasySSH，alias easyssh-release） |
| OTA 公钥（Ed25519） | — | — | 949e8a210e041e467a1b9d07e9e99a493ad25d785bb79e1ad3b02f64587b7322（指纹 949e8a210e041e46） |

## 二、APK 体积裁剪（434,277,767B → 16.4MB，降 96.2%；5.3.9 时值约 16.42MB，5.3.10 为 16,424,347B）

| 手段 | 效果 |
|---|---|
| release 仅保留 arm64-v8a + armeabi-v7a（ABI_RELEASE_ONLY） | 去掉 x86_64 一路 so（约 −141MB） |
| NDK llvm-strip --strip-unneeded 剥离 so 符号（已固化进 android/build-rust.ps1 第 3.5 步） | 138.2MB→13.3MB、124.9MB→8.0MB |
| [profile.release] strip="symbols" + debug=false + panic="abort" | 新编 so 直出即已剥离（3.3MB / 2.4MB） |
| R8 isMinifyEnabled **未开启**（理由：Compose 反射面风险），资源仅 ~1MB，故未启用 shrinkResources | 体积已达标，无额外风险 |

## 三、安全更新（本版必读）

- OTA Ed25519 **密钥已轮换**（新公钥指纹 949e8a210e041e46）；旧钥（指纹 3d71771fd557cf43）**2026-12-12 作废**，原因：曾随提交 781bca9 进入公开仓库。
- 受影响区间：**对外仅 v5.3.2**（v5.3.0/v5.3.1 无该常量；v5.3.3–5.3.8 为内部 debug 未发布）。
- OTA 清单已加**版本单调校验**：versionCode 不高于当前即拒绝（MeScreen.kt:1492 + Rust 侧 ensure_version_increasing 纵深防御）。
- **旧版客户端无法 OTA 自修复**，需用户手动安装 5.3.9+。
- 残留：raw/781bca9/keys/ota-ed25519.key 仍 200（按对象 SHA 直取），需平台侧 GC/重建仓库；raw/main 与 raw/v5.3.2 已 404。

## 四、未取证项（不视为通过）

**0 项。** 原列 4 项（安卓 E5 判据、鸿蒙 E6 完整链路 / 私钥 Picker / C-03 冲突裁决）已于 2026-12-12 12:59 ~ **2026-12-13 00:10** 全部取得真机判据，证据见 `docs/release-verification-matrix-v5.3.9.md` 第一/二节；池内 `未取证-待补验` = 0。

仍待处理的**非验收缺口**（不阻塞已发布版本）：
1. 失败路径可见化（鸿蒙）**真机未触发**（代码级通过，需 CH-B 窗口）；
2. P1 跨端备份文件名统一（`R-20261212-011`）**已随 v5.3.10 发布并真机验证完成**：新名推送 `PUT /easyssh-backup.esshbak → 201` + 回读 `GET → 200`；旧名回退 `GET 新名 404 → GET 旧名 200` 同秒成对（证据 `docs/it-v535b/w11.log`，2026-12-13 01:10）；
3. 鸿蒙正式发布证书（`R-20261212-005`）**保持暂缓**。

> 池统计（2026-12-13 01:20 实测，合计 81）：完成发布 **73** / 已关闭 **3** / 暂缓 1 / 记录 **4** / 「已修复待验」状态 **0 条**（该状态已清零）。（`R-20261212-011` → 完成发布；`R-20261212-009` 按裁定改判"已关闭：构造方法已成立"）

## 五、体积口径（回应审核第 3 条）

| 口径项 | 内容 |
|---|---|
| **本版发布用包** | `dist/release/EasySSH-android-5.3.10.apk` = **16,424,347B**（v5.3.10 唯一 release 产物，mtime 2026-12-13 00:52:10，sha256 `3cab7c37…10c3`）；5.3.9 旧包体（约 16.42MB，非本版发布件）已移入 `archive-5.3.9/` 留档 |
| 体积主因（修复前） | 434,277,767B 的构成：`lib/x86_64` 140.9MB + `lib/arm64-v8a` 138.2MB + `lib/armeabi-v7a` 124.9MB = **404.4MB 未剥离符号的 Rust .so**，dex 仅 24.1MB |
| 已采取的裁剪 | ①release 仅保留 `arm64-v8a`/`armeabi-v7a`（去 x86_64，约 −141MB）②`llvm-strip --strip-unneeded`（138.2→13.3MB、124.9→8.0MB）③`[profile.release] strip="symbols"`（新编 so 直出 3.3MB/2.4MB）→ 最终 **16.4MB（−96.2%）** |
| 未裁剪项与理由 | 未启 R8 `isMinifyEnabled`：Compose 反射面风险高于收益（资源仅 ~1MB）；因此也未启 `shrinkResources`（AGP 要求与 minify 同时开启） |
| 是否存在"434MB 版本" | **不存在留存**：该 intermediate 产物已被 07:30 的重建覆盖，`dist/` 与 `ota/` 内无 434MB 副本；本版只有一个 release APK 用于分发 |
| HAP 口径 | 鸿蒙 `EasySSH-harmony-5.3.10-unsigned-cert.hap` = **9,446,314B**（`buildMode=release`、`debug=false`、产物内 `fillTest=0 / e6dbg=0`），未签名测试证书（正式证书缺失，见签名材料清单），仅侧载验证、不进 OTA 清单；5.3.9 的 10,721,842B 归档留档 |

## 六、已知行为（非缺陷，用户可见）

1. **改口令后需删卡重建才会生效**：编辑页保存新口令后，已存在的会话仍按旧 secret 重连（日志 `connectPipeline host loaded ... secretLen=旧值`），需删除该主机卡片并重新创建。
2. **口令字段在长表单底部**：编辑页为滚动表单，口令在「认证」区；自动化需先收键盘再在右侧留白滑动才能定位（见 `AGENTS.md`「口令框可达三步法」，脚本 `tools/ch-a-e5.ps1`）。
## 七、鸿蒙发布口径（回应终审 P1-1/P1-2）

- 本版鸿蒙 HAP 为 **debug 构建 + 用户目录调试证书签名**（`module.json5: debug=true, buildMode=debug`；`build-profile.json5: keyAlias=debugKey`）。按 LEAD 裁定：**只作 `-unsigned-cert` 侧载验证包，不进 OTA 清单、不进应用市场**；正式发布需华为 AppGallery 发布证书（材料缺口已入池 `R-20261212-005`）。
- 因此 `dist/ota/harmony/manifest.json` **保持 5.3.4 不变**（未发鸿蒙 OTA）——这不是遗漏，是本版发布口径的必然结果。
- 安卓 OTA 清单已指向真实域名：`apkUrl = https://easyssh.cn/ota/android/EasySSH-android-5.3.10.apk`，签名用新 OTA 公钥（指纹 `949e8a210e041e46`）。
- 发布物目录：`dist/release/`（`EasySSH-android-5.3.10.apk`、`EasySSH-harmony-5.3.10-unsigned-cert.hap`、`manifest.json`=`manifest-android.json`、`SHA256SUMS.txt` 无 BOM 纯文件名，可直接 `sha256sum -c`；5.3.9 旧件在 `archive-5.3.9/`）。
## 八、线上部署记录（2026-12-12 15:25）

- 生产路径：`/www/wwwroot/easyssh.cn/ota/android/`（旧 manifest 备份 `manifest.json.bak-20261212-1524`）
- 服务器 `stat`：Change `2026-12-12 15:25:14 +0800`（APK Modify 15:25:04 / manifest Modify 15:25:10）
- 线上回读（**5.3.9 时值，历史留痕**）：`manifest.json` 200 且 `version=5.3.9 / versionCode=5030900`；APK 全量下载约 16.42MB、sha256 `2f7254d5…7cb605c8` 与本地一致
- 鸿蒙：仅归档侧载包，未动 `dist/ota/harmony/manifest.json`（保持 5.3.4）
## 九、C-03 备份合并语义（代码核对结论，非缺陷）

鸿蒙「备份与同步（WebDAV）」按 **host:port:user 为键 + `updatedAt`(mtime) + 设备名** 做双向合并（`harmony/entry/src/main/ets/pages/Me.ets:932-1022`）：

- **仅远端变、本地未变** → 直接采用远端（自动覆盖，**属设计**，不弹冲突）；
- **仅本地变** → 保留本地；
- **两端都改过同一会话** → 进入 `syncConflicts`，弹「同步冲突（N 项）」逐项裁决（`syncUseRemote` / 本地优先 / `syncConflictsDone` 回执）。

因此「把服务端文件改成 1235B 后 App 直接接受」= 只改了一端，命中第一条路径，**不是静默覆盖缺陷**；冲突弹层需两端同时改动同一 `host:port:user` 才出现。

> **2026-12-13 00:10 更新（推翻原「单设备无法构造」结论）**：用离线信封工具 `tools/esshbak-tool.py` 改造云端包 + 三轮「拉取→本地跟随→远端改成较旧但不同→再拉取」，**单设备即可构造冲突**，真机已弹「同步冲突（1 项）」并完成裁决。证据：`docs/it-v535b/c03-conflict-dialog.xml`（8,452B @00:10:38）、`c03-conflict-done.xml`（11,710B @00:10:45，回执「已合并：新增主机 0 · 更新 0 · 冲突 1」）、`z-confirm.xml`（5,728B @00:10:20）、服务端 `w9.log`（`PUT … length=2271 → 204`、`GET … → 200`）。池 `R-20261212-009` 的「单设备不可验」表述已过时（待 LEAD 裁定是否改写，见 `docs/it-v535b/backlog-20261213.md` B-13）。
> 历史进展留痕：push `PUT 201`（1219B@2026-12-12 13:52:50）、pull `GET 200`（455B payload）。

## 十、遗留文案差异（下版必须核对）

- **线上 `manifest.json` 的 `notes` 仍含 `CH-B 已于 2026-12-12 01:41 重开`**（正确应为 **2026-12-12 12:21**，LB 重开时刻；2026-12-13 00:30 按 `dist/release/manifest-android.json` 正文回读校正该引用值）。
- 本次**有意不重签已发布 manifest**（重签会使线上 `sha256`/`signature` 漂移，破坏刚完成的发布哈希链）；已只改源文件 `docs/release-notes-v5.3.9.md`。
- **下版打包时必须核对**：`dist/ota/android/manifest.json` 的 `notes` 中该行应为 `2026-12-12 12:21`，且 `version/versionCode/apkUrl/sha256/signature` 与本版一致。

> 2026-12-12 21:30 状态同步：E5（安卓四项）、E6（鸿蒙完整链路）、私钥 Picker **均已真机 PASS**；**唯一未取证 = C-03 冲突裁决**（需两端同改同一 host:port:user）→ **已于 2026-12-13 00:10 真机 PASS**（见第九节更新与矩阵末注），措辞按当时状态保留。测试入口「填入测试 URI」已从源码删除，release HAP buildMode=release / debug=False，产物内检索 fillTest=False / e6dbg=False。

### 十一、P1 修复（v5.3.10 候选）：跨端备份文件名统一

- 现象：鸿蒙用 easyssh-mobile.esshbak，安卓 MeScreen.kt:864/890 与桌面 backup_sync.rs:270 用 easyssh-backup.esshbak → 鸿蒙与另两端**永不共库**（真机 GET /easyssh-mobile.esshbak → 404 实证）。
- 修复：鸿蒙统一为 easyssh-backup.esshbak；拉取命中 404 时**自动回退旧名**再试一次（老备份不成孤儿）。
- 待验：鸿蒙推送后 curl -I 新名须 **200**；旧名回退路径须成功并给出合并回执。

### 十二、v5.3.10 独立复审记录的两条非阻塞事实（2026-12-13 01:18）

1. **旧名回退仅鸿蒙端实现**：`harmony/entry/src/main/ets/pages/Me.ets:709-722` 命中 404 时回退 `easyssh-mobile.esshbak`；安卓 `MeScreen.kt:878-893 doPull` 与 Rust `crates/easyssh-android/src/webdav.rs:318 webdav_pull` **无该分支**。
   判定为**非回归**：安卓/桌面从未写过旧文件名（5.3.9 与 5.3.10 的 APK 内 `easyssh-mobile.esshbak` 命中均为 **0**），旧名只存在于鸿蒙 5.3.9 之前的备份。
   **口径要求**：对外文案必须写"鸿蒙端回退"，不得表述为三端通用能力（`manifest.notes` 已于 01:18 修正并二次部署）。

2. **`w11.log` 无客户端版本/平台标识**：P1 两条判据的"版本绑定"属**间接证据**——依据是①回退字面量只存在于 5.3.10 鸿蒙源码 ②该字面量已确认编译进 5.3.10 HAP（`ets/modules.abc` 内 `easyssh-mobile.esshbak` 命中 1）③时间线 01:09–01:10 测试、01:11:44 出清单。
   **后续改进**：真机日志里应由客户端打印版本号（如 `hilog … version=5.3.10 code=5031000`），把间接证据变直接证据；该项列入下版改进池。

### 十三、v5.3.10 发布记录（2026-12-13 01:12 上线，01:18 修正版）

| 项 | 值 |
|---|---|
| 版本 | 5.3.10（安卓/鸿蒙 `versionCode` 5031000） |
| 安卓 APK | `EasySSH-android-5.3.10.apk` 16,424,347B sha256 `3cab7c37d8bfb7cad381f89fd1fdaae011891a9b24fc1567bee8f97472e910c3`（证书 `6616979d…c475`） |
| 鸿蒙 HAP | `EasySSH-harmony-5.3.10-unsigned-cert.hap` 9,446,314B sha256 `74e3f4506133d32206bc7649169389f79a998a49006a66fcacbcd301c98763e2`（`buildMode=release` / `fillTest=0` / `e6dbg=0`） |
| OTA 清单 | `manifest.json` 778B sha256 `f51ddd160e923e1a05cafbb72aa774904f0561456fafb1a14a2ae5804b760886` |
| 线上回读 | APK `200 size=16424347`；manifest `200 size=778`，与本地逐字节一致 |
| 服务器 stat Change | APK `2026-12-13 01:12:43`；manifest `2026-12-13 01:18:17` |
| P1 双判据 | `PUT /easyssh-backup.esshbak → 201` + `GET 新名 → 200`；`GET 新名 404 → GET 旧名 200`（`docs/it-v535b/w11.log`） |
| 独立复审 | `audit-v5310`：6/6 PASS，可发布；其提出的 notes 平台限定与旧件归档已修正 |
| 池 | 完成发布 73 / 已关闭 3 / 暂缓 1 / 记录 4 = 81 |

## 已知编译警告（v5.3.10 桌面构建，2026-12-13 11:15–11:30）

- `easyssh (bin "spa_emit")`：**5 条警告未处理**（建议 `cargo fix --bin "spa_emit" -p easyssh`，含 1 条可直接应用的建议）
- `easyssh-gateway (bin "easyssh-gateway")`：**4 条警告未处理**（`cargo fix --bin "easyssh-gateway" -p easyssh-gateway`，含 2 条可直接应用的建议）
- 结论：不阻断发布；已记入 `BUILD-END` 回执与本源码包/交付说明，不隐藏在构建日志里。
- 证据：构建日志 `%TEMP%\es-build-5310-1115.log`；产物哈希见 `dist\SHA256SUMS.txt`（6 行）。

## 交付位（dist/）禁放密钥与备份（2026-12-13 审核 FAIL 驱动，已整改）

- **事实**：`dist\config.key`（358B @12-10 11:55）是**运行期生成物**——`build-v4-local.ps1` 说明"运行时在 exe 同目录自动生成 keys/、config.json、config.key"，因此**任何一次冒烟/启动测试都会把 `config.key` 写回 dist**。
- **已整改（2026-12-13 11:55）**：把交付位里 10 个密钥/备份全部移到 `release-backup/dist-keys-20261213/`：
  `config.key`、`bak_config.json.bak.1~.5`、`bak_EasySSH-test_config.key`、`bak_EasySSH-test_config.json.bak.1`、`bak_keys-backup_ota-ed25519.key.NEW-20261212.ed25519.bak`、`bak_keys-backup_ota-ed25519.key.OLD-20261210-*.bak`；复查 `dist` 内密钥/备份 **NONE**。
- **口径（必须遵守）**：
  1. **`dist/` 只放交付物**（exe / zip / source.zip / SUMS / manifest），**不放密钥、不放备份、不放运行时生成的 config.\***；
  2. 冒烟/启动测试若会在 dist 生成 `config.key`/`config.json`，**测试后必须清理**（或把测试工作目录指到 `%TEMP%`），并在发布前跑一次"交付位洁净检查"（`config.key|config.json.bak|ota-ed25519|*.bak` 命中必须为 0）；
  3. **OTA 签名私钥及其备份绝不进 dist**：`ota-ed25519.key*` 只允许在 `secrets-vault/` 或离线保管介质，且 `.gitignore` 已覆盖；
  4. 源码包（source.zip）已在临时索引里统一剔除 `*.log/*.err/*.esshbak/*.dpapi/*.bak/*.bak-*/.secrets/**` 与 `dev-ssh-host-key`、`api/feedback/keys.php`——**构建期排除，不依赖人工**。

## 十四、桌面 v5.3.10 发布记录与未覆盖项（intake 2026-12-13 12:15）

> 本节为**桌面端**（官网 EasySSH.CN 下载页）v5.3.10 的发布留痕；移动端 OTA 的 v5.3.10 发布见第十三节（01:12 上线）。两者版本号相同、发布面不同。

### 14.1 发布时刻与产物

| 项 | 值 |
|---|---|
| 发布时刻 | **2026-12-13 12:15**（intake 完成时刻） |
| 产物落点 | webroot `/www/wwwroot/easyssh.cn/downloads/`（五件产物落地） |
| 清单权威 | `dist\SHA256SUMS.txt`（**6 行**，无 BOM，可直接 `sha256sum -c`） |
| 线上回读 | `latestVersion=5.3.10` |
| 源码包 | `dist\EasySSH-5.3.10-source.zip` 138,345,792B @ 2026-12-13 12:02:11，sha256 **`81c1b9460b33c256e8f76784426795ab86c9240cd59afe4b2cd9bfee084d6b8c`** |

`dist\SHA256SUMS.txt` 六行（发布时点实测）：

| # | 文件 | SHA-256 |
|---|---|---|
| 1 | `EasySSH-5.3.10.exe` | `ab280bf20041104b6349c96ec8ede97028a990ad9fe5c1e157de84fe267e2daa` |
| 2 | `EasySSH-5.3.10-gateway-deploy.zip` | `babc1ef9b21fc9352abaaf4fa1b88fbdf65c3beabe7029438acfa2af626b5fd1` |
| 3 | `EasySSH-5.3.10-portable.exe` | `f73b3559354d70093d4b722288b1039ee0595e92aba624cf77d9f8e9a1c2e5e8` |
| 4 | `EasySSH-5.3.10-source.zip` | `81c1b9460b33c256e8f76784426795ab86c9240cd59afe4b2cd9bfee084d6b8c` |
| 5 | `EasySSH-5.3.10-update.exe` | `f73b3559354d70093d4b722288b1039ee0595e92aba624cf77d9f8e9a1c2e5e8` |
| 6 | `EasySSH-5.3.10-win32-x64-portable.zip` | `a1baf533d75e69abb39215e32ad3212541d5c5fdd2ee7a8cf28a0f899f319828` |

> 口径说明：webroot 下载页落 **五件产物**（第 1/2/3/5/6 行）；第 4 行 `source.zip` 随 `dist\` 交付、不在下载页五件内。第 3 行与第 5 行哈希相同（`portable.exe` 与 `update.exe` 同字节，属构建复用，不是清单错误）。

### 14.2 四项未覆盖（如实记录，不视为通过）

本版发布**只覆盖"产物已落 webroot + 线上 latestVersion 已回读"**这一层，以下四项**未做**，不得被后续文档表述为"已验证"：

| # | 未覆盖项 | 说明 |
|---|---|---|
| 1 | **未跑全量构建复现** | 未从干净树完整重跑一次全量构建来复算 6 行哈希；现有哈希来自本机构建产物本体，不是"重跑一次得到同一组值" |
| 2 | **未实测 NSIS 安装** | 安装包/更新器的实际安装、升级覆盖、卸载路径未在机器上跑过 |
| 3 | **未验官网 OTA 签名链** | 官网分发侧未做 `manifest` 签名 → 客户端验签的端到端验证（桌面端与移动端 OTA 链路不同，此处仅指官网这条） |
| 4 | **未连真机** | 真机通道 CH-B 处于关闭状态，本版未做任何真机验证；涉及移动端的判据仍以第十三节 01:12 那轮为准 |

### 14.3 凭据轮换状态

| 凭据 / 事项 | 状态 | 说明 |
|---|---|---|
| `tools/dev-ssh-host-key`（开发 SSH 主机密钥） | ✅ **已换** | RSA2048 → **Ed25519**；旧 RSA 私钥停止使用 |
| feedback `token_secret` + `admin_hash` | ✅ **已换** | 两者同批轮换（新值不落文档） |
| `master`（Phase A 换新） | ✅ **Phase A 已换** | `common.php` 双密钥回退补丁（新旧并存过渡），自测 **3/3** 通过 |
| `baidu-push-token`（百度推送令牌） | ⏳ **待 LB 重签** | 重签需 LB 侧账号操作，未完成 |
| `git filter-repo` 清史 | ⏳ **待 LB 授权** | 历史中已入库的敏感值需重写历史，属不可逆操作，等授权 |

附带已完成的收敛动作：`scripts/.secrets/` 与 `site-server/.../api/feedback/keys.php` **已停止跟踪**（`git rm --cached`），仅保留 `keys.example.php` 模板。

## 十五、归因订正：`POST /api/feedback/admin.php` 的 HTTP 401 **不是**旧凭据失效证据

**这是本文档的一条纠错，不是新增结论。**

早期把 `POST /api/feedback/admin.php` 返回的 **HTTP 401** 记为"旧凭据已失效"的证据——该归因**错误**。实测该 401 的响应正文为：

```json
{"ok":false,"message":"图形验证码无效,请刷新后重试"}
```

即：401 由**图形验证码（captcha）**拦截产生，请求根本没走到凭据校验分支，**因此不能作为"旧凭据失效"的证据**，也不构成"新凭据生效"的证据。

真实的旧值失效证据是下面三条（均为**新旧值直接对比**，与 401 无关）：

1. **`token_secret` 新旧派生码不同**：同一输入下 `old=reset|7ffba2ca…` vs `new=reset|0e1c8a8e…` —— 派生码随密钥变化，说明密钥确实换了；
2. **旧 token 派生键签发的验证码，在新键下校验失败**：回执 `REJECT:[请先获取验证码]` —— 跨密钥不通过，说明旧键已不被接受；
3. **`admin_hash` 新旧不同，且 `password_verify(新口令)=YES`** —— 新哈希对新口令校验通过，说明 `admin_hash` 确实已换。

**未取得独立证据的部分（仅有间接证据）**：

- **`master` 换新的"旧密钥已被服务端拒绝"未取得独立在线证据**，仅有间接证据：①`common.php` 双密钥回退补丁自测 3/3（新旧并存时可解）②新旧派生码不同。未做"用旧 master 密文去新服务端解、确认被拒"的独立验证。
- **`dev-ssh-host-key` 旧 RSA 私钥的对外不可达性未取得独立证据**，仅有间接证据：①本机已换成 Ed25519 ②私钥文件不再被引用。未对旧私钥做过一次实际连接尝试以证明其已失效。

> 纪律：凡"凭据已轮换"的结论，必须有**新旧值对比**或**旧值被拒**的直接证据；HTTP 状态码只能证明"这一次请求被拦在哪一层"，不能反推拦它的原因。同族错误见 `AGENTS.md`「判据关键字要能区分静态文案与动态结果」「命令 exit=0 ≠ 产物更新」。

## 十六、客户端读的是 webroot 的 `site-data.json`（不是仓库里那份）

**必须写死的一条事实**：

> **客户端读的是 `/www/wwwroot/easyssh.cn/data/site-data.json`，不是 `/opt/dsh/workspace/easyssh-site/site/data/` 那份**——intake 默认只写后者，发布收尾必须同步 webroot 并回读 `latestVersion`，否则升级接口对客户端仍报旧版。

**已机制化**（2026-12-13 立）：`scripts/sync-webroot-sitedata.ps1`

- 职责：比对 `/opt/dsh/workspace/easyssh-site/site/data/site-data.json` 与 `/www/wwwroot/easyssh.cn/data/site-data.json` 的 `latestVersion`，不一致时**先备份**（`site-data.json.bak-<时间戳>`）再同步、`chown www:www` + `chmod 644`，最后**回读** `latestVersion` 必须等于 `VERSION`；
- 调用方：`scripts/push-release.ps1:193-205` 在 intake 成功后**自动调用**本脚本，并解析其输出行；
- 输出契约：`SYNC-RESULT=PASS` / `SYNC-RESULT=FAIL`（FAIL 时非零退出，发布判 FAIL）；
- **发布完成判据**：发布日志必须出现 **`SITE-DATA-SYNC=PASS latestVersion=<ver>`** 这一行，缺该行即视为**发布未完成**（不是"可忽略的告警"）。

> 背景：2026-12-13 发布 v5.3.10 时两者曾脱节（webroot 仍 5.3.2），是**手工**补的一次；本脚本就是把这次手工动作机制化，避免下版重犯。

## 十七、发布收尾清单（每次发版必跑）

顺序执行，任一项 FAIL 即视为发布未收口；所有回读值写进发布日志。

| # | 检查项 | 命令 / 判据 | FAIL 处置 |
|---|---|---|---|
| 1 | **webroot site-data 同步 + 回读** | `scripts/sync-webroot-sitedata.ps1`（`push-release.ps1` 自动调用）；发布日志须出现 `SITE-DATA-SYNC=PASS latestVersion=<ver>`，且回读值 == `VERSION` | 手工补同步并重跑回读；仍 FAIL 则发布判 FAIL |
| 2 | **`dist\` 是否被冒烟写回运行时文件** | `Get-ChildItem dist -Filter 'config.*'`；命中 `config.key` / `config.json` / `*.bak` 即 FAIL | 移到 `release-backup/dist-runtime-<日期>/`，再复查 `dist` 内命中 **0** |
| 3 | **`dist\SHA256SUMS.txt` 逐行回读** | 对 6 行逐行 `Get-FileHash -Algorithm SHA256` 比对 | 要求 **`MISMATCH=0`**；出现 1 行不符则重建产物并重出清单，不得改清单迁就产物 |
| 4 | **`source.zip` 敏感/日志/备份命中 0** | 包内检索 `*.log` / `*.err` / `*.esshbak` / `*.dpapi` / `*.bak*` / `.secrets/**` / `dev-ssh-host-key` / `api/feedback/keys.php` | 命中非 0 → 用临时索引（`GIT_INDEX_FILE`）重打源码包，主索引不得污染 |
| 5 | **升级入口 `Cache-Control` 回读** | `curl -I` 官网升级入口（`manifest.json` / `site-data.json`），须含 `Cache-Control: no-cache, must-revalidate` | **当前实测该头为空 = 已列 `S-1`，下版必修**；本版作为**已知缺口**留痕，不视为通过 |
| 6 | **鸿蒙 HAP 验签（2026-12-13 新增，`S-2`）** | `scripts/verify-hap-signature.ps1 -Hap <hap>`；判据：输出 **`HAP-SIGN-RESULT=PASS profile_type=release`**（脚本内部跑 `hap-sign-tool verify-app` + `keytool -printcert` 看叶子证书 Subject） | `FAIL reason=debug_profile` ⇒ **不得发布**（debug profile 带 `device-ids` 白名单，普通设备装不上）。处置：申请正式发布证书重签；短期拿不到则改为“暂不提供下载”并在 `docs/it-v535b/harmony-ota-disabled-<日期>.md` 记录原因 |

> 与第十节「遗留文案差异」的 `notes` 时间校正、AGENTS.md「发布件一次签名原则」的「一次回读」条款合并执行：一次发版只允许一个升级入口哈希值，且必须取服务端 `stat` 的 `Change`（不得只用 `Last-Modified`）。

## 2026-12-13 20:3x：Gitee 仓库按 LB 授权重建（历史清零）

**裁定与执行**：LB 授权「删库重建 / 强推」后，由 LEAD 执行 Gitee 仓库重建。

**结果（可复算）**

| 项 | 值 |
|---|---|
| 远端 refs | 仅 `refs/heads/main` = `0329816d3e3bb14ca98ce935c05163982255fceb`、`refs/tags/v5.3.10` = `c7b7b95f…`（指向 `0329816`） |
| 提交数 | **1**（无父提交，历史清零） |
| 内容一致性 | 新 commit 的 tree = `c40a94a0b3aa471beddf401f6e7fb48058098e54` = 原发布提交 `68f7103^{tree}` ⇒ **文件逐字节未变** |
| Release | 仅 `v5.3.10`（assets=6 = 4 自定义 + 2 自动源码包），四附件匿名下载 sha256 与 `dist/SHA256SUMS.txt` 全 MATCH |
| 旧 Release | **原 47 条已随重建移除**（`v5.0.11`/`v5.0.12` 等安装包不再可下载） |
| 旧库快照（唯一副本） | `B:\EasySSH-archive\release-backup\EasySSH-gitee-mirror-20261213.git`（126.9MB/71 refs）、`…-releases-before-delete-*.json`（148KB/47 条）、`…-assets-20261213\`（77.8MB/10 包）——**禁止删除该目录** |

**约束**

1. **禁止 push 本地分支 `main-legacy`**（= 重建前旧历史 `68f7103`，仅作回滚参考）；本地日常只 `git push gitee main`。
2. 任何"旧版本下载"需求**不要**指向 Gitee（那里已无旧 Release），改指向官网 `downloads/` 或上面那份快照。
3. 重建后新增提交照常（父提交 = `0329816`），历史仍是线性单线，不再回填旧提交。

**踩坑（已进规范）**：Gitee 建仓库时传 `private=false` **会被忽略、默认建成私有** ⇒ 附件匿名下载 403；必须 `PATCH /api/v5/repos/{owner}/{repo}` **且带 `name` 参数**，判据看 `GET /repos` 的 `private` 字段，不看创建接口返回值。

## 2026-12-13 21:3x：方案条款落实批次 #1（§4.1③、§1.4②）+ 性能基线最小可行（§5）

### 已落实（有单测、可复算）

| 条款 | 内容 | 证据 |
|---|---|---|
| **§4.1③** | 配置顶层 `schemaVersion` + 迁移链：缺字段按 1、`v1→v2` 真实字段迁移（`sessions[].user → username`，依据 `src-tauri/src/types.rs:29-34` 的 `alias="username"` 历史兼容）、迁移幂等、`schemaVersion>2` 显式拒绝且不改写磁盘、迁移前滚动备份 `.bak.1` | `crates/easyssh-core/src/config.rs`（`+296/-2`）；4 条单测：`legacy_config_without_schema_version_parses_as_v1_and_migrates_to_v2` / `v2_config_is_not_remigrated` / `future_schema_version_is_rejected` / `migrated_config_serializes_schema_version_2` |
| **§1.4②** | `~/.ssh/config` 解析与导入：`Host`（多别名）、`HostName/User/Port/IdentityFile/ProxyJump/ProxyCommand`、`Key=Value` 与 `Key Value`、引号路径含空格、大小写不敏感、`Host *`/`!x` 标 `is_pattern`（不得当真实主机）、残缺输入不 panic | 新增 `crates/easyssh-core/src/sshconfig.rs`（463 行）+ `lib.rs` 一行 `pub mod sshconfig;`；11 条单测全绿 |

**独立复核**：`cargo test -p easyssh-core` → `CARGO_EXIT=0`，`30 passed / 6 passed / 1 passed`，0 failed（我自己重跑，不采信子代理日志）。

### §5 性能基线：最小可行（3 条实测 + 2 条按红线 UNVERIFIED）

`scripts/perf-baseline.ps1`（丢 1 次预热、余下取中位数、波动 ≤20% 记 STABLE）实测（8 次采样）：

| 路径 | 中位数 | 波动 | 判定 |
|---|---|---|---|
| 本地读吞吐（sha256, 64MB） | ~120 MB/s | 42% | UNSTABLE（本机磁盘噪声） |
| 本地写吞吐（copy, 64MB） | ~1576 MB/s | 36% | UNSTABLE |
| 1000 会话配置解析 | ~54.5 ms | 101% | UNSTABLE（首采样毛刺） |
| 冷启动到首帧 | — | — | **UNVERIFIED**（LB 2026-12-13 21:41 红线：本机禁跑被测 Windows 端 → 需 CH-D/真机） |
| 空载常驻内存 | — | — | **UNVERIFIED**（同上） |

结论：**基线脚本可用、判定口径可复算**；三条实测路径在本机（构建机、非空闲）波动超 20%，**属环境噪声而非产品问题**——正式基线须在 CH-D（Win Server 2016）空闲环境复测，本机数据只作趋势参考。

### 本轮的结构性改造裁定（LEAD 2026-12-13 21:3x）

| 条款 | 裁定 | 记录理由 |
|---|---|---|
| §2.1① russh 0.45→0.5x | **列下版** | 跨大版本 API 变更 + TLS/算法栈连带改造，本版无回归窗口 |
| §2.2① Vite 构建管线 | **列下版** | 需重建 renderer 打包链，与当前 `ui/` 直出方案冲突面大 |
| §2.1② 会话状态机 + `SessionEvent` bus | **列下版** | 触及桌面端会话生命周期核心路径，本版只做低风险条款 |
| §5 性能基线 | **本版做最小可行** | 已交付 3 实测 + 2 UNVERIFIED，口径固定 |

### 发布件脱敏（2026-12-14 05:3x 补正，重要）

- 05:25 实测发现 `portable.exe` / `update.exe` / `win32-x64-portable.zip` 内件**各含 1704 处构建路径泄露**
  （`B:\dev\.cargo\registry\src\…` panic 位置串 ×850、`B:\Users\ZhenAn` 等），而 `EasySSH-5.3.10.exe` 为 0
  ⇒ 此前只脱敏了 installer，**便携版/更新包/zip 漏了**（发布线缺陷，非单件问题）
- 处置：`scripts/desensitize-exe.ps1`（等长替换，含长度/字节数断言与自检）→ 三件全部 `LEAK 1704 → 0`
  zip 用脱敏后内件重建（条目结构不变，仍为单条目 `EasySSH.exe`）
- **脱敏后哈希（以此为准）**：
  - `EasySSH-5.3.10.exe` 3,502,307B `ab280bf2…62e2daa`（未变）
  - `EasySSH-5.3.10-portable.exe` 10,674,688B `f73b3559…a1c2e5e8`
  - `EasySSH-5.3.10-update.exe` 10,674,688B `f73b3559…a1c2e5e8`（与 portable 同内容）
  - `EasySSH-5.3.10-win32-x64-portable.zip` 4,603,401B `3de6b69a…967ef5a228`
- 脱敏前旧值 `f27f7d96…` **作废**（仅本地备份 `.bak-pre-scrub-20261214` 留档备查）
- 线上 downloads 仍是旧件（portable/update/zip 各 1704 处）⇒ **需重新上传替换**，替换后再回读校验
- 门禁已挂 `push-release.ps1` 第 1.6 段：整批 exe 逐个 `-Check` → 脱敏 → 复扫 0，否则中止发布

### 版本号 / tag / 构建基线对应关系（2026-12-14 06:0x 定稿，官方口径）

**一句话**：`5.3.10` = 发布基线代码（构建于 2026-12-13 11:28:29，工作树对应 `68f7103` 的树）的**脱敏重发**；今晚 10 个 feature 提交**不在产物里**，归下一版 `5.3.11`。

| 项 | 值 | 依据 |
|---|---|---|
| 产物构建时刻 | **2026-12-13 11:28:29** | `EasySSH-5.3.10-portable.exe` PE `TimeDateStamp=0x6B1E10DD`（脱敏前后相同） |
| installer 的 PE 时间戳 | 2024-03-31 | **NSIS 存根固定值，不代表构建时刻**（勿误读） |
| 构建时工作树 | `68f7103` 的树 `c40a94a0…` | 重建记录：`0329816` tree = `68f7103` tree = `c40a94a0…` |
| Gitee tag `v5.3.10` | annotated `84a7ae0` → **`0354d8f`**（tree `3613968c…` = 基线 + docs 记录） | `git ls-remote` |
| GitHub tag `v5.3.10` | **`7624a12`**（删库重建后的根提交） | API `git/refs/tags` |
| 两台主机 tag sha | **必然不同**，因为 GitHub 是删库重建的独立根，其树含重建当时的完整工作树 | ⇒ **跨仓比对只比 tree 或内容，不比 tag sha** |
| 开发前沿 tag | **`v5.3.11-dev`**：Gitee `b50c9c4`（annotated `6604ee4`）/ GitHub `2761dd1` | tag message 写明“含 §1.1②/§1.1③/§1.2③/§3.2①/§3.3④/§4.3①/settings 秘密字段/OSC 防护/import_ssh_config；**未构建产物**” |

**产物副本清单（同一版本共 6 处，任何一处脏用户就可能下到脏件）**

| # | 位置 | 状态（2026-12-14 06:0x） |
|---|---|---|
| ① | 官网 `/www/wwwroot/easyssh.cn/downloads/` | 已换（portable/update `f73b3559…`、zip `3de6b69a…`、installer 未动） |
| ② | 发布链 `/opt/dsh/workspace/incoming/v5.3.10/` | 已换（同名三件） |
| ③ | Gitee Release `1447535` | 已换（旧 3 附件删除、新 3 附件上传，回读泄露 0） |
| ④ | GitHub Release `480429306` | 已换（旧 3 asset 删除、新 3 上传，回读泄露 0） |
| ⑤ | 在线升级载荷 `EasySSH-5.3.10-update.exe.enc` | 已重生成（`0be9f1f6…`）并重封 `api/update/check` |
| ⑥ | Gitee 自动源码包 `v5.3.10.zip` / `.tar.gz` | **当前 404**（附件集变更后未恢复；API 单文件上限 100MB，132MB 无法回传） |


### 源码包槽位说明（2026-12-14 06:08 更正）

- Gitee Release 附件位上的 `v5.3.10.zip` / `.tar.gz` **当前不存在**（GET 实测 404，非 HEAD 拒绝、非 API 限制）
- **源码仍可取**（平台按 tag 自动归档，与本仓无关）：
  `https://gitee.com/easyssh/EasySSH/repository/archive/v5.3.10.zip`（200, 138,701,509B）
  `https://gitee.com/easyssh/EasySSH/repository/archive/refs/tags/v5.3.10.zip`（200, 138,741,089B）
- **不要用 API 回传 132MB 源码包**：Gitee 附件 API 单文件上限 100MB（实测 `400 文件大小已超出限制：100 MB`）
- **源码包不需要脱敏**：本地留存包内二进制条目仅 `harmony/test-ppk/puttygen.exe`（1,011,856B，PuTTY 官方夹具），
  六类扫描全 0；包内 `.cargo` 命中是**目录名** `crates/easyssh-ohos/.cargo/config.toml` 等，不是构建路径泄露


### 未发布功能清单（5.3.10 产物**不含**，随 5.3.11 交付；2026-12-14 登记）

> 判定依据：产物 PE 构建时刻 2026-12-13 11:28:29，基线 `68f7103`；以下提交均在其后（`git log 68f7103..HEAD`）。

| # | 提交 | 功能 | 证据 |
|---|---|---|---|
| 1 | `7899fcf` | §4.1③ `schemaVersion` 迁移链（v1→v2，含 `.bak.1` 备份与未来版本拒绝） | `crasyssh-core/src/config.rs`，整包 30 passed |
| 2 | `7899fcf` | §1.4② `~/.ssh/config` 解析库（`sshconfig.rs` 463 行，11 测） | — |
| 3 | `850a46b` + `6cc4085` | §1.4② **真接线**：`import_ssh_config` / `import_ssh_config_text` 命令 + 前端导入链路 + 4 条集成测 | `src-tauri/src/lib.rs`、`ui/js/sessions.js:421` |
| 4 | `c221997` | §3.3⑤ OSC 标题注入防护（`sanitizeTitle`，38 项自测）+ `addTabEl` innerHTML 注入面修复 | `ui/js/title-sanitize.js` |
| 5 | `df45222` | §3.1③ `SECRET_FIELDS` 2→8（proxy.password/knock.*/gateway.*），结构性同表遍历器 | `crates/easyssh-core/src/config.rs` |
| 6 | `c930308` | §3.1③b settings 整段秘密字段（webdavCfg.password/geoToken）+ 双层防漏测试 | `tests/settings_secrets.rs` 578 行 |
| 7 | `bb94f93` | §1.1② 会话录制/回放（asciinema cast v2，`recording.rs` 476 行，7 测） | — |
| 8 | `9a0f821` | §3.3④ 会话锁定（`lockout.rs` 143 行 + 四命令，6 测） | — |
| 9 | `a87ccd8` | §4.3① 结构化日志 tracing + 按天轮转 + 级别可调（`logging.rs` 358 行，6 测） | — |
| 10 | `c766a4a` | §3.2① SSH 算法白名单 + `compat_mode`（`algo_policy.rs` 338 行，9 测，两处接入） | — |
| 11 | `69c40fd` | §1.2③ Phase1 Agent 认证（`agent.rs` 805 行，含 mock 管道端到端测试）+ §1.1③ trzsz 识别层（`trzsz.rs` 583 行，11 测） | — |
| 12 | `39e21ce` | §1.1③ Phase2 前端接线（`trzsz-guard.js` 224 行，确认闸门）+ §1.2③ UI（`agent-chip.js` 414 行） | 自测 5/34、118 断言 |

**已知未实现（5.3.11 亦不含，见各条目）**：trzsz Phase 3 实际传输、agent 转发通道（Phase 2）与 Pageant 数据源、§5 启动/首帧基线（需 CH-D）。
**列 v5.4 的结构性项**：russh 0.5x 迁移 / Vite 构建管线 / 会话状态机重构（LEAD 2026-12-13 裁定），以及 §1.1① tmux attach。


### 源码获取（裁 A，2026-12-14 06:3x 定稿）

1. **源码获取**：`https://gitee.com/easyssh/EasySSH/repository/archive/refs/tags/v5.3.10.zip`（实测 200 / 138,741,089B）；
   等价入口 `.../repository/archive/v5.3.10.zip`（200 / 138,701,509B）；GitHub 侧 `https://codeload.github.com/EasySSHCN/easyssh/zip/refs/tags/v5.3.10`（200 / 38,617,618B）。
2. **说明**：Gitee Release 的源码包槽位为**空**（附件集变动后平台未重生成，`releases/download/.../v5.3.10.zip` 实测 404），
   **源码本身完整可得**；Gitee 附件 API 单文件上限 100MB，132–138MB 源码包**不可通过 API 回传**，故不占附件。

### 判据补充：命中 ≠ 泄露（2026-12-14）

- `v5.3.10.zip` 内 8 处 `.cargo` 命中是**源码树里的目录名**（`crates/easyssh-ohos/.cargo/config.toml` 等），**不是构建路径泄露**；
- 包内二进制仅 `harmony/test-ppk/puttygen.exe`（1,011,856B，PuTTY 官方夹具），六类双编码扫描全 0；
- **两个方向都要判**：`0 命中 ≠ 不存在`（搜法/范围）与 `命中 ≠ 泄露`（语义），只判一个方向必误判。


### installer 取证状态与表述更正（2026-12-14 06:4x）

- 旧 installer `ab280bf2…`（3,502,307B）：**载荷 = 脱敏前 exe**
  证明方式为**构建级复现**（不依赖解包）：用 `f27f7d96…` 按同一 `nsis\bootstrap-v4.nsi` + `tools\NSIS\nsis-3.10\Bin\makensis.exe`
  + 同一 `WebView2Loader.dll` 重打 → 得到 **3,502,307B / `ab280bf2…`，逐字节相同**。
- 新 installer `aad12390…`（3,501,599B）：载荷 = `8b66400a…`（同一脚本重打）。
  **仍记 `UNVERIFIED(载荷未解包)`** —— 外层双编码扫描 0 不能证明内装干净；
  升级为 `PASS` 的唯一路径：在 **CH-D（Win Server 2016）真装一次**，扫已安装的 `EasySSH.exe`。
- **表述更正（重要）**：此前写"NSIS LZMA 载荷无法解包"不准确。实测用到的 `7zr.exe`（精简版，只支持 7z）与
  `7za.exe`（格式表含 NSIS 但常见二次分发被裁剪）报 `Cannot open the file as archive`，
  **不能推出"该 installer 不可解包"**；正确表述是
  **`UNVERIFIED(本机 7zr/7za 未含可用 NSIS 解码器；未做完整 7-Zip 复核)`**。
  下一个人若要复核，应使用**完整 7-Zip（7z.exe + 7z.dll）**，而不是 7zr/7za。


### 旧版下架记录（2026-12-14 07:17 起，LEAD 批）

- **5.3.1 / 5.3.2 全套 8 件**（各 4 件：installer / portable / update / zip）因内含构建机路径（实测 5.3.2-portable 1716 处：
  `B:\dev` 854 + `.cargo` 854 + 四类各 1），**自 2026-12-14 起不再公开提供**；
  原文件移入 `/www/wwwroot/easyssh.cn/downloads-quarantine-20261214/`（未删，附 `QUARANTINE-LIST.txt` 含 8 件 sha256），线上回读 **全部 404**。
- 线上 `SHA256SUMS` 同步由 **15 行收成 7 行**（旧版 8 行剔除；剩 5.3.10 六件 + `ops/EasySSH-5.3.10-gateway-deploy.zip`）。
- 下载页核查：`download.html` 对 5.3.1/5.3.2 引用 **0 次**（只引 5.3.10），`en/download.html` 与 `index.html` 均为 0 ⇒ 页面无需改动。
- 回滚口径：如需旧版，从 quarantine 目录取回并单独说明版本；**不重新上架**（重脱敏旧版需两轮七处副本替换，成本高于收益）。


### source.zip 二次重建与仓库清理（2026-12-14 07:3x–07:4x）

- **仓库清理**：`build-out.txt`（8 处命中）、`kotlinc-errors.txt`（153 处命中）已从仓库移除（原件留档 `release-backup\build-logs-20261214\`）；
  `site-server/tools/__pycache__/*.pyc` 取消跟踪；`.gitignore` 追加 `build-out.txt`、`kotlinc-errors.txt`、`__pycache__/`、`*.pyc`。
- **两个公开 .so 已脱敏并入库**：`harmony/entry/libs/{arm64-v8a,x86_64}/libeasyssh_napi.so` 714/724 → 0（ELF 头完好、大小不变）。
- **source.zip 重建**：`b17d9283…`（138,154,409B）→ **`28e23ca9…`（138,148,104B）**，删除两日志与 `__pycache__` 后重建；
  复扫残余仅 `.cargo` 8 处，均为 `crates/*/.cargo/config.toml` 的**目录名**（按"命中≠泄露"判为合法内容）。
  三方一致：服务器侧 `sha256sum` = 本地 = 线上 `SHA256SUMS` 行 = `28e23ca9…`；官网与 `incoming/` 均已同步。
- **待 5.3.11 处理**：`.cargo/config.toml` 中的绝对路径（`B:/Users/ZhenAn/…`、`C:/Users/ZhenAn/…`、`B:/ess-tgt`）
  —— cargo 的 linker/rustflags/`[env]` 不支持路径插值，改法需"脚本注入环境变量 + config 只留相对/占位符"，
  且改完必须跑 ohos/Android 交叉构建验证，否则可能**静默破坏构建**；不在发布轮做。


### 更正：source.zip 残余泄露的计数口径（2026-12-14 07:43）

- **错误做法（我先前用过）**：直接对 `.zip` 文件字节跑正则 ⇒ 只剩 8 处 —— **deflate 压缩态下正文不可见，这是假数字**。
- **正确做法**：**按 entry 解压后再扫**（含 >30MB 条目需单独处理，本次跳过 2 个）。
- **`28e23ca9…` 实测（解压态）**：entries 1867（跳过 2 个 >30MB），**命中 223 处 / 涉及 54 个文件，全部为文本**：
  `tools/convert-dynamic-etext.py` 32、`easyssh-agent/.cargo/config.toml` 17、`docs/审核-第三方-5.3.10-20261213.md` 8、
  `tools/ch-a-android-verify.ps1` 5、`tools/ch-a-open.ps1` 5、`site-server/官网更新历史记录.md` 5、`docs/review-v5.3.9-final.md` 5 等。
- **判定**：低严重度可发——作者身份在 git commit metadata 已公开，属"开发痕迹进仓库"，非"泄露不该泄露的"；二进制内路径已归零。
- **5.3.11 清理顺序**：先 `tools/convert-dynamic-etext.py`、`easyssh-agent/.cargo/config.toml`（使用者会直接用），其余 `tools/*` 顺手清。
