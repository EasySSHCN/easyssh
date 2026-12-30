# EasySSH Windows 5.4.1 构建与 StageOnly 记录（2026-12-20）

> 执行：windows-release 子代理。
> 最新状态：**Windows 5.4.1 发布完成：intake exit 0，gateway 已落位到 `releases/v5.4.1`（未切换 current、未重启），www `source.zip` 已存在并入 `SHA256SUMS`，官网 `latestVersion=5.4.1`，`verify-release` 4/4 PASS；移动端清单/页面区块保持 5.4.1。**
> 残留：`sync.js` 仍对缺少 source 包的历史版本（5.3.1/5.3.2 等）输出 2 条 `easyssh4` ENOENT 警告；5.4.1 源包已复用并在 `SHA256SUMS`/site-data 中，EISDIR 已消失。未 commit/push、未启动被测 exe。
> 本机全程未启动被测 Windows exe；`-SkipSmoke` 按 LB 规则使用。

## 1. 最新命令与退出码

| 步骤 | 命令（工作目录 EasySSH） | 退出码 |
|---|---|---:|
| 准备 | `$env:EASYSSH_BACKUP_ROOT='P:\EasySSH-release-backup'; powershell -NoProfile -ExecutionPolicy Bypass -File scripts\prepare-release.ps1 -Version 5.4.1 -NoteFile docs\release-notes-v5.4.1.md` | 0 |
| 构建（修复前） | `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\build-v4-local.ps1` | 0 |
| 构建（打包前脱敏后） | 同上 | **0** |
| StageOnly（smoke-gate `return`） | `... scripts\push-release.ps1 -Version 5.4.1 -StageOnly -SkipSmoke` | 1 |
| StageOnly（gateway `.cargo` 误报） | 同上 | 1 |
| StageOnly（嵌套 sums 路径 bug） | 同上 | 1 |
| StageOnly（本次最新） | 同上 | **0**（主文件上传完成；gateway 目录上传失败未计入退出码） |

最新日志：
- 构建：`P:\EasySSH-release-backup\build-v5.4.1-20261220-rerun.log`
- 最新 StageOnly：`P:\EasySSH-release-backup\push-stageonly-v5.4.1-20261220-rerun4.log`
- 早期日志：`build-v5.4.1-20261220.log`、`push-stageonly-v5.4.1-20261220.log`、`...-rerun.log`、`...-rerun2.log`、`...-rerun3.log`
- README 原备份：`P:\EasySSH-release-backup\README-5.4.1-20261220-205723.md`

## 2. 脚本改动

### 2.1 `scripts\smoke-gate.ps1`（`-SkipSmoke` 退出码）

当前 44-49 行：

```powershell
if ($SkipSmoke) {
    Write-Host '⚠ --skip-smoke：已跳过冒烟门禁（仅限应急发布，已在执行记录留痕）' -ForegroundColor Yellow
    Write-GateLog '冒烟门禁' '已跳过' '调用方显式指定 skip-smoke（应急发布）'
    $global:LASTEXITCODE = 0
    exit 0
}
```

- 原第 47 行为 `return`；现第 47 行 `$global:LASTEXITCODE = 0`，第 48 行 `exit 0`。
- 保留“已跳过”日志留痕；正常冒烟逻辑未改。
- BOM=`EF BB BF`；PS5.1 Parser 0 错误；直接调用验证 `GATE_LASTEXITCODE=0`。

### 2.2 `scripts\desensitize-exe.ps1`（追加等长规则）

第 19-21 行新增：

```powershell
@{ old = '.cargo';            new = '_cargo' },
@{ old = 'B:\Users';          new = 'C:\Users' },
@{ old = 'B:\dev';            new = 'C:\dev' }
```

- 三条均等长；保留既有规则、等长断言与 needles，未改门禁逻辑。
- gateway 副本预测试：`LEAK-BEFORE=2202` → `LEAK-AFTER=0`，`SCRUB-RESULT=PASS`；复扫 CLEAN。
- BOM=`EF BB BF`。

### 2.3 `scripts\build-v4-local.ps1`（打包前脱敏）

- 第 67-75 行：在 `Copy-Item $exe ...$stage\EasySSH.exe` 后、生成 portable/update/zip/NSIS 前调用脱敏器，检查退出码与 `SCRUB-RESULT=PASS`，失败 `exit 1`。
- 第 182-190 行：gateway `$gbin` 复制到 `$gstage` 前先脱敏，通过后才生成 gateway `SHA256SUMS.txt` 与 zip。
- 未改其它逻辑；BOM=`EF BB BF`；PS5.1 语法解析 0 错误。

### 2.4 `scripts\push-release.ps1`（嵌套清单相对路径基准）

第 227 行由：

```powershell
$path = if ([System.IO.Path]::IsPathRooted($rel)) { $rel } else { Join-Path $incoming $rel }
```

改为：

```powershell
$path = if ([System.IO.Path]::IsPathRooted($rel)) { $rel } else { Join-Path $sf.DirectoryName $rel }
```

- 只改这一行；仅调整相对路径基准为清单所在目录，绝对路径仍原样，保留全部校验逻辑。
- BOM=`EF BB BF`；PS5.1 语法解析 0 错误。

## 3. 重建产物（当前，已脱敏）

| 产物 | 大小（字节） | 修改时间 | SHA256 |
|---|---:|---|---|
| `dist\EasySSH-5.4.1\EasySSH.exe` | 10,886,144 | 2026-12-20 21:51:06 | `b16becbc15aa8c8162ae9a76a5bb080b3d14c631a4540f95747783c075d70e70` |
| `dist\EasySSH-5.4.1-portable.exe` | 10,886,144 | 2026-12-20 21:51:06 | `b16becbc15aa8c8162ae9a76a5bb080b3d14c631a4540f95747783c075d70e70` |
| `dist\EasySSH-5.4.1-update.exe` | 10,886,144 | 2026-12-20 21:51:06 | `b16becbc15aa8c8162ae9a76a5bb080b3d14c631a4540f95747783c075d70e70` |
| `dist\EasySSH-5.4.1-win32-x64-portable.zip` | 4,713,843 | 2026-12-20 21:51:34 | `3f0e01e30ee2c3966163bbfe46c5237ac6b2af65f2e2a5e51a9c8ee39bf11d78` |
| `dist\EasySSH-5.4.1-source.zip` | 110,282,143 | 2026-12-20 21:51:44 | `c73d652d00645b7be722bd4095e347c0cbd1ed9212184fa53ccc56b4ea6a346e` |
| `dist\EasySSH-5.4.1.exe`（NSIS） | 3,585,410 | 2026-12-20 21:53:28 | `dfdf9e21da789a9910c4dea920de4edd87a83f1ec05927b6502f7a6c36c44a6c` |
| `dist\EasySSH-5.4.1-gateway-deploy.zip` | 3,621,379 | 2026-12-20 21:53:20 | `b257bb4d7111d1e851ab999ba1644cb7c56223fa6877d722a9a6433acd3c86de` |
| `dist\EasySSH-gateway-5.4.1\easyssh-gateway.exe` | 9,353,216 | 2026-12-20 21:53:00 | `ab91e0ce79077d77d89bf3f1c11edc4d49fb9eea6058dfc6a810a60fd202c3e9` |

## 4. 构建复核（全部 CLEAN，gateway sums 7/7）

对 `stage\EasySSH.exe`、portable、update、NSIS、gateway 五个 exe 逐个运行 `desensitize-exe.ps1 -Check`：均 `LEAK-ASCII=0 / LEAK-UTF16=0 / LEAK-BEFORE=0 / SCRUB-RESULT=CLEAN`，退出码 0。

zip 内件复核（只读解压至 `P:\EasySSH-release-backup\zip-extract-check-5.4.1\EasySSH.exe`，未运行）：长度 10,886,144，哈希 `b16becbc…`，`-Check` CLEAN。

gateway `SHA256SUMS.txt` 本地 7/7 MATCH，`GATEWAY_SUMS_BAD=0`，其中 gateway exe 记录当前哈希 `ab91e0ce…`。

## 5. 最新 StageOnly 输出

```text
==> 发布件脱敏门禁：4 个 exe
     EasySSH-5.4.1-portable.exe: LEAK-BEFORE=0（已干净）
     EasySSH-5.4.1-update.exe: LEAK-BEFORE=0（已干净）
     EasySSH-5.4.1.exe: LEAK-BEFORE=0（已干净）
     easyssh-gateway.exe: LEAK-BEFORE=0（已干净）
     EasySSH-5.4.1-portable.exe: 双维度复扫 CLEAN（ASCII=0 UTF16=0）
     EasySSH-5.4.1-update.exe: 双维度复扫 CLEAN（ASCII=0 UTF16=0）
     EasySSH-5.4.1.exe: 双维度复扫 CLEAN（ASCII=0 UTF16=0）
     easyssh-gateway.exe: 双维度复扫 CLEAN（ASCII=0 UTF16=0）
     SHA256SUMS.txt: 清单与当前字节一致（7 行）
     SHA256SUMS.txt: 反向核通过（目录内产物均在清单内）
==> 已上传到 /opt/dsh/workspace/incoming/v5.4.1
  [remote] total 137220
  [remote] -rw-r--r-- 1 root root   3585410 Dec 20 22:18 EasySSH-5.4.1.exe
  [remote] -rw-r--r-- 1 root root  10886144 Dec 20 22:14 EasySSH-5.4.1-portable.exe
  [remote] -rw-r--r-- 1 root root 110282143 Dec 20 22:17 EasySSH-5.4.1-source.zip
  [remote] -rw-r--r-- 1 root root  10886144 Dec 20 22:18 EasySSH-5.4.1-update.exe
  [remote] -rw-r--r-- 1 root root   4713843 Dec 20 22:18 EasySSH-5.4.1-win32-x64-portable.zip
  [remote] -rw-r--r-- 1 root root     25224 Dec 20 22:18 features.html
  [remote] -rw-r--r-- 1 root root    104730 Dec 20 22:18 README.md
  [remote] 1
✅ StageOnly: 交付目录已就绪,未执行 intake。
PUSH_STAGE_EXIT=0
```

### 上传异常（退出码未捕获）

scp 同时报错，但 `push-release.ps1` 未检查其退出码且仍 `exit 0`：

```text
scp.exe: realpath /opt/dsh/workspace/incoming/v5.4.1/EasySSH-gateway-5.4.1: No such file
scp.exe: upload "/opt/dsh/workspace/incoming/v5.4.1/EasySSH-gateway-5.4.1": path canonicalization failed
scp.exe: failed to upload directory ...\dist\incoming-v5.4.1\EasySSH-gateway-5.4.1 to /opt/dsh/workspace/incoming/v5.4.1/
```

只读复核远端（`ssh ls -la`）：远端存在 8 个顶层/英文页文件，**不存在 `/opt/dsh/workspace/incoming/v5.4.1/EasySSH-gateway-5.4.1`**，也没有 gateway zip。即：主交付已上传，gateway 套件未上传，当前 StageOnly **不完整**。（本地 `dist\EasySSH-5.4.1-gateway-deploy.zip` 存在且哈希 `b257bb4d…`，但 push 脚本按逻辑只上传目录套件。）

## 6. 远端 incoming 清单与哈希核对

远端 `/opt/dsh/workspace/incoming/v5.4.1`（`ls -la` + `sha256sum` 只读回读）：

| 远端文件 | 字节 | SHA256 | 与本地一致 |
|---|---:|---|---|
| `EasySSH-5.4.1.exe` | 3,585,410 | `dfdf9e21da789a9910c4dea920de4edd87a83f1ec05927b6502f7a6c36c44a6c` | 是 |
| `EasySSH-5.4.1-portable.exe` | 10,886,144 | `b16becbc15aa8c8162ae9a76a5bb080b3d14c631a4540f95747783c075d70e70` | 是 |
| `EasySSH-5.4.1-update.exe` | 10,886,144 | `b16becbc15aa8c8162ae9a76a5bb080b3d14c631a4540f95747783c075d70e70` | 是 |
| `EasySSH-5.4.1-win32-x64-portable.zip` | 4,713,843 | `3f0e01e30ee2c3966163bbfe46c5237ac6b2af65f2e2a5e51a9c8ee39bf11d78` | 是 |
| `EasySSH-5.4.1-source.zip` | 110,282,143 | `c73d652d00645b7be722bd4095e347c0cbd1ed9212184fa53ccc56b4ea6a346e` | 是 |
| `features.html` | 25,224 | `d51d52f3f6472ad0895f4cdb547608349f5bc7b7bd5b26c7e7af6c727660027d` | 是 |
| `README.md` | 104,730 | `5839fc1248909ac057eb82b2bad5b79651d7ba7e4371840c9f51a44c65303752` | 是 |
| `en/features.html` | 32,301 | `51d66a1b28cf8e63e6ec88854b7a6e7c337e2a8578dc7f2afc121b8dc7300f37` | 是 |
| `EasySSH-gateway-5.4.1/*` | — | — | **远端缺失** |

## 7. 未做项与运行状态

- 未执行 intake、未 `git commit`、未 `git push`。
- 未清理任何产物或备份；未在本机启动 EasySSH 被测 exe。
- 检查 `Get-Process`：无 `easyssh` / `EasySSH-gateway` 进程。
- 本任务无后台作业仍在运行。

## 8. 正式发布尝试（2026-12-20 22:20-22:23）：intake 失败，官网未切换

### 8.1 gateway 手工补齐上传：成功

命令：`ssh -i ... root@la.trae.show "mkdir -p /opt/dsh/workspace/incoming/v5.4.1/EasySSH-gateway-5.4.1"`，随后 `scp -i ... <本地 8 个文件> root@la.trae.show:/opt/dsh/workspace/incoming/v5.4.1/EasySSH-gateway-5.4.1/`；`MKDIR_EXIT=0`、`SCP_EXIT=0`。

远端回读：8 个文件全部到位，`easyssh-gateway.exe` SHA256=`ab91e0ce79077d77d89bf3f1c11edc4d49fb9eea6058dfc6a810a60fd202c3e9`，`SHA256SUMS.txt` SHA256=`74a48a08c3280290399cea12614a127cc9d2c74e306906de007079feaf53b99d`；包内 `SHA256SUMS.txt` 覆盖的 7 个文件与本地逐项一致（7/7）。

### 8.2 intake 失败：exit 2

命令：`ssh -i ... root@la.trae.show "bash /opt/dsh/workspace/easyssh-site/tools/intake-release.sh /opt/dsh/workspace/incoming/v5.4.1 2>&1"` → **exit 2**。日志：`P:\EasySSH-release-backup\intake-v5.4.1-20261220.log`。

关键原文：

```text
==> 版本 v5.4.1
==> [0/5] 发布前快照已保存: snapshot-v5.4.1-20261220-222200 (发布前版本 v5.3.10)
==> [1/5] 落位产物
    已用交付的源码包更新 site/downloads
    本版无网关部署套件，跳过网关落位
==> [2/5] 功能总览页检查
    已用交付的 features.html 更新功能页
    已用交付的 en/features.html 更新英文功能页
==> [3/5] 官网同步
[sync] 失败: SystemError [ERR_FS_EISDIR]: Path is a directory: rm returned EISDIR (is a directory) /www/wwwroot/easyssh.cn/downloads/ops
    at Object.rmSync (node:fs:1241:5)
    at main (/opt/dsh/workspace/easyssh-site/tools/sync.js:638:10)
```

- 读数：`sync.js:638` 清理“不在期望清单”的旧文件时，对目录 `/www/wwwroot/easyssh.cn/downloads/ops` 调用 `fs.rmSync(..., { force: true })`（未递归），报 `EISDIR`。
- gateway 未被 intake 落位；只读查看 `intake-release.sh:80` 的目录 glob 为 `[Ee]asyssh-gateway-*`，而交付目录名为 `EasySSH-gateway-5.4.1`（`SSH` 大写），未匹配，因而输出“本版无网关部署套件”。未修改服务器脚本。

### 8.3 当前官网状态（只读回读）

- `https://easyssh.cn/data/site-data.json`：200，122,315B，`latestVersion` 仍为 **5.3.10**；webroot `/www/wwwroot/easyssh.cn/data/site-data.json` 同值。
- `https://easyssh.cn/downloads/SHA256SUMS`：仍为旧 667B，所有行均为 5.3.10 产物（未写入 5.4.1 哈希）。
- webroot `/www/wwwroot/easyssh.cn/downloads/` 已出现 5.4.1 新文件（intake 部分落位），但下载页四张 Windows 卡片依赖 site-data，仍为 5.3.10。
- `download.html` / `en/download.html` mtime 仍为 2026-12-20 09:35，未见本次 intake 覆盖；移动端区块保留 5.4.1 的 Android 直链与统一 OTA 提示。移动端区块当前未丢。
- `/ota/mobile/manifest.json`：200，7,383B，`version=5.4.1`；`/ota/android/manifest.json`（legacy）：200，913B。
- 发布前快照已由 intake 建立：`snapshot-v5.4.1-20261220-222200`（发布前 v5.3.10）；更早备份目录 `/root/ota-backups/20261220-stable-20261220-093238` 存在（因 download 页未被覆盖，本轮未执行恢复）。

### 8.4 verify-release 结果（intake 失败后只读运行）

`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-release.ps1 -Version 5.4.1` → **exit 1**，日志 `P:\EasySSH-release-backup\verify-release-v5.4.1-20261220.log`：

```text
[FAIL] 首页/官网版本 — site-data latestVersion=5.3.10 期望 5.4.1
[FAIL] changelog 新版本 — site-data changelog 未含 v5.4.1（置顶: 5.3.10）
[PASS] 下载白名单 EasySSH-5.4.1-portable.exe — 返回 ok:true
[PASS] 下载白名单 EasySSH-5.4.1-win32-x64-portable.zip — 返回 ok:true
✗ verify-release v5.4.1 失败 2/4 项
```

### 8.5 未做项

- 未运行 `scripts\sync-webroot-sitedata.ps1`：intake 未成功，且源/目标 site-data 仍同为 5.3.10，继续同步无法完成发布，避免在失败中间态上再做写入。
- 未自行修改服务器 `intake-release.sh` / `sync.js`，未删除或移动 `downloads/ops` 目录，未恢复备份页面。
- 未 `git commit`、未 `git push`。
- 未启动被测 Windows exe；当前无 EasySSH 进程，无后台作业在运行。
- 官网正式版本仍为 5.3.10，本次 Windows 5.4.1 发布**未完成**。

## 9. 重试修复与正式上线（2026-12-20 22:24-22:31）

### 9.1 gateway 远端补齐（再次确认）

再次 `ssh mkdir -p` + `scp` 上传本地 8 个文件到 `/opt/dsh/workspace/incoming/v5.4.1/EasySSH-gateway-5.4.1/`：`MKDIR_EXIT=0`、`SCP_EXIT=0`。远端 `ls` 确认 8 个文件；`easyssh-gateway.exe`=`ab91e0ce79077d77d89bf3f1c11edc4d49fb9eea6058dfc6a810a60fd202c3e9`，`SHA256SUMS.txt`=`74a48a08c3280290399cea12614a127cc9d2c74e306906de007079feaf53b99d`，包内 7 个文件逐项与本地一致。

### 9.2 服务器 sync.js 备份与修复

- 备份：`/opt/dsh/workspace/easyssh-site/tools/sync.js.bak-20261220-ota`（dsh:dsh 600，32020B，SHA256=`336a76882e81cc97ec7abed66366709cea536f563e844765055980a5e268ad84`）。
- 修改：`sync.js:637` 在旧产物清理循环中新增一行：

```js
if (fs.statSync(path.join(DOWNLOADS_DIR, n)).isDirectory()) continue;
```

- 仅此一行；`node --check sync.js` 通过（exit 0）；新文件 dsh:dsh 600，32094B，SHA256=`2c1e6971634faf3a0f0aba716a37a108dd11f819583eee0c3445066001d59852`。
- `diff -u` 只有这一行新增；未改其它逻辑。

### 9.3 intake 重试：成功（exit 0）

命令：`ssh ... "bash /opt/dsh/workspace/easyssh-site/tools/intake-release.sh /opt/dsh/workspace/incoming/v5.4.1 2>&1"` → **exit 0**。日志：`P:\EasySSH-release-backup\intake-v5.4.1-20261220-rerun.log`。

关键输出：

```text
==> [0/5] 发布前快照已保存: snapshot-v5.4.1-20261220-222640 (发布前版本 v5.3.10)
==> [1/5] 落位产物
    已用交付的源码包更新 site/downloads
    本版无网关部署套件，跳过网关落位
==> [3/5] 官网同步
[sync] 已更新 SHA256SUMS
[sync] 已更新 site-data.json (latestVersion=5.4.1)
[sync] 同步完成，检测到变更。
==> [4/5] 自检
    加密协议自测 ✓
OK
==> [5/5] 校验 latestVersion
✔ v5.4.1 发布完成: latestVersion=5.4.1, 升级接口已指向新版
```

gateway 仍未落位：`intake-release.sh` 的目录 glob `[Ee]asyssh-gateway-*` 未匹配 `EasySSH-gateway-5.4.1`，`/opt/dsh/workspace/easyssh-gateway/releases/v5.4.1` 不存在；本轮仅上传、未绕过该识别逻辑。

### 9.4 webroot site-data 同步：PASS

`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\sync-webroot-sitedata.ps1` → **exit 0**，输出 `SYNC-RESULT=PASS webroot_version=5.4.1`（`src=5.4.1 dst=5.3.10 → copied=1 → final=5.4.1`）。日志：`P:\EasySSH-release-backup\sync-webroot-sitedata-v5.4.1-20261220.log`。

### 9.5 verify-release：4/4 PASS（exit 0）

`powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-release.ps1 -Version 5.4.1` → **exit 0**。日志：`P:\EasySSH-release-backup\verify-release-v5.4.1-20261220-rerun.log`。

```text
[PASS] 首页/官网版本 — site-data latestVersion=5.4.1
[PASS] changelog 新版本 — site-data changelog 含 v5.4.1（changelog 置顶版本: 5.4.1）
[PASS] 下载白名单 EasySSH-5.4.1-portable.exe — 返回 ok:true
[PASS] 下载白名单 EasySSH-5.4.1-win32-x64-portable.zip — 返回 ok:true
✅ verify-release v5.4.1 全部 PASS（4 项）
```

### 9.6 截至 22:31 的中间官网回读（最终状态见第 10 节）

- `https://easyssh.cn/data/site-data.json`：`latestVersion=5.4.1`、`update.latestVersion=5.4.1`、changelog 置顶 5.4.1；webroot 文件 SHA256=`c949be0caac7cd92a4d269805daa9f8601a30fb3f22c06221404b3fef3740ab0`。
- 四张 Windows 卡片所需的 `latest` 数据均为 5.4.1：`exe`=dfdf9e21…（NSIS）、`zip`=3f0e01e3…、`portable`=b16becbc…、`upgradeExe`=b16becbc…（字段文件名为 `EasySSH-5.4.1*.exe`/`.zip`）。
- `/downloads/SHA256SUMS`：已更新（SHA256=`3c2524ecf8cd1dd1d8b081426a07c4d881d953649e35da60852ede1b47cf9eed`），含 5.4.1 的 portable/update/update.exe.enc/zip/exe 五行哈希。
- `/download.html`：23,113B，SHA256=`2797e9ffe64f6717f474b04d382c18156becc4cd280cc4b18fe4dba3c77f6d0e`；`/en/download.html`：19,679B，SHA256=`872255c57663796952906c2956b350979871986cc0b195e15e15091dc655c5d2`。两页均含 `/ota/mobile/manifest.json`（各 2 处）与 `EasySSH-android-5.4.1`（各 1 处），移动端区块完整。
- 服务器 `site/download.html` / `site/en/download.html` 在备份后已与 webroot 同步为相同哈希（原页备份 `download.html.bak-20261220-ota`、`en/download.html.bak-20261220-ota`），避免后续源页同步覆盖移动端区块；未使用旧 OTA 备份覆盖页面（旧备份不含 5.4.1 移动端区块）。
- `/ota/mobile/manifest.json`：HTTP 200，7,383B，Android stable/beta `version=5.4.1`、`versionCode=5040100`；`/ota/android/manifest.json`（legacy）：HTTP 200，913B，`version=5.4.1`、`versionCode=5040100`。

### 9.7 中间残留异常（已在第 10 节解除）

- gateway 已上传到 `incoming/v5.4.1/EasySSH-gateway-5.4.1` 且 8 文件/7 sums 一致，但 intake 未落位（见 9.3），官方 gateway releases 目录仍无 v5.4.1。
- webroot `/www/wwwroot/easyssh.cn/downloads/` 中 `EasySSH-5.4.1-source.zip` 不存在，`/downloads/SHA256SUMS` 也未包含该 source 项（intake 的 sync 警告 `ENOENT ... /opt/dsh/workspace/easyssh4`；site/downloads 中源包存在，webroot 无）。这是当前官网发布残留缺口，已如实记录，未改服务器脚本。
- 未 `git commit`、未 `git push`；未启动被测 Windows exe；当前无 EasySSH 进程、无后台作业运行。

## 10. 补齐 gateway 与 source 缺口（2026-12-20 22:35-22:40）

### 10.1 intake-release.sh 备份与修改

- 备份：`/opt/dsh/workspace/easyssh-site/tools/intake-release.sh.bak-20261220-ota2`
  - 原文件 SHA256=`5fa8f1dec0a348f89b79a0336789506f90f97554b77d78d7ffe8888d2b43e959`（dsh:dsh 711，9275B）。
- 修改后：`/opt/dsh/workspace/easyssh-site/tools/intake-release.sh`
  - SHA256=`3f0d2fdd579e4cd9a460e6222c7997c62fcb002478d638a119f2689deae1d358`（dsh:dsh 711，9587B）。
  - `bash -n` 通过。
- 三处修改：
  1. 源码包落位（原 63-66 行）：增加 `cp -f "$IN/EasySSH-$VER-source.zip" "/www/wwwroot/easyssh.cn/downloads/EasySSH-$VER-source.zip"`，并更新提示为“更新 site/downloads 与 webroot downloads”。
  2. 网关目录匹配（原 80 行）：循环增加 `"$IN"/EasySSH-gateway-*`（同时保留原 `[Ee]asyssh-gateway-*`）。
  3. 网关校验（原 91 行）：支持 `SHA256SUMS` 与 `SHA256SUMS.txt`，选中的清单先 `tr -d "\r"` 生成 `SHA256SUMS.lf`，再 `sha256sum -c`；提示输出实际清单名。未改其它逻辑。

### 10.2 intake 重跑：exit 0，gateway/source 补齐

命令：`ssh ... "bash /opt/dsh/workspace/easyssh-site/tools/intake-release.sh /opt/dsh/workspace/incoming/v5.4.1 2>&1"` → **exit 0**。日志：`P:\EasySSH-release-backup\intake-v5.4.1-20261220-rerun2.log`。

关键输出：

```text
==> [1/5] 落位产物
    已用交付的源码包更新 site/downloads 与 webroot downloads
    网关套件 SHA256 校验 ✓ (SHA256SUMS.txt)
    已快照现行网关二进制 → easyssh-gateway-unknown-20261220-223549（backup/ 保留最近 5 份）
    网关套件已落位: /opt/dsh/workspace/easyssh-gateway/releases/v5.4.1（未重启网关服务）
...
[sync] 已更新 SHA256SUMS
[sync] 已更新 site-data.json (latestVersion=5.4.1)
[sync] 同步完成，检测到变更。
✔ v5.4.1 发布完成: latestVersion=5.4.1, 升级接口已指向新版
```

- gateway 落位目录 `/opt/dsh/workspace/easyssh-gateway/releases/v5.4.1`：4 个文件 `easyssh-gateway.exe`（9,353,216B，SHA256=`ab91e0ce79077d77d89bf3f1c11edc4d49fb9eea6058dfc6a810a60fd202c3e9`）、`config.toml.template`、`deploy.sh`、`keys.example.php`。
- `/opt/dsh/workspace/easyssh-gateway/current` 仍为 2026-12-03 的旧目录，未切换、未重启服务。
- 本次日志 `EISDIR` 计数 = 0；`源码包生成失败` 仍有 2 条，经读 `sync.js` 与文件系统核对，是给 5.3.1/5.3.2 等无 source 包的历史版本尝试从缺失的 `/opt/dsh/workspace/easyssh4` 打包所致，5.4.1 源包复用成功并已进入 SHA256SUMS 与 site-data，未修改 `sync.js` 处理该历史告警。
- 源码包：`/www/wwwroot/easyssh.cn/downloads/EasySSH-5.4.1-source.zip` 存在（110,282,143B，SHA256=`c73d652d00645b7be722bd4095e347c0cbd1ed9212184fa53ccc56b4ea6a346e`）；`downloads/SHA256SUMS` 含该行且哈希一致；在 webroot downloads 目录执行 `sha256sum -c SHA256SUMS` → **exit 0**。

### 10.3 网站数据与验证

- `scripts\sync-webroot-sitedata.ps1` → exit 0，`SYNC-RESULT=PASS webroot_version=5.4.1`（`src=5.4.1 dst=5.4.1 copied=0`；该脚本只比较 latestVersion，因此另做数据内容核对）。
- 发现 webroot `data/site-data.json` 的 `latest.source` 仍为 null 而 site 源已含 5.4.1 source 元数据；备份 webroot 数据为 `site-data.json.bak-20261220-ota2`（SHA256=`c949be0caac7cd92a4d269805daa9f8601a30fb3f22c06221404b3fef3740ab0`）后用 site 源内容同步，现 webroot 与 site 源完全一致（SHA256=`3341a1900a57fdc5d48edd36183eaa06b49c11b1873c97b97bc18afa9fe426cf`，www:www 644）。
- 当前 `https://easyssh.cn/data/site-data.json`：`latestVersion=5.4.1`、`update.latestVersion=5.4.1`、`latest.source` 为 `EasySSH-5.4.1-source.zip`（哈希 c73d652d…，大小 110,282,143）。
- 当前 `/downloads/SHA256SUMS` SHA256=`33543b0519b795a6aec4732fec8a3e5d4c8734f72e58799a585ed7a5924322ee`，含 5.4.1 六行（portable/source/update/update.exe.enc/zip/exe），`sha256sum -c` exit 0。
- `scripts\verify-release.ps1 -Version 5.4.1` → **exit 0**，4/4 PASS（官网版本、changelog、portable token、zip token）；日志 `P:\EasySSH-release-backup\verify-release-v5.4.1-20261220-final2.log`。
- `download.html` / `en/download.html` 与 site 源哈希一致：`2797e9fff…` / `872255c5…`，均保留 `/ota/mobile/manifest.json` 与 `EasySSH-android-5.4.1`。
- `/ota/mobile/manifest.json` 200（7,383B，version=5.4.1）；`/ota/android/manifest.json` legacy 200（913B，version=5.4.1）。
- 最新 `sync.js` 补丁仍在（637 行 `isDirectory()` 跳过 ops），备份为 `sync.js.bak-20261220-ota`（见 9.2）。

### 10.4 状态

- 未 `git commit`、未 `git push`、未启动被测 Windows exe；当前无 EasySSH 进程、无后台作业运行。
