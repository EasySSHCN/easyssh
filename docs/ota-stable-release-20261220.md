# EasySSH Android 5.4.1 stable 发布记录与回读证据（2026-12-20）

- 状态：**已部署 / 已回读（全部 PASS）**
- 执行时间：2026-12-20 09:32:38 ～ 09:37:14（Asia/Shanghai）
- 执行依据：CH-A 系统安装已最终 PASS（按 lead 通知，“PASS 后再发”）+ stable 5.4.1 发布批准；严格按 `docs/ota-mobile-deploy-rollback-20261220.md` 与 `docs/ota-site-download-5.4.1-proposed.md` 执行。
- 范围：仅改服务器 OTA 清单/包/官网下载页与本地 `site-server` 两个页面；未改 nginx（no-cache 已在上轮生效）；未改客户端/Rust；未构建；未连真机；未读取/打印私钥或口令（SSH 仅用密钥文件路径）；未 `git add/commit`。

## 一、备份（先备份后改动，[已执行]）

- 备份目录：`/root/ota-backups/20261220-stable-20261220-093238/`

| 备份文件 | 原路径 | 大小 | SHA-256 |
|---|---|---:|---|
| `mobile-manifest.json` | `/www/wwwroot/easyssh.cn/ota/mobile/manifest.json` | 6387 | `f5fcddc4f55a48fc110510a6ced75d4771cf8f8a1d5d7f10cfa9d79147f96406` |
| `mobile-manifest.json.sig` | `/www/wwwroot/easyssh.cn/ota/mobile/manifest.json.sig` | 89 | `0dbfbe2c8b9f146c3c1a0caba4a06ba490549e284e2c765d3071d9a8508bb9f0` |
| `legacy-android-manifest.json` | `/www/wwwroot/easyssh.cn/ota/android/manifest.json` | 880 | `42ec8d7f84facf5c54fd0d119482ab34ed1cbe37dbdb548bb60a85cda6a275cb` |
| `download.html` | `/www/wwwroot/easyssh.cn/download.html` | 22818 | `9a4081c9382b2133c83f996911f1213aaf81ceb4184cc2f1aad3e6e6800cf424` |
| `en-download.html` | `/www/wwwroot/easyssh.cn/en/download.html` | 17235 | `69077cbcb43939fcb29678ad2965c8fb97dd46c7a33ad8e51b1662f92739c0a7` |

- 部署前核对：服务器 `download.html` / `en/download.html` 与本地基线 SHA-256 完全一致（`9a4081c9…f424` / `69077cbc…c0a7`），满足“基线一致才应用页面改动”的前置条件。

## 二、部署内容（[已执行]）

### 2.1 mobile（统一清单 `easymobile-ota-v1`）
- 上传 stable APK（临时名 → 原子 `mv`）：`/www/wwwroot/easyssh.cn/ota/mobile/android/EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk`
  - 大小 16,532,779B；SHA-256 `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697`
- beta 包已存在并核对一致（未覆盖）：`EasySSH-android-5.4.1-beta-5040100-4fd0f61f.apk`，同 SHA-256/大小 `4fd0f61f…a697` / 16,532,779B；stable 与 beta 使用不同唯一文件名，未混用同名。
- 上传 `.sig`（临时名 → 原子 `mv`）：`manifest.json.sig`，89B，SHA-256 `85029ac855b0ae77e762216bf42b68d05b3c82966f84670f4d8a2eebf3c17c97`
- 上传 `manifest.json`（最后，临时名 → 原子 `mv`）：7383B，SHA-256 `8e127befee0f8bfd5f9582c468c9b1cbf19fb0d1e76e0b7cd180babeda9ba988`
- 线上清单结构：`schema=easymobile-ota-v1`；`platforms` 仅 `android`（无 `harmony`，无空平台对象）；`platforms.android.appId=cn.easyssh.app`；4 variants：stable 5.4.1 ×2 ABI（`arm64-v8a`、`armeabi-v7a`）+ beta 5.4.1 ×2 ABI；`minSdk=26`、`minVersion=5.3.10`、`rolloutPercent=100`、`size=16532779`。
- 保留旧包：`EasySSH-android-5.3.10-stable-5031000-3cab7c37.apk` 仍在原 URL（未删除）。

### 2.2 legacy（旧 Android 扁平清单）
- 上传 APK（临时名 → 原子 `mv`）：`/www/wwwroot/easyssh.cn/ota/android/EasySSH-android-5.4.1.apk`，16,532,779B，SHA-256 `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697`
- 上传 `manifest.json`（最后，临时名 → 原子 `mv`）：913B，SHA-256 `49b6af1be020e080594d7365f0ce6a93e8804f2f418421731d1decf70f42eae9`
- 字段：`version=5.4.1`、`versionCode=5040100`、`apkUrl=https://easyssh.cn/ota/android/EasySSH-android-5.4.1.apk`、`sha256=4fd0f61f…a697`、`signature` 88 字符（内嵌签名）。

### 2.3 官网下载页（本地 + 服务器）
- 本地已应用 `docs/ota-site-download-5.4.1-proposed.md` 拟定稿：
  - `site-server/site/download.html`：Android 行改统一清单 `/ota/mobile/manifest.json`、stable 5.4.1 直链与 SHA256；HarmonyOS 保持“暂不提供下载（签名升级中）”；旧 5.3.10 直链已移除；仅改移动端区块（10 行变更）。
  - `site-server/site/en/download.html`：新增 `id="mobile"` 移动端区块（英文），无 debug HAP 链接；仅新增 23 行。
- 上传服务器（临时名 → 原子 `mv`，chmod 644）：
  - `/www/wwwroot/easyssh.cn/download.html`：23113B，SHA-256 `2797e9ffe64f6717f474b04d382c18156becc4cd280cc4b18fe4dba3c77f6d0e`
  - `/www/wwwroot/easyssh.cn/en/download.html`：19679B，SHA-256 `872255c57663796952906c2956b350979871986cc0b195e15e15091dc655c5d2`

## 三、回读门禁（[已执行] 2026-12-20 09:37 +08:00）

### 3.1 `mobile-ota-verify-live.ps1 -ExpectVersion 5.4.1`
- 命令：`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\mobile-ota-verify-live.ps1 -ExpectVersion 5.4.1`
- 结果：**36/36 PASS**，`---- Mobile OTA live verify: checks=36 failures=0 ----`，**`MOBILE-OTA-LIVE=PASS`**，exit=0。
- 覆盖：manifest 原始字节验签（公钥指纹 `949e8a210e041e46`）、Content-Type、Cache-Control（`no-cache, must-revalidate`）、sig 89B、schema/appId/4 variants、`platforms.nonEmpty=android`、ExpectVersion=5.4.1（4 个 variant）、legacy.status=200、各 variant 字段/HTTPS URL/HEAD 长度/GET 全量流式 sha256/size。

### 3.2 HTTP 响应头与字节哈希（curl 回读）
| 对象 | 状态 | Content-Type | 大小 | Cache-Control | SHA-256 |
|---|---|---|---:|---|---|
| `/ota/mobile/manifest.json` | 200 | application/json | 7383 | `no-cache, must-revalidate` | `8e127bef…a988`（与本地 pending 一致） |
| `/ota/mobile/manifest.json.sig` | 200 | application/octet-stream | 89 | `no-cache, must-revalidate` | `85029ac8…7c97` |
| `/ota/mobile/android/EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk` | 200 | application/octet-stream | 16532779 | — | `4fd0f61f…a697`（verify-live 全量 GET 比对通过） |
| `/ota/android/manifest.json` | 200 | application/json | 913 | `no-cache, must-revalidate` | `49b6af1b…eae9` |
| `/ota/android/EasySSH-android-5.4.1.apk` | 200 | application/octet-stream | 16532779 | — | `4fd0f61f…a697` |
| `/download.html` | 200 | text/html | 23113 | — | `2797e9ff…6d0e`（与本地编辑后一致） |
| `/en/download.html` | 200 | text/html | 19679 | — | `872255c5…c5d2`（与本地编辑后一致） |

- Last-Modified 回读：mobile manifest `Sun, 20 Dec 2026 01:33:50 GMT`；sig `01:33:39 GMT`；mobile stable APK `01:33:28 GMT`；legacy manifest `01:34:56 GMT`；legacy APK `01:34:45 GMT`；zh page `01:35:34 GMT`；en page `01:35:41 GMT`。

### 3.3 legacy 专项回读
- `https://easyssh.cn/ota/android/manifest.json`：HTTP 200，913B，SHA-256 `49b6af1b…eae9`；`version=5.4.1`、`versionCode=5040100`、`apkUrl=https://easyssh.cn/ota/android/EasySSH-android-5.4.1.apk`、`sha256=4fd0f61f…a697`、`signature` 长度 88。
- 下载 `apkUrl`：HTTP 200，16,532,779B，SHA-256 `4fd0f61f…a697`，与 manifest `sha256` 一致。
- legacy `Cache-Control`：`no-cache, must-revalidate`。

### 3.4 官网页面回读
- 中文页：包含 `/ota/mobile/manifest.json`；包含 stable 5.4.1 直链 `EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk` 与 SHA256 `4fd0f61f…a697`；**不再包含 `EasySSH-android-5.3.10.apk` 直链**；线上页面 SHA-256 = 本地编辑后 `2797e9ff…6d0e`。
- 英文页：包含 `id="mobile"` 移动端区块、`/ota/mobile/manifest.json`、stable 5.4.1 直链；无 `.hap` / debug HAP 链接；线上页面 SHA-256 = 本地编辑后 `872255c5…c5d2`。
- 页面内直链与清单 URL 均已由 verify-live 全量 GET 回读 200。

## 四、回滚命令（按备份恢复；如需回滚执行）

```bash
# 变量（在服务器 shell 或通过 ssh 执行）
W=/www/wwwroot/easyssh.cn
BK=/root/ota-backups/20261220-stable-20261220-093238
# 1) 备份当前（回滚前现场）
TS=$(date +%Y%m%d-%H%M%S)
mkdir -p "/root/ota-backups/20261220-stable-rollback-$TS"
cp -a "$W/ota/mobile/manifest.json" "$W/ota/mobile/manifest.json.sig" "$W/ota/android/manifest.json" "$W/download.html" "$W/en/download.html" "/root/ota-backups/20261220-stable-rollback-$TS/"
# 2) 恢复 mobile manifest + sig（临时名→原子 mv；先 sig 后 manifest）
cp -a "$BK/mobile-manifest.json.sig" "$W/ota/mobile/.manifest.json.sig.rollback"
mv -f "$W/ota/mobile/.manifest.json.sig.rollback" "$W/ota/mobile/manifest.json.sig"
cp -a "$BK/mobile-manifest.json" "$W/ota/mobile/.manifest.json.rollback"
mv -f "$W/ota/mobile/.manifest.json.rollback" "$W/ota/mobile/manifest.json"
# 3) 恢复 legacy manifest（legacy APK 旧件仍在，无需删除新 APK）
cp -a "$BK/legacy-android-manifest.json" "$W/ota/android/.manifest.json.rollback"
mv -f "$W/ota/android/.manifest.json.rollback" "$W/ota/android/manifest.json"
# 4) 恢复官网中/英文页面
cp -a "$BK/download.html" "$W/.download.html.rollback"; mv -f "$W/.download.html.rollback" "$W/download.html"
cp -a "$BK/en-download.html" "$W/en/.download.html.rollback"; mv -f "$W/en/.download.html.rollback" "$W/en/download.html"
# 5) 回读（回滚后应恢复旧值）
sha256sum "$W/ota/mobile/manifest.json" "$W/ota/mobile/manifest.json.sig" "$W/ota/android/manifest.json" "$W/download.html" "$W/en/download.html"
# 期望：mobile manifest f5fc…f96406；sig 0dbf…b9f0；legacy 42ec…75cb；zh 9a40…f424；en 6907…c0a7
```

- 回滚后回读：`mobile-ota-verify-live.ps1 -ExpectVersion 5.3.10`（旧 mobile 清单 stable=5.3.10 + beta=5.4.1 仍应 PASS；legacy 200）；页面应恢复旧 5.3.10 直链；如回滚 mobile 后 legacy 仍为 5.4.1，按需单独恢复 legacy。nginx 本轮未改，无需回滚 nginx。
- 回滚语义：新客户端 `versionCode` 严格递增，已升级 5.4.1 的用户不会被降级；回滚清单=停止推送/恢复上一份。
- 新包文件保留：`EasySSH-android-5.4.1-stable-…apk`、`EasySSH-android-5.4.1.apk` 可保留（不被旧清单引用即不服务），不删除/不覆盖旧包。

## 五、备注 / 未做项
- 本轮未改 nginx 配置（上轮 no-cache 已生效，回读头正确）；未重启服务；未改客户端/Rust；未构建；未连真机/CH-A 已完成最终 PASS（按 lead 通知，本轮未重测）；未 `git add/commit`。
- 本地已修改 `site-server/site/download.html`、`site-server/site/en/download.html`（工作区未提交改动，按要求未提交）。
- 所有回读时间：2026-12-20 09:37:14 +08:00；verify-live 36/36 PASS。
