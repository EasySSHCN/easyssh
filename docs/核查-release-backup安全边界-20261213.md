> 说明（2026-12-13）：本报告正文路径一律用相对写法（elease-backup/…、keys/…）；实际位置已移出项目树，由运维提供，见 `docs/release-signing-requirements.md`。文中不记录盘符与绝对路径。

# release-backup 安全边界核查（2026-12-13）

- 核查方式：**只读**（无文件改动、无 git 写操作、无真机、无网络）；唯一写入为本报告本身。
- 核查范围：`EasySSH\release-backup\` 是否会 **①入 git 仓库 ②进源码包 ③上传服务器**。
- 采样时刻：2026-12-13 12:43–12:50（Asia/Shanghai）。**注意：采样期间有并发构建在跑**（见 §2.4），`dist` 与 `release-backup` 两者都在被写入，故本报告所有数值标注为"该时刻快照"。

---

## 0. 结论速览

| 边界 | 判定 | 硬证据 |
|---|---|---|
| A. `.gitignore` 是否挡住 | **PASS** | 三条 `check-ignore` 全 exit=0，命中 `.gitignore:104`；`git ls-files` = 0；`git status --ignored` = `!! release-backup/` |
| B. `source.zip` 是否排除 | **PASS** | 打包逻辑 `build-v4-local.ps1:122` 路径级硬排除；实测 zip 条目 **0 命中**（两版哈希均验） |
| C. 是否上传服务器 | **PASS** | 所有 `scp/rsync` 上传源均为**白名单产物**，无任何脚本以 `release-backup` 为上传源 |
| D. 内容清单 | 见 §4 | 3491 文件 / 788,029,151 B（当时快照）；高敏 13 个 + 1 个 787MB 历史对象库 |

---

## 1. 任务 A：`.gitignore` 是否真的挡住了

### 1.1 规则原文（逐条）

`EasySSH\.gitignore` 全文 104 行，与 `release-backup` 直接相关的**只有两条，内容完全相同**：

```
EasySSH\.gitignore:46:  release-backup/
```
```
EasySSH\.gitignore:104: release-backup/
```

第 46 行处于"产物归档目录"段：

```
42: # 产物归档目录(工作区归档惯例,禁止入库防仓库膨胀——2026-12-03 历史瘦身后再吞防线)
43: 软件端/
44: 网关端/
45: 网站端/
46: release-backup/
```

第 104 行是文件末尾追加的重复兜底（无注释）。**不存在任何 `!release-backup` 反向规则**：

```
=== any negation of release-backup anywhere? ===
.gitignore:46: release-backup/
.gitignore:104: release-backup/
```

`.git/info/exclude` 只有默认注释（6 行，全是 `#` 开头），`core.excludesFile` 为空（未配置全局忽略）——即**唯一生效来源就是仓库 `.gitignore`**。

### 1.2 实测 `check-ignore`（不是看规则猜）

```
$ git rev-parse --show-toplevel
B:/Users/ZhenAn/Documents/deepseek-harness/default-workspace/EasySSH

=== check-ignore test 1: jks ===
.gitignore:104:release-backup/	release-backup/keys-backup-20261212/easyssh-release.jks
exit1=0
=== check-ignore test 2: feedback admin password ===
.gitignore:104:release-backup/	release-backup/rotated-20261213/feedback-admin-password.NEW.txt
exit2=0
=== check-ignore test 3: config.key ===
.gitignore:104:release-backup/	release-backup/dist-runtime-20261213/config.key
exit3=0
=== check-ignore test 4: dir itself ===
.gitignore:104:release-backup/	release-backup/
exit4=0
```

- git 报告命中的是**最后一条匹配规则**（104 行），两条规则同义，无实质差别。
- 三条指定路径**全部 exit=0 = 已被忽略**。

### 1.3 交叉验证（仓库侧）

```
=== git ls-files under release-backup (tracked?) ===
0
=== any tracked path matching /release-backup/ in current HEAD tree? ===
0
=== is release-backup ignored as untracked dir? ===
!! release-backup/
```

`git ls-files` 返回 0 行 → 当前索引里**没有任何** `release-backup` 路径；`--ignored=matching` 显示为整体忽略目录（`!!`）。当前工作树脏文件仅两项，均与本目录无关：

```
 M scripts/push-release.ps1
?? "docs/核查-dist与未跟踪-20261213.md"
```

### 1.4 残留风险 R1：8 个文件曾被跟踪，仍在 git 历史里

```
=== git history: any commit touching release-backup? ===
HISTORY_COMMITS=4
af4a478 fix(packaging): release-backup/ 全面拒绝入包（路径级硬排除 + 历史 8 个跟踪件去跟踪）
8a0f48c release: v5.2.9
a55a5d3 release: v5.2.8
d98cf5d release: v5.2.7

=== files ever tracked under release-backup (across all commits) ===
EVER_TRACKED_COUNT=8
release-backup/decode-check.js
release-backup/note-5.2.7.md
release-backup/note-5.2.8.md
release-backup/README-5.2.7-20261128-091221.md
release-backup/README-5.2.7-20261128-091251.md
release-backup/README-5.2.7-20261128-091317.md
release-backup/README-5.2.8-20261128-094536.md
release-backup/README-5.2.9-20261128-105942.md
```

含义：`af4a478` 已把它们从索引移除，但**历史提交里仍然存在**；而 `push-release.ps1:246` 用 `git bundle create --all`、`repo-sync.sh:26/39` 用 `git push -f HEAD:refs/heads/main` ——**历史随 push 会到达 GitHub/Gitee 公开仓**。

已对这 8 个 blob 做敏感词扫描（`af4a478^` 即 `8a0f48c` 树内取 blob）：

```
release-backup/decode-check.js @8a0f48c : hits=0
release-backup/note-5.2.7.md @8a0f48c : hits=0
release-backup/note-5.2.8.md @8a0f48c : hits=0
release-backup/README-5.2.7-20261128-091221.md @8a0f48c : hits=12
... (另 4 个 README 同为 hits=12)
```

12 处命中**全部是行文用词，非凭据**，抽样原文：

```
L35: ...（DPAPI/0600 落盘）... DIAL 仅限配置内 local_backend（默认 127.0.0.1:22）
L47: ...会话模板与备份导出自动剥离网关 token/密码/OTP...
L54: ...短时效 HMAC 签名 token（滑动窗口 10 分钟内可复用...）
L158: - **M3 UI 设计系统**:... style.css 全面 token 化...
L410: 修复:**一键生成密钥后连接报 "Cannot parse privateKey..."**
```

→ 结论：历史残留的 8 个文件是 **README 副本 / 发版 note / 一个小 js**，**不含私钥、口令、token 真值**。风险等级 **低**，但"目录名会出现在公开仓历史里"这一点本身不可消除（除非改写历史，代价大于收益）。

---

## 2. 任务 B：`source.zip` 打包规则是否排除它

### 2.1 生成点定位

`grep 'source.zip|Compress-Archive|git archive'` 在 `scripts\` 下共 16 处命中，源码包的**唯一生成点**是 `scripts\build-v4-local.ps1`：

```
build-v4-local.ps1:3:   # 产物: dist\EasySSH-<ver>-{portable.exe,win32-x64-portable.zip,update.exe,source.zip}
build-v4-local.ps1:86:  try { Compress-Archive -Path (Join-Path $tmpZipStage '*') ... }   # 这是 portable zip,非源码包
build-v4-local.ps1:124: & $gitExe archive --format=zip -o (Join-Path $Root "dist\EasySSH-$Version-source.zip") $tree
```

`gen-sums.ps1` **不生产**源码包，它只把 SHA 清单写进 `release-backup`：

```
gen-sums.ps1:61:        # 统一写到 <repo>/release-backup/，该目录已被 .gitignore 覆盖
gen-sums.ps1:62:        $bakDir = Join-Path $RepoRoot 'release-backup'
```

### 2.2 打包逻辑原文（关键段）

```
 92: # ---- 5.5 源码包（本机构建，替代发布机 sync.js 打包） ----
 93: # git archive 仅导出已跟踪文件：.gitignore 命中的 target/dist/tools(含密钥) 自动排除
...
105:     $prevIdx = $env:GIT_INDEX_FILE
106:     $tmpIdx = Join-Path $env:TEMP ("es-srcidx-" + [guid]::NewGuid().ToString('N'))
107:     $env:GIT_INDEX_FILE = $tmpIdx
108:     try {
109:         & $gitExe read-tree HEAD 2>$null
110:         & $gitExe add -A 2>$null
...
114:         & $gitExe rm -r --cached --quiet --ignore-unmatch -- '*.log' '*.err' '*.esshbak' 2>$null
115:         & $gitExe rm --cached --quiet --ignore-unmatch -- 'tools/dev-ssh-host-key' 'tools/dev-ssh-host-key.pub' 'site-server/site/api/feedback/keys.php' '网站端/current/产物/api/feedback/keys.php' 2>$null
116:         & $gitExe rm -r --cached --quiet --ignore-unmatch -- 'scripts/.secrets' 'site-server/seo-bak-20261128' 2>$null
119:         & $gitExe rm -r --cached --quiet --ignore-unmatch -- ':(glob)**/.secrets/**' '*.dpapi' '*.bak' '*.bak-*' 2>$null
120:         # 2026-12-13：release-backup/ 是"密钥集散地"（现用 JKS、旧 dev key、旧 token/admin/master、OTA 私钥备份），
121:         # 绝不允许进源码包。该目录已 gitignore，但历史上仍有 8 个 README 被跟踪过 → 这里做双保险（路径级硬排除）
122:         & $gitExe rm -r --cached --quiet --ignore-unmatch -- ':(glob)**/release-backup/**' 2>$null
123:         $tree = & $gitExe write-tree
124:         & $gitExe archive --format=zip -o (Join-Path $Root "dist\EasySSH-$Version-source.zip") $tree 2>$null
125:     } finally {
126:         $env:GIT_INDEX_FILE = $prevIdx
```

判定：
1. `:110 git add -A` 从**工作树**收件，理论上会收 untracked —— 但 `release-backup/` 被 `.gitignore` 命中，`add -A` 不会收被忽略路径（这是 git 语义，非本脚本保证）；
2. **真正的保证是 `:122`**：在临时索引里再执行一次 `git rm -r --cached ':(glob)**/release-backup/**'`，**任何层级**的 `release-backup` 都被剔除，随后 `:123 write-tree` 才生成树对象 → `:124 git archive` 打包的树里不可能有该路径；
3. 该排除作用于**临时索引**（`GIT_INDEX_FILE`，`:107`），主索引零污染，`:126-127` 复原并删除临时索引。

### 2.3 最强验证：直接读当前 `source.zip` 条目列表

**重要提示（供 LEAD 校正口径）**：任务书给的基准值 `138,345,792B / 81c1b946…` **已不是磁盘上现存的这一版**——12:45:16 有一次并发构建覆盖了它。两版我都验了，结论一致：

| 版本 | 字节数 | SHA-256 | 条目数 | 敏感命中 |
|---|---|---|---|---|
| 任务书基准（12:02:11） | 138,345,792 | `81C1B9460B33C256E8F76784426795AB86C9240CD59AFE4B2CD9BFEE084D6B8C` | 1873 | **0** |
| 现存（12:45:16 重建） | 138,154,453 | `4B3D6006FAB214EB682F546C08BF38A9F31A5D129381D156E251F62D9F3ACD0C` | 1873 | **0** |

现存版实测输出：

```
=== copy current zip to temp and inspect ===
TMP=...\src-03a86a9ec98842c48b04902b3cf2ca8c.zip  SIZE=138154453  SHA=4B3D6006FAB214EB682F546C08BF38A9F31A5D129381D156E251F62D9F3ACD0C
TOTAL_ENTRIES=1873
MATCH_COUNT(release-backup|.jks|keys-backup|rotated-)=0
MATCH_COUNT(dpapi|credentials|keystore|p12|feedbackkeys|devsshkey|.secrets)=0
```

（基准版同法读取：`TOTAL_ENTRIES=1873`，`MATCH_COUNT(release-backup|.jks|keys-backup|rotated-)=0`。）

补充：以更宽的 `token|password|secret|.key` 扫基准版，命中 13 条，**全部为正常源码/素材**，逐条如下（无一条是凭据）：

```
build/gen/mobile-tokens/Theme.gen.ets
build/gen/mobile-tokens/Theme.gen.kt
docs/h2r-shot8-badtoken.jpeg
docs/h2r-shot9-badtoken-red.jpeg
docs/h2r-shot9b-badtoken-statusbar.jpeg
docs/mobile-tokens-parity.md
docs/v5/ui-design/design-tokens.css
site-server/site/api/download/token.php        ← 源码（不含令牌值）
tools/gen-mobile-tokens.mjs
tools/mobile-tokens.json
ui/design-tokens.css
网站端/current/产物/api/download/token.php     ← 同源码
```

zip 顶层目录分布（1873 条目）无 `release-backup`：`docs 647 / site-server 248 / src-tauri 183 / 网站端 147 / harmony 130 / android 93 / tools 76 / crates 67 / scripts 58 / ui 41 / easyssh-gateway 38 / legacy-electron-v4 30 / 网关端 25 / build 21 / easyssh-agent 21 / .trail 11 / .github 3 / nsis 2 / en 2 ...`

### 2.4 采样期间的并发写入（口径提醒）

```
=== dist source.zip now ===
EasySSH-5.3.0-source.zip   4529350 bytes  2026-12-03 11:27:36
EasySSH-5.3.1-source.zip  65498791 bytes  2026-12-09 12:00:46
EasySSH-5.3.10-source.zip 138154453 bytes 2026-12-13 12:45:16   ← 12:02 那版已被覆盖
EasySSH-5.3.2-source.zip  79001174 bytes  2026-12-10 11:54:53
```

首次 `ZipFile::OpenRead` 曾因**独占锁**失败（原文：`文件"...\EasySSH-5.3.10-source.zip"正由另一进程使用，因此该进程无法访问此文件`），改用 `FileShare.ReadWrite` 与"复制到 TEMP 再读"两种方式均成功。同期存在多个 `powershell` 进程（12:45–12:48 起）。**因此对 `dist` 的任何哈希结论都必须连同时刻一起记录**，否则会出现"文档里的哈希与磁盘不符"的假象。

---

## 3. 任务 C：是否会被上传到服务器

### 3.1 全量 `scp`/`rsync` 上传点清点（真实执行，非注释）

```
=== all scp/rsync/ssh upload targets, with source operand context ===
android-ota-publish.ps1:578: Write-Host "     scp `"$apkOut`" `"$manifestPath`" <user>@<域名>:<webroot>/ota/android/"   ← Write-Host 提示文案，不执行
android-ota-publish.ps1:579: Write-Host '     或经 CI/发布机 rsync 到同目录...'                                        ← 同上
harmony-ota-publish.ps1:516: Write-Host "     scp `"$hapOut`" `"$manifestPath`" .../ota/harmony/"                     ← Write-Host 提示文案，不执行
harmony-ota-publish.ps1:517: Write-Host '     或经 CI/发布机 rsync ...'                                               ← 同上
apply-review.ps1:75:  scp ... $updPath "$Server:/tmp/fb-updates.json"        ← 上传单文件 fb-updates.json
harvest-feedback.ps1:156: scp ... $updPath "$Server:/tmp/fb-updates.json"    ← 同上
push-release.ps1:56:  scp ... $logFile "$Server:/opt/dsh/workspace/incoming/DEV-STATUS.md"   ← 上传 release-log.md
push-release.ps1:162: scp -q -r ... (Join-Path $incoming '*') "$Server:$remoteIncoming/"     ← 上传白名单交付目录
push-release.ps1:249: scp ... $bundle "$Server:/tmp/easyssh-v4-$Version.bundle"              ← 上传 git bundle
sync-webroot-sitedata.ps1:51: & scp ... $tmp "${Server}:$remoteSh"                          ← 上传临时 .sh（内容见 3.4）
easyssh-dr.sh:19:     rsync ... root@la.trae.show:/root/dr-pkg/easyssh-dr-20261122.zip "$DEST/..."  ← 方向是"从服务器拉回本地"，非上传
la-push-us.sh:14:     ssh ... 'rsync ... root@la.trae.show:/root/... root@us.trae.show:/root/...'    ← 服务器间中转，源在服务器侧
```

### 3.2 `push-release.ps1` 的上传源是**显式白名单**，不含 `release-backup`

```
 76: # ---- 1. 收集交付六件套 ----
 77: $incoming = Join-Path $Root "dist\incoming-v$Version"
 78: Remove-Item $incoming -Recurse -Force -ErrorAction SilentlyContinue
 79: New-Item -ItemType Directory -Force $incoming | Out-Null
 80: $files = @(
 81:     "EasySSH-$Version.exe",
 82:     "EasySSH-$Version-update.exe",
 83:     "EasySSH-$Version-portable.exe",
 84:     "EasySSH-$Version-win32-x64-portable.zip",
 85:     "EasySSH-$Version-source.zip"
 86: )
 87: foreach ($f in $files) { ... Copy-Item $src (Join-Path $incoming $f) }
...
162: scp -q -r -i $key -P $Port -o BatchMode=yes (Join-Path $incoming '*') ("$Server`:$remoteIncoming/")
```

`:162` 的源操作数是 **`dist\incoming-v$Version\*`**（`:77` 每次先 `Remove-Item -Recurse` 再从 `:80-86` 白名单复制、另有 `:102/:105/:111/:116/:135` 追加 gateway 套件/README/features.html/en）。**上传目录与仓库根、与 `release-backup` 无任何路径关系**。

仓库同步路径同理——只走 git 对象，不走文件系统：

```
236:         if ($untrackedList.Count -gt 0) {
237:             Write-Host ("⚠ 存在 {0} 个未跟踪且未被忽略的文件，拒绝自动提交；请在 .gitignore 收口或显式登记后重试" ...)
242:             throw "工作树存在未分类文件，已中止仓库同步"
244:         & $git commit -q -m "release: v$Version" 2>$null
245:         $bundle = Join-Path $env:TEMP ("easyssh-v4-$Version.bundle")
246:         & $git bundle create $bundle --all 2>&1 | Out-Null
249:         scp -q -i $key -P $Port -o BatchMode=yes $bundle ("$Server`:/tmp/easyssh-v4-$Version.bundle")
```

`:246 git bundle create --all` 只打包**引用可达的 commit/树/blob**；`release-backup` 是 untracked+ignored（§1.3 已验证 `git ls-files`=0），**不会进 bundle** → `repo-sync.sh` 侧 `git clone "$BUNDLE"` 也拿不到它。另 `:237` 有"未跟踪且未被忽略就中止"的闸门，`release-backup` 因被忽略不触发。

服务器侧推送（`scripts\repo-sync.sh`）：

```
16: git clone -q "$BUNDLE" "$WORK/pub"
17: cd "$WORK/pub"
26: git push -f "$GH_URL" HEAD:refs/heads/main | tail -1
39: git push -f "$GE_URL" HEAD:refs/heads/main | tail -1 || echo '!! Gitee main 失败'
68: for pat in "EasySSH-$VER.exe" "EasySSH-$VER-portable.exe" "EasySSH-$VER-win32-x64-portable.zip"; do
```

Release 附件来源 `ATTACH_DIR="$ART_IN"`（`repo-sync.sh:51/63-64`，`/opt/dsh/workspace/incoming/v$VER`）+ 三件套模式匹配 → 同样不含源码包以外的任何仓库目录。

### 3.3 任务书点名的脚本：存在性核对

```
scripts\publish-site.sh        False   ← 不存在
scripts\release-publish.sh     False   ← 不存在
scripts\push-release.ps1       True
scripts\sync-webroot-sitedata.ps1 True
scripts\deploy.sh              False   ← 不存在
tools\deploy.sh                False   ← 不存在（apply-review.ps1:76 与 harvest-feedback.ps1:158 均注明"禁止调用旧架构 tools/deploy.sh"）
```

`scripts\*.sh` 中与发布相关的实存脚本：`la-push-us.sh`、`prune-old-releases.sh`、`replace-release-assets.sh`、`repo-sync.sh`、`resync-check.sh`（均已在上表覆盖）。

### 3.4 `sync-webroot-sitedata.ps1` 只上传一段临时 shell

```
 27: $sh = @"
 28: #!/bin/sh
 ...
 32: gv() { grep -o 'latestVersion[^,]*' "`$1" | head -1 | sed ... }
 36:   cp -p "`$DST" "`$DST.bak-`$(date +%Y%m%d-%H%M%S)"
 37:   cp "`$SRC" "`$DST"
 45: "@
 47: $tmp = Join-Path $env:TEMP ('sync-sitedata-' + [guid]::NewGuid().ToString('N') + '.sh')
 51: & scp -q -i $SshKey -P $Port $tmp "${Server}:$remoteSh"
 52: Remove-Item $tmp -Force -ErrorAction SilentlyContinue
```

上传内容是 **`$env:TEMP` 下现生成的 .sh 字符串**（只做 `/opt/dsh/.../site-data.json` → `/www/wwwroot/.../site-data.json` 版本比对与覆盖），与仓库目录无关；`:52` 立即删除临时文件。

### 3.5 `release-backup` 在脚本中的全部出现（**都是"写入备份"，没有一处"上传"**）

```
=== does any script copy the WHOLE project / release-backup to server? ===
build-v4-local.ps1:120: # 2026-12-13：release-backup/ 是"密钥集散地"（现用 JKS、旧 dev key、旧 token/admin/master、OTA 私钥备份），
build-v4-local.ps1:122: & $gitExe rm -r --cached --quiet --ignore-unmatch -- ':(glob)**/release-backup/**' 2>$null
gen-sums.ps1:61:        # 统一写到 <repo>/release-backup/，该目录已被 .gitignore 覆盖
gen-sums.ps1:62:        $bakDir = Join-Path $RepoRoot 'release-backup'
prepare-release.ps1:23: $BackupDir = Join-Path $Root 'release-backup'
push-release.ps1:284:    $flag = Join-Path $Root ("release-backup\360-killed-$Version.flag")
```

5 处全部是 **本地打包排除（122）/ 本地写备份（62、23、284）**，**没有一处作为 scp/rsync 源**。另外全仓 `tar`/整目录压缩只有一处，且在**服务器侧**执行：

```
easyssh-dr.sh:12: tar -czf "$P/workspace.tar.gz" easyssh-site EasySSH-gateway incoming EasySSH EasyRDP keys.php.bak-20261111 RELEASE-HANDOFF.md reqpool-mirror.json
```

（`:7 ssh ... 'bash -s' <<REMOTE` 包住，`:9 P=/root/dr-pkg/easyssh-dr`，`:11 cd /opt/dsh/workspace` → 打的是**服务器上的** `/opt/dsh/workspace/*`，不含本地 `release-backup`。）

---

## 4. 任务 D：`release-backup\` 内容清单

采样：`Get-ChildItem release-backup -Recurse -File -Force` → **3491 文件 / 788,029,151 B**（另一采样点为 3489 文件，差异来自并发构建在采样间隔内新增 gen-sums 备份）。

### 4.1 高敏（私钥 / JKS / 口令 / token）——13 个 + 1 个对象库

| 大小(B) | 路径 |
|---:|---|
| 2,222 | `keys-backup-20261212\easyssh-release.jks` |
| 1,799 | `rotated-20261213\dev-ssh-host-key.OLD` |
| 358 | `dist-keys-20261213\config.key` |
| 358 | `dist-runtime-20261213\config.key` |
| 357 | `keys-backup-20261212\easyssh-release.credentials.txt` |
| 286 | `rotated-20261213\feedback-keys.php.OLD` |
| 273 | `dist-keys-20261213\bak_EasySSH-test_config.key` |
| 273 | `config.key.bak.1`（目录根） |
| 254 | `dist-keys-20261213\bak_keys-backup_ota-ed25519.key.OLD-20261210-20261212-063935.bak` |
| 254 | `dist-keys-20261213\bak_keys-backup_ota-ed25519.key.NEW-20261212.ed25519.bak` |
| 246 | `rotated-20261213\baidu-push-token.dpapi.OLD` |
| 207 | `rotated-20261213\feedback-admin-NEW.txt` |
| 83 | `rotated-20261213\feedback-admin-password.NEW.txt` |

合计 6,970 B。

**第 14 项（体量最大、最需盯防）：`git-backup-20261203-pre-filter\` = 3,435 文件 / 787,284,789 B**
它不是普通备份，而是一份 **`.git` 内部目录副本**（`HEAD` / `index` / `objects` / `refs` / `logs` 齐全，`HEAD=ref: refs/heads/main`，3,408 个 loose object，98 个可达 commit，`refs/remotes/{origin,gitee}/v5-dev` 仍在）。**它保存的是"历史瘦身之前"的对象库**，实测其中含**已被现行仓库排除的真凭据路径**：

```
=== ALL objects across all refs matching sensitive name patterns ===
09b64edaef57c74581835c89d203a4fe36d43c82 scripts/.secrets/baidu-push-token.dpapi
6f36ed22213ef6b2419e803c4a7454e4aa8ad8ad site-server/site/api/feedback/keys.php
d8660ee2880c505715159a23a0ea187b8c829db5 软件端/v5.1.4/产物/config.key
f1e26fc30e487f6e3cd9f8236665e6c4a5aefed8 site-server/site/assets/js/site.js.bak-20261120-token
9cd318922f6f60cf471eac5106243bc1af69e877 site-server/seo-bak-20261128/assets/js/site.js.bak-20261120-token
+ release-backup/{decode-check.js,note-5.2.7.md,note-5.2.8.md,README-5.2.7×3,README-5.2.8,README-5.2.9}
```

→ **这是整个 `release-backup` 里最高危的单体**：只要它被 `git add`、被打进源码包、被上传或被打进任何发布物，`scripts/.secrets/baidu-push-token.dpapi`、`site-server/site/api/feedback/keys.php`、`软件端/v5.1.4/产物/config.key` 会立即重新出现在公开面上。目前 §1/§2/§3 三条边界都覆盖了它（忽略 + `:(glob)**/release-backup/**` 硬排除 + 无上传源），但**它的存在本身要求"目录不可整体挪动/打包"这条纪律持续有效**。

### 4.2 中敏（含凭据片段 / 运行时配置 / 自动化脚本）——14 个

| 大小(B) | 路径 |
|---:|---|
| 18,549 | `迭代留档\ch-a-e5c.ps1` |
| 7,064 | `迭代留档\ch-a-e5b.ps1` |
| 5,314 | `迭代留档\c03-a3.ps1` |
| 4,611 | `迭代留档\c03-a2.ps1` |
| 3,928 | `迭代留档\e6-run.ps1` |
| 2,559 | `dist-keys-20261213\bak_config.json.bak.5` |
| 2,478 | `dist-keys-20261213\bak_config.json.bak.4` |
| 2,235 | `dist-keys-20261213\bak_config.json.bak.3` |
| 1,856 | `keys-backup-20261212\OTA-KEY-ROTATION-20261212.md` |
| 1,831 | `dist-keys-20261213\bak_config.json.bak.2` |
| 1,414 | `dist-keys-20261213\bak_config.json.bak.1` |
| 1,414 | `dist-runtime-20261213\config.json` |
| 975 | `dist-keys-20261213\bak_EasySSH-test_config.json.bak.1` |
| 975 | `dist-runtime-20261213\bak_EasySSH-test_config.json` |

合计 55,203 B。`config.json*` 为运行时配置（可能含端点/凭据片段）；`迭代留档\*.ps1` 是安卓/鸿蒙真机自动化脚本（含设备地址、测试口令这类操作参数）；`OTA-KEY-ROTATION-*.md` 是轮换流程记录。

### 4.3 低敏（纯备份产物）——3,464 个 / 787,966,978 B

构成：`git-backup-20261203-pre-filter\` 的 3,435 个对象/引用文件（**该目录已按 §4.1 第 14 项单列为高敏，此处只计体积不重复计风险**）+ 根目录 27 个历史 README/note（`README-5.2.7~5.3.2` 共 7 个，91–99KB；`note-5.2.7.md`/`note-5.2.8.md`）+ 17 个 `SHA256SUMS*.bak-*` 清单快照 + `decode-check.js`。

（按上层子目录的体积分布，便于判断"哪些目录不能动"：`git-backup-20261203-pre-filter 787,284,789` / `迭代留档 39,466` / `dist-keys-20261213 12,631` / `keys-backup-20261212 4,435` / `dist-runtime-20261213 2,747` / `rotated-20261213 2,621`。）

---

## 5. 总结

**SECRETS-CONTAINMENT=PASS**（A/B/C 三条边界全部实测通过：`.gitignore:46`+`:104` 双规则命中且 `check-ignore` 三条 exit=0、`git ls-files`=0；`source.zip` 实测 1873 条目 **0 命中**（12:02 与 12:45 两版均验）+ `build-v4-local.ps1:122` 路径级硬排除；全部 `scp/rsync` 上传源均为白名单产物，无一处以 `release-backup` 为源）。

两条必须持续盯防的残留风险（不改变 PASS 判定，但需 LEAD 知情）：
1. **R1（低）**：`release-backup` 下曾有 8 个文件被跟踪（`af4a478` 去跟踪），仍留在 git 历史 → 随 `git bundle --all` + `git push` 进入 GitHub/Gitee 历史；内容为 README 副本/note/小 js，敏感词扫描 0 处真凭据。
2. **R2（高·条件性）**：`release-backup\git-backup-20261203-pre-filter\`（787MB `.git` 对象库）内含 `scripts/.secrets/baidu-push-token.dpapi`、`site-server/site/api/feedback/keys.php`、`软件端/v5.1.4/产物/config.key`。当前三道边界都能挡住它，但它一旦被"整体打包/整体拷贝到发布目录"，即等同于把已淘汰的历史凭据重新公开。建议：该目录**只增不迁**，并在任何"整目录归档"操作前做显式路径断言。
