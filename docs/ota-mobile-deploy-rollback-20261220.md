# EasySSH 移动端 OTA 部署 / 回读 / 回滚 Runbook（2026-12-20）

- 性质：**操作文档（只写文档，不改代码、不联网、不执行部署）**。除明确标注 **[已执行]** 的历史事实外，所有命令均为 **[待执行] 模板**。
- 适用范围：`https://easyssh.cn/ota/mobile/`（`easymobile-ota-v1` 清单 + `.sig` + 唯一命名 APK）与 legacy `https://easyssh.cn/ota/android/manifest.json`；不涉及 Harmony debug HAP 发布。
- 敏感信息纪律：本文不抄录私钥、口令、服务器账号；SSH 连接统一用 `SSH_USER` / `HOST` / `SSH_KEY` / `SSH_PORT` 占位。所有命令中的 `$SSH_KEY`、`$SSH_USER`、`$HOST` 请在本机 shell 中先设置，禁止把密钥内容写入命令历史或文档。
- 回读/验签脚本：`scripts/mobile-ota-verify-live.ps1`（Windows PowerShell 5.1；`-ExpectVersion` 可选；`-SkipPackageDownload` 仅调试）。

## 0. 当前状态（已发生事实 vs 待执行）

### 0.1 [已执行] 线上现状（截至 2026-12-20）
| 项 | 事实 |
|---|---|
| mobile beta 部署 | 已部署到 `https://easyssh.cn/ota/mobile/`；`manifest.json` 6387B，SHA-256 `f5fcddc4f55a48fc110510a6ced75d4771cf8f8a1d5d7f10cfa9d79147f96406`；`manifest.json.sig` 89B（SHA-256 `0dbfbe2c8b9f146c3c1a0caba4a06ba490549e284e2c765d3071d9a8508bb9f0`） |
| 线上清单内容 | stable=**5.3.10**（2 ABI）+ beta=**5.4.1**（2 ABI） |
| 线上 APK（stable 5.3.10） | 文件名 `EasySSH-android-5.3.10-stable-5031000-3cab7c37.apk`；SHA-256 `3cab7c37d8bfb7cad381f89fd1fdaae011891a9b24fc1567bee8f97472e910c3`；16,424,347B |
| 线上 APK（beta 5.4.1） | 文件名 `EasySSH-android-5.4.1-beta-5040100-4fd0f61f.apk`；SHA-256 `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697`；16,532,779B |
| 线上回读门禁 | `mobile-ota-verify-live.ps1` **36/36 PASS**（已执行回读） |
| nginx no-cache | 配置 `/www/server/panel/vhost/nginx/easyssh.cn.conf` 已追加 no-cache location（备份 `/www/server/panel/vhost/nginx/easyssh.cn.conf.bak-ota-20261220-080549`）；`nginx -t` + reload 成功；实际 nginx 二进制 `/usr/bin/nginx` |
| legacy 入口 | `/ota/android/manifest.json` **未改**，HTTP 200（仍是旧 5.3.10） |
| CH-A 真机 | 检查→下载→SHA-256→`InstallStaging` 系统安装器均通过；**系统安装被设备“纯净模式增强防护”阻断**（应用未备案/非应用市场检测），属设备环境限制；未改系统设置。证据见 `docs/ota-cha-test-20261220.md` |
| beta 真机 | CH-A beta 检查/下载/预检 PASS；`adb install -r 5.4.1` 同签名升级 PASS；自动检查节流 PASS |

### 0.2 [待执行 / 待批准] 本地产物（已备好，未部署）
| 产物 | 路径 | 大小 | SHA-256 | 状态 |
|---|---|---|---|---|
| stable 5.4.1 mobile 清单（stable+beta 各 2 ABI） | `dist/ota/mobile-stable-pending/manifest.json` | 7383B | `8e127befee0f8bfd5f9582c468c9b1cbf19fb0d1e76e0b7cd180babeda9ba988` | **待 LB 批准** |
| 对应签名 | `dist/ota/mobile-stable-pending/manifest.json.sig` | 89B | `85029ac855b0ae77e762216bf42b68d05b3c82966f84670f4d8a2eebf3c17c97` | 待部署（随清单） |
| stable 5.4.1 APK（与 beta 同字节） | `dist/ota/mobile-stable-pending/android/EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk` | 16,532,779B | `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697` | 待上传（唯一文件名，不与 beta 混用） |
| beta 5.4.1 APK（清单内保留） | `dist/ota/mobile-stable-pending/android/EasySSH-android-5.4.1-beta-5040100-4fd0f61f.apk` | 16,532,779B | `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697` | 线上已存在，部署前核对 |
| legacy 5.4.1 清单 | `dist/ota/android-541/manifest.json` | 913B | `49b6af1be020e080594d7365f0ce6a93e8804f2f418421731d1decf70f42eae9` | **待批准**（legacy 当前未动） |
| legacy 5.4.1 APK | `dist/ota/android-541/EasySSH-android-5.4.1.apk`（另见 `dist/release/EasySSH-android-5.4.1.apk`） | 16,532,779B | `4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697` | 待上传（以 manifest 内 url 文件名为准） |

### 0.3 当前阻断 / 待办
1. **LB 裁定系统安装方式**：CH-A 纯净模式增强防护阻断系统安装；stable 5.4.1 发布暂缓，待安装闭环验证/裁定。
2. **stable 5.4.1 发布需批准**：批准后才可按 §3 上传 stable 清单/包；未批准不得动线上。
3. **legacy `/ota/android/manifest.json`**：未获批准前保持不动（必须继续 200，旧 5.3.10）。
4. **Harmony release HAP 缺正式证书/profile**：debug HAP 不进入清单；`platforms.harmony` 缺省合法，无需也不应伪造。
5. **CH-B 未测**：Harmony/鸿蒙侧未做真机验证；不得宣称 Harmony OTA 可用。

## 1. 环境变量与占位约定（本地 shell 先设置）

```bash
SSH_USER='<ssh-user>'
HOST='<server-host>'
SSH_KEY='<path-to-ssh-private-key>'
SSH_PORT='22'
SSH_OPTS=(-i "$SSH_KEY" -p "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=accept-new)
SCP_OPTS=(-i "$SSH_KEY" -P "$SSH_PORT" -o BatchMode=yes -o StrictHostKeyChecking=accept-new)

OTA_DIR='/www/wwwroot/easyssh.cn/ota/mobile'
LEGACY_DIR='/www/wwwroot/easyssh.cn/ota/android'
NGINX_CONF='/www/server/panel/vhost/nginx/easyssh.cn.conf'
NGINX_BIN='/usr/bin/nginx'
BACKUP_ROOT='/www/backup/easyssh-ota'   # 建议的非 webroot 备份目录（待确认可写）
```

> 说明：`OTA_DIR`/`LEGACY_DIR` 为已有文档记录的生产路径；若实际不同，先以服务器实际配置为准并在执行前核对。远端命令若权限不足，仅在对应命令前加 `sudo`，不要改系统配置。
> Windows PowerShell 下可用 `ssh -i "$env:SSH_KEY" -p 22 "$env:SSH_USER@$env:HOST"`；`ssh`/`scp` 与 Linux 参数差异见各自帮助。以下命令以 POSIX shell 表述。

## 2. 通用规则（发布/回滚都必须遵守）

1. **唯一包名，不覆盖**：Android 包名固定为 `EasySSH-android-<Version>-<Channel>-<versionCode>-<sha256前8>.apk`；stable 与 beta 各自独立文件，**禁止把 stable 与 beta 包混用同名/互相覆盖**。目标文件已存在时先比对 sha256：一致才可复用，不一致立即停止。
2. **上传顺序**：先传包（临时名 → 原子 `mv`）并回读 sha256/size → 再传 `manifest.json.sig`（临时名 → 原子 `mv`，先于清单）→ **最后**传 `manifest.json`（临时名 → 原子 `mv`，唯一切换点）。
3. **每次写清单前**：先确认清单引用的所有包已上传且回读 sha256/size 一致；先备份当前 `manifest.json` 与 `manifest.json.sig`。
4. **清单只签一次**：`manifest.json` 原始字节签名；上传/下载不得转码、压缩改写或重新序列化；`.sig` 为 89B（88 字符 base64 + LF）。
5. **legacy 未动**：除非批准，任何操作都不触碰 `/ota/android/`；回滚 mobile 也不恢复/改动 legacy。
6. **禁止写进日志/文档**：私钥内容、keystore/credentials 口令、服务器口令。只用 `SSH_KEY` 路径。

## 3. [待执行] 标准发布流程（stable 5.4.1 批准后套用；beta 部署已完成仅作对照）

### 3.1 本地预检（Windows PowerShell）
```powershell
Set-Location 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH'
# 1) 确认待发布产物哈希与 §0.2 一致（不得手改清单/包）
Get-FileHash dist\ota\mobile-stable-pending\manifest.json -Algorithm SHA256   # 期望 8e127bef…a988
Get-FileHash dist\ota\mobile-stable-pending\manifest.json.sig -Algorithm SHA256 # 期望 85029ac8…7c97
Get-FileHash dist\ota\mobile-stable-pending\android\EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk -Algorithm SHA256 # 期望 4fd0f61f…a697
# 2) 签验自检（离线）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 -SelfTest
# 3) 查看待发布清单确认包 URL/版本/渠道/ABI（不打印私钥）
Get-Content dist\ota\mobile-stable-pending\manifest.json -Raw -Encoding UTF8 | ConvertFrom-Json |
  ForEach-Object { $_.platforms.PSObject.Properties.Name; $_.platforms.android.variants |
    Format-Table version,versionCode,channel,abi,minSdk,url,sha256,size }
```

### 3.2 备份线上当前 mobile manifest + sig
```bash
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  'set -e; cd /www/wwwroot/easyssh.cn/ota/mobile; TS=$(date +%Y%m%d-%H%M%S); cp -a manifest.json "manifest.json.bak-$TS"; cp -a manifest.json.sig "manifest.json.sig.bak-$TS"; printf "BACKUP_TS=%s\n" "$TS"; sha256sum manifest.json manifest.json.sig'
```
记录输出 `BACKUP_TS`（回滚时作为 `<PREV_TS>`）；同时记录备份文件 sha256。

### 3.3 上传 stable 5.4.1 APK（临时名 → 原子 mv → 回读）
```bash
PKG='EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk'
LOCAL="dist/ota/mobile-stable-pending/android/$PKG"
# 0) 若远端已存在同名：sha256 必须与本地一致，否则停止（禁止不同内容覆盖）
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  "cd /www/wwwroot/easyssh.cn/ota/mobile/android && if [ -f '$PKG' ]; then sha256sum '$PKG'; else echo MISSING; fi"
# 1) 上传到临时名
scp "${SCP_OPTS[@]}" "$LOCAL" "$SSH_USER@$HOST:/www/wwwroot/easyssh.cn/ota/mobile/android/.$PKG.upload"
# 2) 原子改名 + 远端 sha256/size
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  "set -e; cd /www/wwwroot/easyssh.cn/ota/mobile/android; test -f '.$PKG.upload'; mv -f '.$PKG.upload' '$PKG'; sha256sum '$PKG'; stat -c '%s' '$PKG'"
# 3) 线上回读（全量下载后算哈希；不要只看 HEAD）
curl -fsS "https://easyssh.cn/ota/mobile/android/$PKG" -o "/tmp/ota-rb-$PKG"
sha256sum "/tmp/ota-rb-$PKG"   # 期望 4fd0f61f675fe629c3d52e5cd127b94d85f5dea2292bacca2c60cdd9e27ba697
stat -c '%s' "/tmp/ota-rb-$PKG" # 期望 16532779
rm -f "/tmp/ota-rb-$PKG"
```
> beta 包 `EasySSH-android-5.4.1-beta-5040100-4fd0f61f.apk` 已在线；若 stable 清单仍引用它，按同样步骤确认远端 sha256 与 size 一致（只核对、不覆盖不同内容）。

### 3.4 上传 `.sig`（先于 manifest）
```bash
scp "${SCP_OPTS[@]}" "dist/ota/mobile-stable-pending/manifest.json.sig" \
  "$SSH_USER@$HOST:/www/wwwroot/easyssh.cn/ota/mobile/.manifest.json.sig.upload"
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  "set -e; cd /www/wwwroot/easyssh.cn/ota/mobile; test -f .manifest.json.sig.upload; mv -f .manifest.json.sig.upload manifest.json.sig; sha256sum manifest.json.sig; stat -c '%s' manifest.json.sig"
curl -fsS https://easyssh.cn/ota/mobile/manifest.json.sig | sha256sum   # 期望 85029ac855b0ae77e762216bf42b68d05b3c82966f84670f4d8a2eebf3c17c97
```

### 3.5 上传 `manifest.json`（最后，唯一原子切换点）
```bash
scp "${SCP_OPTS[@]}" "dist/ota/mobile-stable-pending/manifest.json" \
  "$SSH_USER@$HOST:/www/wwwroot/easyssh.cn/ota/mobile/.manifest.json.upload"
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  "set -e; cd /www/wwwroot/easyssh.cn/ota/mobile; test -f .manifest.json.upload; mv -f .manifest.json.upload manifest.json; TS=\$(date +%Y%m%d-%H%M%S); cp -a manifest.json \"manifest.json.deployed-\$TS\"; sha256sum manifest.json; stat -c '%s' manifest.json"
# 线上原始字节回读：应等于本地清单 sha256（8e127bef…a988）
curl -fsS https://easyssh.cn/ota/mobile/manifest.json -o /tmp/ota-manifest-rb.json
sha256sum /tmp/ota-manifest-rb.json
rm -f /tmp/ota-manifest-rb.json
```

### 3.6 回读门禁（必须全绿）
```powershell
Set-Location 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH'
# 预期输出 36/36 PASS 且末行 MOBILE-OTA-LIVE=PASS；-ExpectVersion 按本次版本
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\mobile-ota-verify-live.ps1 -ExpectVersion 5.4.1
```
```bash
# 响应头（no-cache 必须存在；最好同时 must-revalidate）
curl -sSI https://easyssh.cn/ota/mobile/manifest.json | grep -Ei '^(HTTP/|content-type|cache-control)'
curl -sSI https://easyssh.cn/ota/mobile/manifest.json.sig | grep -Ei '^(HTTP/|content-type|cache-control)'
# legacy 必须仍为 200（不能因 mobile 发布被打断）
curl -sS -o /dev/null -w 'legacy=%{http_code}\n' https://easyssh.cn/ota/android/manifest.json
# 服务器侧留痕（mtime/change 仅辅助；以字节级哈希为准）
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  "cd /www/wwwroot/easyssh.cn/ota/mobile && stat -c '%n size=%s mtime=%y change=%z' manifest.json manifest.json.sig android/EasySSH-android-5.4.1-stable-5040100-4fd0f61f.apk"
```
回读失败处理：立即停止后续操作，按 §4 用 3.2 的备份回滚；不得用“再传一次试试”掩盖失败。

### 3.7 legacy `/ota/android/` 更新（**待批准，当前未执行**）
仅在 stable 获批且 legacy 更新获批后执行；否则保持旧清单 200。
```bash
# 以 dist/ota/android-541/manifest.json 内 url 字段为准（当前对应包 EasySSH-android-5.4.1.apk）
PKG='EasySSH-android-5.4.1.apk'
# 1) 备份旧 legacy manifest
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  'set -e; cd /www/wwwroot/easyssh.cn/ota/android; TS=$(date +%Y%m%d-%H%M%S); cp -a manifest.json "manifest.json.bak-$TS"; printf "LEGACY_BACKUP_TS=%s\n" "$TS"; sha256sum manifest.json'
# 2) 先上传旧协议 APK（临时名→原子 mv→回读）
scp "${SCP_OPTS[@]}" "dist/ota/android-541/$PKG" "$SSH_USER@$HOST:/www/wwwroot/easyssh.cn/ota/android/.$PKG.upload"
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  "set -e; cd /www/wwwroot/easyssh.cn/ota/android; mv -f '.$PKG.upload' '$PKG'; sha256sum '$PKG'; stat -c '%s' '$PKG'"
curl -fsS "https://easyssh.cn/ota/android/$PKG" -o "/tmp/legacy-rb-$PKG"; sha256sum "/tmp/legacy-rb-$PKG"; rm -f "/tmp/legacy-rb-$PKG"  # 期望 4fd0f61f…a697 / 16532779
# 3) 最后上传 legacy manifest（临时名→原子 mv→回读原始字节）
scp "${SCP_OPTS[@]}" "dist/ota/android-541/manifest.json" "$SSH_USER@$HOST:/www/wwwroot/easyssh.cn/ota/android/.manifest.json.upload"
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  "set -e; cd /www/wwwroot/easyssh.cn/ota/android; mv -f .manifest.json.upload manifest.json; sha256sum manifest.json; stat -c '%s' manifest.json"
curl -fsS https://easyssh.cn/ota/android/manifest.json | sha256sum   # 期望 49b6af1be020e080594d7365f0ce6a93e8804f2f418421731d1decf70f42eae9
```

## 4. [待执行] 回滚 Runbook

> 回滚原则：**先备份当前 manifest+sig → 恢复上一份 / 移除 `/ota/mobile` → legacy 未动 → nginx 恢复备份并 `nginx -t` + reload → 每次写清单前先上传并回读包 → 禁止把 stable 与 beta 包混用同名**。
> 回滚语义：新客户端要求 `versionCode` 严格递增，已升级用户不会自动降级；回滚清单=停止推送/恢复上一份清单，不代表客户端降级。功能缺陷应发更高 versionCode 热修。

### 4.1 回滚 mobile 清单到上一备份（常规）
```bash
# 1) 备份当前线上 manifest+sig（保留现场）
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  'set -e; cd /www/wwwroot/easyssh.cn/ota/mobile; TS=$(date +%Y%m%d-%H%M%S); cp -a manifest.json "manifest.json.pre-rollback-$TS"; cp -a manifest.json.sig "manifest.json.sig.pre-rollback-$TS"; printf "PRE_ROLLBACK_TS=%s\n" "$TS"'
# 2) 恢复上一份备份（<PREV_TS> 为 §3.2 记录的 BACKUP_TS；恢复前确认备份文件存在且哈希符合当时记录）
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  'set -e; cd /www/wwwroot/easyssh.cn/ota/mobile; cp -a "manifest.json.bak-<PREV_TS>" .manifest.json.rollback.tmp; mv -f .manifest.json.rollback.tmp manifest.json; cp -a "manifest.json.sig.bak-<PREV_TS>" .manifest.json.sig.rollback.tmp; mv -f .manifest.json.sig.rollback.tmp manifest.json.sig; sha256sum manifest.json manifest.json.sig; stat -c "%s" manifest.json manifest.json.sig'
# 3) 回读
curl -fsS https://easyssh.cn/ota/mobile/manifest.json | sha256sum   # 应等于备份 manifest 的 sha256（如 beta 部署前旧值）
curl -fsS https://easyssh.cn/ota/mobile/manifest.json.sig | sha256sum
curl -sS -o /dev/null -w 'legacy=%{http_code}\n' https://easyssh.cn/ota/android/manifest.json   # 必须仍 200
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\mobile-ota-verify-live.ps1
```
> 恢复的旧清单引用的包应仍在原 URL（包文件不可变、不删除）；若旧包已不在，必须先按 §3.3 从本地归档重新上传并回读，再切清单。

### 4.2 回滚 = 移除 `/ota/mobile`（撤下整个 mobile 入口）
```bash
# 1) 先把清单移出 webroot 到非公开备份目录（避免通过 /ota/mobile/disabled/... 被直接访问；目录不存在则创建）
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  'set -e; mkdir -p /www/backup/easyssh-ota; TS=$(date +%Y%m%d-%H%M%S); cd /www/wwwroot/easyssh.cn/ota/mobile; cp -a manifest.json "/www/backup/easyssh-ota/manifest.json.withdrawn-$TS"; cp -a manifest.json.sig "/www/backup/easyssh-ota/manifest.json.sig.withdrawn-$TS"; rm -f manifest.json.sig manifest.json; printf "WITHDRAWN_TS=%s\n" "$TS"; ls -l /www/backup/easyssh-ota/*withdrawn-$TS*'
# 2) 回读：mobile 清单/sig 应为 404；legacy 必须仍 200；包文件保留不动
curl -sS -o /dev/null -w 'mobile_manifest=%{http_code}\n' https://easyssh.cn/ota/mobile/manifest.json   # 期望 404
curl -sS -o /dev/null -w 'mobile_sig=%{http_code}\n' https://easyssh.cn/ota/mobile/manifest.json.sig   # 期望 404
curl -sS -o /dev/null -w 'legacy=%{http_code}\n' https://easyssh.cn/ota/android/manifest.json          # 期望 200
```
恢复（若撤回后要重新上线）：从 `/www/backup/easyssh-ota/manifest.json.withdrawn-<TS>` 与 `.sig.withdrawn-<TS>` 先恢复到临时名再 `mv` 回 `/www/wwwroot/easyssh.cn/ota/mobile/`，随后按 §3.6 回读（注意先恢复 `.sig` 再恢复 `manifest.json`）。

### 4.3 回滚 nginx 配置（恢复 no-cache 改动前状态）
```bash
# 1) 备份当前配置 → 用既有备份覆盖 → nginx -t → reload（实际二进制 /usr/bin/nginx）
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  'set -e; CONF=/www/server/panel/vhost/nginx/easyssh.cn.conf; BK=/www/server/panel/vhost/nginx/easyssh.cn.conf.bak-ota-20261220-080549; TS=$(date +%Y%m%d-%H%M%S); test -f "$BK"; test -f "$CONF"; cp -a "$CONF" "$CONF.bak-pre-rollback-$TS"; cp -a "$BK" "$CONF"; /usr/bin/nginx -t; /usr/bin/nginx -s reload; printf "NGINX_ROLLBACK_OK ts=%s\n" "$TS"'
# 2) 回读：应恢复旧配置响应头（不再带本次新增 no-cache）；确认站点仍 200
curl -sSI https://easyssh.cn/ota/mobile/manifest.json | grep -Ei '^(HTTP/|cache-control|content-type)'
```
> 若 SSH 用户无权限执行 `/usr/bin/nginx`，在对应命令前加 `sudo`（仅该命令），不要修改其它系统配置。`nginx -t` 失败时不得 reload，应先恢复当前配置。

### 4.4 回滚此次 stable/legacy 更新（若已执行 §3）
- mobile stable 更新回滚：按 §4.1 恢复 stable 发布前的 `manifest.json.bak-<PREV_TS>` + `.sig`；stable 新包可保留（未被清单引用即不服务）。
- legacy 更新回滚：仅在 legacy 获准更新后适用：
```bash
ssh "${SSH_OPTS[@]}" "$SSH_USER@$HOST" \
  'set -e; cd /www/wwwroot/easyssh.cn/ota/android; cp -a manifest.json "manifest.json.pre-rollback-$(date +%Y%m%d-%H%M%S)"; cp -a "manifest.json.bak-<LEGACY_BACKUP_TS>" .manifest.json.rollback.tmp; mv -f .manifest.json.rollback.tmp manifest.json; sha256sum manifest.json'
curl -sS -o /dev/null -w 'legacy=%{http_code}\n' https://easyssh.cn/ota/android/manifest.json   # 期望 200
```
- nginx 回滚后，回读依赖 `Cache-Control` 的 `mobile-ota-verify-live.ps1` 可能 FAIL（旧配置无 no-cache）；这属于预期配置差异，恢复顺序上应先恢复清单/入口，再按需决定是否重新加 no-cache。

## 5. 回读命令速查

```bash
# 1) 原始清单字节哈希
curl -fsS https://easyssh.cn/ota/mobile/manifest.json | sha256sum
# 2) .sig 大小与哈希（应 89B）
curl -fsS https://easyssh.cn/ota/mobile/manifest.json.sig | tee /tmp/ota.sig | sha256sum; stat -c '%s' /tmp/ota.sig; rm -f /tmp/ota.sig
# 3) 响应头
curl -sSI https://easyssh.cn/ota/mobile/manifest.json | grep -Ei '^(HTTP/|content-type|cache-control)'
# 4) legacy 状态
curl -sS -o /dev/null -w '%{http_code}\n' https://easyssh.cn/ota/android/manifest.json
# 5) 包全量回读（逐个包 URL）
PKG='EasySSH-android-5.4.1-beta-5040100-4fd0f61f.apk'
curl -fsS "https://easyssh.cn/ota/mobile/android/$PKG" -o "/tmp/rb-$PKG"; sha256sum "/tmp/rb-$PKG"; stat -c '%s' "/tmp/rb-$PKG"; rm -f "/tmp/rb-$PKG"
```
```powershell
# Windows 侧门禁（推荐作为最终判据；输出 MOBILE-OTA-LIVE=PASS 才算通过）
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\mobile-ota-verify-live.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\mobile-ota-verify-live.ps1 -ExpectVersion 5.4.1
```
- `MOBILE-OTA-LIVE=PASS` 只证明清单签名/字段/平台/包摘要/大小/缓存头/legacy 状态全部通过；不代表真机系统安装通过（CH-A 当前被纯净模式阻断）。
- 服务器 `stat` 的 `Change` 时间与字节级哈希一起留痕；不以 `Last-Modified` 单独判完成。

## 6. 操作记录模板（每次发布/回滚填写）

```
时间(UTC+8) | 操作 | 执行人 | 审批 | 结果 | 证据
- 备份: BACKUP_TS=..., manifest.json sha256=..., manifest.json.sig sha256=...
- 上传包: 文件名, 远端 sha256/size, URL 回读 sha256/size
- 上传 .sig: 远端 sha256/size, URL 回读 sha256/size
- 上传 manifest: 前/后 sha256, URL 回读 sha256, verify-live 结果(36/36 PASS?)
- headers: Cache-Control=..., Content-Type=...
- legacy: HTTP 200 + sha256
- 是否回滚: 否/是（原因、使用的 PREV_TS、回滚后 sha256 与 verify-live 结果）
```

## 7. 未做 / 明确不做（截至本文档写入）
- 本文档只写文档：**未执行**任何部署、上传、删除、nginx 修改、回滚或联网回读；§3/§4/§5 中除标注 **[已执行]** 的 §0.1 事实外均为待执行模板。
- 未改代码/客户端/Rust/构建配置；未构建 APK/HAP；未上传 stable 5.4.1；未更新 legacy `/ota/android/manifest.json`；未改 Harmony（无 release 正式证书，debug HAP 不发布）；未测 CH-B。
- 执行前仍需：LB 裁定系统安装方式、stable 发布批准；执行人核对服务器实际路径/权限、确认备份可写；操作后按 §3.6/§5 回读并留痕。