# EasySSH Android 5.4.1（5040100）stable 发布批准申请（PENDING → 已部署 / 已回读）

> **状态更新（2026-12-20 09:37 +08:00）：已部署 / 已回读。**
> - 线上 mobile：`stable=5.4.1`（2 ABI）+ `beta=5.4.1`（2 ABI），`platforms.android` 4 variants、无空平台；manifest SHA-256 `8e127befee0f8bfd5f9582c468c9b1cbf19fb0d1e76e0b7cd180babeda9ba988`（7383B），`.sig` `85029ac8…7c97`（89B）。
> - 线上 legacy：`version=5.4.1/5040100`，manifest SHA-256 `49b6af1be020e080594d7365f0ce6a93e8804f2f418421731d1decf70f42eae9`（913B），`apkUrl=https://easyssh.cn/ota/android/EasySSH-android-5.4.1.apk`。
> - 官网中/英文下载页已更新并回读；`mobile-ota-verify-live.ps1 -ExpectVersion 5.4.1` **36/36 PASS / `MOBILE-OTA-LIVE=PASS`**。
> - 执行依据：CH-A 系统安装已最终 PASS（按 lead 通知，“PASS 后再发”）+ stable 发布批准；部署/回读证据、备份路径与回滚命令见 `docs/ota-stable-release-20261220.md`。
> - **以下“待批准/暂缓”记录为申请时历史原文，保留不改**；当前状态以本条为准。

- 申请时间：2026-12-20（Asia/Shanghai）
- 申请方：EasySSH OTA 实施侧
- 当前状态：**待批准 / 未部署**。`stable 5.4.1` 暂缓，**等待 LB 裁定系统安装闭环**；本单据不构成发布完成声明。
- 已发生事实边界：
  - **[已执行]** 线上 mobile beta 已部署：`https://easyssh.cn/ota/mobile/` 当前为 `stable=5.3.10`（2 ABI）+ `beta=5.4.1`（2 ABI）；manifest SHA-256 `f5fcddc4f55a48fc110510a6ced75d4771cf8f8a1d5d7f10cfa9d79147f96406`（6387B），`.sig` 89B；`mobile-ota-verify-live.ps1` 36/36 PASS；nginx no-cache 已生效；legacy `/ota/android/manifest.json` 未改（200，旧 5.3.10）。
  - **[待执行 / 待批准]** 本单据申请的是 **stable 5.4.1**（mobile 清单 + stable 包）与 **legacy 5.4.1**（单独流程）的上线；本地产物已备，线上未动。
- 本文档不包含私钥/口令；部署与回滚细节见 `docs/ota-mobile-deploy-rollback-20261220.md`。

## 一、版本与构建源

| 项 | 值 |
|---|---|
| 版本 | **5.4.1** / `versionCode` **5040100** |
| Android 包名 | `cn.easyssh.app` |
| 构建源 | `android/app/build.gradle.kts`（当前 `versionCode=5040100`、`versionName="5.4.1"`）；Harmony `harmony/AppScope/app.json5` 同为 5.4.1/5040100（**仅版本对齐，不发布 HAP**） |
| 构建报告 | `docs/ota-android-release-build-20261220.md`（2026-12-20 07:59:59～08:03:03；`assembleRelease --no-daemon` BUILD SUCCESSFUL；release Rust 三 ABI so + UniFFI 绑定 + Gradle 构建） |
| Android 签名证书 SHA-256 | `6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475`（`CN=EasySSH, OU=Mobile`，alias `easyssh-release`；与 5.3.9/5.3.10 同一张，升级链连续） |
| APK 元数据核对 | `aapt2 dump badging`：`package: name='cn.easyssh.app' versionCode='5040100' versionName='5.4.1'`（构建报告 §3） |
| APK | `dist/release/EasySSH-android-5.4.1.apk`，16,532,779B，2026-12-20 08:01:45，SHA-256 `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697` |
| 构建用途备注 | 构建报告记账为“OTA beta 目标包”；本次 stable 5.4.1 复用**同一字节 APK**，以不同 `channel` 与唯一文件名进入清单（stable/beta 包内容相同、文件名不同） |

## 二、发布物与哈希（本地产物，已生成未上线）

### 2.1 `dist/ota/mobile-stable-pending/`（待批 mobile stable 清单）
| 相对路径 | 字节 | SHA-256 | 说明 |
|---|---:|---|---|
| `manifest.json` | 7383 | `8e127befee0f8bfd5f9582c468c9b1cbf19fb0d1e76e0b7cd180babeda9ba988` | `easymobile-ota-v1`；`platforms.android` 4 variants：stable 5.4.1 ×2 ABI（`publishedAt=2026-12-20T00:20:11Z`）+ beta 5.4.1 ×2 ABI（`publishedAt=2026-12-20T00:20:41Z`）；均 `minSdk=26`、`minVersion=5.3.10`、`rolloutPercent=100`、`size=16532779`、notes 一致；无 `platforms.harmony`（缺省合法） |
| `manifest.json.sig` | 89 | `85029ac855b0ae77e762216bf42b68d05b3c82966f84670f4d8a2eebf3c17c97` | Ed25519 原始字节签名，base64 单行 + LF |
| `android/EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk` | 16,532,779 | `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697` | stable 渠道唯一文件名（待上传） |
| `android/EasySSH-android-5.4.1-beta-5040100-4fd0f61f.apk` | 16,532,779 | `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697` | beta 渠道唯一文件名（线上已存在，清单保留；部署前核对） |
| `SHA256SUMS.txt` | 410 | — | 覆盖上面 4 项（相对路径）；UTF-8 无 BOM、LF；`sha256sum -c` **4/4 OK** |

清单内包 URL：
- stable（两个 ABI 共用）：`https://easyssh.cn/ota/mobile/android/EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk`
- beta（两个 ABI 共用）：`https://easyssh.cn/ota/mobile/android/EasySSH-android-5.4.1-beta-5040100-4fd0f61f.apk`

### 2.2 `dist/ota/android-541/`（待批 legacy 清单，旧协议）
| 相对路径 | 字节 | SHA-256 | 说明 |
|---|---:|---|---|
| `manifest.json` | 913 | `49b6af1be020e080594d7365f0ce6a93e8804f2f418421731d1decf70f42eae9` | 旧扁平清单：`version=5.4.1`、`versionCode=5040100`、`apkUrl=https://easyssh.cn/ota/android/EasySSH-android-5.4.1.apk`、`sha256=4fd0f61f…ba697`、`releaseDate=2026-12-20`，签名内嵌 |
| `EasySSH-android-5.4.1.apk` | 16,532,779 | `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697` | legacy 直链目标文件（与 release APK 同字节） |
| `SHA256SUMS.txt` | 172 | — | 覆盖上面 2 项；UTF-8 无 BOM、LF；`sha256sum -c` **2/2 OK** |

### 2.3 SUMS 校验（本轮本地实际执行）
```
# dist/ota/mobile-stable-pending
manifest.json: OK
manifest.json.sig: OK
android/EasySSH-android-5.4.1-beta-5040100-4fd0f61f.apk: OK
android/EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk: OK
sha256sum_exit=0          # 回读重算 ok=4 bad=0

# dist/ota/android-541
EasySSH-android-5.4.1.apk: OK
manifest.json: OK
sha256sum_exit=0          # 回读重算 ok=2 bad=0
```
两份 `SHA256SUMS.txt` 均 UTF-8 无 BOM、LF（`bom=False hasCR=False`）。

## 三、两种清单的职责（不得混用）

| 清单 | 路径 | 协议/消费方 | 本次内容 | 部署约束 |
|---|---|---|---|---|
| **mobile 统一清单** | `/ota/mobile/manifest.json` + `.sig` | 新客户端（Android/Harmony 统一清单 `easymobile-ota-v1`，先验 `.sig` 再解析 JSON） | Android stable 5.4.1 + beta 5.4.1（各 2 ABI）；`platforms.harmony` 缺省 | 包 → `.sig` → `manifest.json` 顺序；唯一文件名；`Cache-Control: no-cache` |
| **legacy 旧清单** | `/ota/android/manifest.json` | 旧 Android 客户端（扁平 7 字段，签名内嵌；旧协议） | 5.4.1 / 5040100，`EasySSH-android-5.4.1.apk` | **与 mobile 分开单独更新**；当前未动（200，旧 5.3.10）；仅在批准后执行 |

- legacy 清单不是 mobile manifest 的回退副本；两者各自签名、各自上传、各自回读，禁止互相覆盖或混用包名。
- mobile stable 5.4.1 清单保留 beta 5.4.1 variant；stable 与 beta 使用不同唯一文件名，但指向同一 APK 字节（sha256/size 相同）。**禁止将 stable/beta 包同名覆盖或混用。**

## 四、部署顺序（批准后执行；本轮未执行）

完整可照做命令见 `docs/ota-mobile-deploy-rollback-20261220.md` §3。要点：

1. **备份当前线上** `/ota/mobile/manifest.json` + `manifest.json.sig`（记录 `BACKUP_TS` 与二者 sha256；当前线上 mobile manifest sha256 为 `f5fcddc4…f96406`）。
2. **先传包**：上传 stable 唯一包 `EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk`（临时名 → 原子 `mv` → 远端 sha256/size 核对 → 线上全量下载回读），并核对 beta 包仍在且 sha256/size 一致（远端已存在则不同内容必须停止）。
3. **再传 `.sig`**：`manifest.json.sig`（临时名 → 原子 `mv`；回读 sha256 应 `85029ac8…7c97`、89B）。
4. **最后传 `manifest.json`**：`manifest.json`（临时名 → 原子 `mv`，唯一原子切换点；回读原始字节 sha256 应 `8e127bef…a988`）。
5. **legacy 单独更新（待批且另行执行）**：备份当前 legacy manifest → 先传 legacy APK `EasySSH-android-5.4.1.apk`（临时名→原子 mv→回读 sha256/size）→ 最后传 legacy `manifest.json`（临时名→原子 mv→回读 sha256 应 `49b6af1b…eae9`）。未批准前保持旧 5.3.10 且 200。
6. **回读门禁（必须全绿才算完成）**：

```powershell
Set-Location 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH'
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\mobile-ota-verify-live.ps1 -ExpectVersion 5.4.1
# 期望：逐项 PASS、末行 MOBILE-OTA-LIVE=PASS（历史 beta 部署实测 36/36 PASS；stable 部署后需重新实测）
```
```bash
# 原始字节哈希（应分别等于本地清单/sig 哈希）
curl -fsS https://easyssh.cn/ota/mobile/manifest.json | sha256sum            # 期望 8e127bef…a988
curl -fsS https://easyssh.cn/ota/mobile/manifest.json.sig | sha256sum        # 期望 85029ac8…7c97
# 响应头（Cache-Control 必须含 no-cache；最好含 must-revalidate）
curl -sSI https://easyssh.cn/ota/mobile/manifest.json | grep -Ei '^(HTTP/|content-type|cache-control)'
# 包全量回读（逐个 URL 算 sha256/size；期望 4fd0f61f…ba697 / 16532779）
PKG='EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk'
curl -fsS "https://easyssh.cn/ota/mobile/android/$PKG" -o "/tmp/rb-$PKG"; sha256sum "/tmp/rb-$PKG"; stat -c '%s' "/tmp/rb-$PKG"; rm -f "/tmp/rb-$PKG"
# legacy 必须仍 200（mobile 发布不能打断 legacy）
curl -sS -o /dev/null -w 'legacy=%{http_code}\n' https://easyssh.cn/ota/android/manifest.json
```
- 任何一步失败立即停止并按回滚流程恢复；不以 `HEAD`/`Last-Modified` 单独判通过；每次写清单前先上传并回读包。

## 五、测试证据（照实分级）

### 5.1 已通过（已执行）
- **mobile 线上回读门禁**：beta 部署后 `mobile-ota-verify-live.ps1` 36/36 PASS（`docs/ota-cha-test-20261220.md`；manifest `f5fcddc4…f96406`，`.sig` 89B）。
- **CH-A 真机（Android 12，Mate 40 Pro）** `docs/ota-cha-test-20261220.md`：
  - 安装 5.4.0 release（adb）PASS；
  - 打开 About → Beta 渠道 → 检查更新：PASS，弹“发现新版本 v5.4.1”（versionCode 5040100、15.77MB、notes、公钥指纹 `949e8a210e041e46`）；
  - 下载 5.4.1：PASS（完成并提示“安装包已下载（SHA-256 校验通过）”）；
  - 未知来源权限引导、`InstallStaging` 系统安装器预检/FileProvider：PASS（显示“安装来源：EasySSH”）；
  - 稳定渠道（beta 关闭）检查：PASS（“已是最新版本 v5.4.0”，未把最新版当错误）；
  - 同签名 `adb install -r 5.4.1`：PASS（versionCode 5040100，冷启成功）；
  - 启动自动检查节流：PASS（冷启 10s 日志 `policy=daily`）；
  - 收尾：`am force-stop` / `pm clear` / 回桌面；设备保留 5.4.1 release，未卸载。
- **测试机环境**：CH-A 测试机授予的“安装未知应用”已还原关闭；未改纯净模式/系统配置。

### 5.2 未通过 / 被阻断（不得写成 PASS）
- **CH-A 系统安装 5.4.1：BLOCKED（设备环境）**。华为“纯净模式增强防护”提示“应用备案状态未知/仅支持安装经过华为应用市场安全检测的应用”，页面只有“查找类似应用/取消安装”，无“继续安装”。证据：`docs/it-v535b/ota-cha-20261220/01-installer-puremode-block.xml`。
- 结论：OTA 检查、验签、下载、SHA-256、安装前 APK 预检、FileProvider 拉起系统安装器已 PASS；**系统安装确认与重启核对未完成**（不是 OTA 代码失败，但闭环未完成）。
- **Harmony/CH-B**：Harmony release HAP 缺正式证书/profile，**debug HAP 不发布**；`platforms.harmony` 保持缺省；CH-B 未测，Harmony OTA 不宣称可用。

## 六、待批准项与当前结论

**待批准项**
1. **LB 裁定系统安装方式 / 系统安装闭环**：CH-A 纯净模式阻断未解；是否改在允许安装的设备/关闭纯净模式后补测，或其它替代验证路径。
2. **stable 5.4.1 mobile 清单发布批准**：批准后按 §四部署 `dist/ota/mobile-stable-pending/`（manifest `8e127bef…a988`），将线上 stable 从 5.3.10 升至 5.4.1（beta 5.4.1 保留）。
3. **legacy `/ota/android/manifest.json` 更新批准**：批准后单独按 §四第 5 步部署 `dist/ota/android-541/`（manifest `49b6af1b…eae9`）；未批准前保持不动。
4. **官网下载页更新批准**：见 `docs/ota-site-download-5.4.1-proposed.md`（只提议，未改 `site-server` 实际文件；须在 stable 上线后再应用）。
5. **Harmony release HAP 正式证书/profile**：外部依赖，取得并验签 `PASS profile_type=release` 前不发布。

**结论**：**stable 5.4.1 暂缓发布，待 LB 裁定系统安装闭环与 LEAD 批准**。当前只完成“待批发布包/SHA256SUMS/单据/官网拟定稿”的本地准备；未改线上、未上传、未发布。

## 七、回滚（若批准后部署需撤回）

- **mobile 清单回滚**：先备份当前 manifest+sig → 恢复 stable 发布前备份（`manifest.json.bak-<BACKUP_TS>` + `.sig`）或按 runbook §4.2 将 `/ota/mobile/manifest.json` 与 `.sig` 移出 webroot（撤回 mobile 入口，包文件保留）→ 回读；**legacy 不动**。
- **legacy 回滚**（仅 legacy 更新后）：恢复 legacy manifest 备份 → 回读 200。
- **nginx 回滚**：`/www/server/panel/vhost/nginx/easyssh.cn.conf` 当前备份 `.bak-ota-20261220-080549`；恢复后 `/usr/bin/nginx -t` + reload；`nginx -t` 失败不得 reload。
- 客户端 `versionCode` 严格递增：回滚清单=停止推送/恢复上一份，已升级用户不降级；功能缺陷发更高 versionCode 热修。
- 包不可变：stable 与 beta 各自唯一文件名，禁止同名覆盖/混用；回滚旧清单引用的包必须仍在原 URL（否则先按 runbook 重传并回读）。
- 完整命令见 `docs/ota-mobile-deploy-rollback-20261220.md` §4。

## 八、证据索引
- 巡检/真机：`docs/ota-cha-test-20261220.md`、`docs/it-v535b/ota-cha-20261220/`
- 发布脚本/复核：`docs/ota-mobile-publish-20261219.md`、`docs/ota-review-1-20261219.md`、`docs/ota-review-2-20261220.md`（注：本轮核对 `docs/` 下仅找到 review-1、review-2，未找到 `ota-review-3-*.md`）
- 部署/回滚：`docs/ota-mobile-deploy-rollback-20261220.md`
- 构建：`docs/ota-android-release-build-20261220.md`
- 本地产物与 SUMS：`dist/ota/mobile-stable-pending/SHA256SUMS.txt`、`dist/ota/android-541/SHA256SUMS.txt`
