# push-release.ps1 —— 开发机 → 发布机(la.trae.show) 发布对接脚本
# 组装契约交付目录(见服务器 easyssh-site/HANDOFF.md) → 上传 incoming/v<ver>/ →
# 远程执行 intake-release.sh → 回写双向状态(服务器 DEV-STATUS.md + 本地 release-log.md)
#
# 用法:
#   powershell -ExecutionPolicy Bypass -File scripts\push-release.ps1 -Version 4.3.1 [-FeaturesHtml <路径>]
# 前置: 已跑过 scripts\build-v4-local.ps1(dist 下有全套产物),README 已含 v<版本> 小节
param(
    [string]$Version,
    [string]$FeaturesHtml,
    [string]$FeaturesHtmlEn,
    [string]$Server = 'root@la.trae.show',
    [int]$Port = 4685,
    [string]$Key = 'P:\Program Files (x86)\EasySSH\keys\id_ed25519_easyssh',
    [switch]$StageOnly,  # 仅上传交付目录到 incoming/,不执行 intake(不触发上线)
    [switch]$SkipSmoke,  # v5(M2)/F-P-02:应急发布可跳过冒烟门禁(留痕到执行记录,限应急)
    [switch]$Rollback    # v5.1.6:应急回滚——将官网发布回滚到 -Version 指定的旧版本(走服务器 rollback-release.sh)
)

# BOM-GATE 20261126：发布链所有含中文 .ps1 必须带 UTF-8 BOM（PS5.1 无 BOM 按 ANSI 解析会错乱，多次实证）
& (Join-Path $PSScriptRoot 'fix-ps1-bom.ps1') -Root (Split-Path -Parent $PSScriptRoot) -Fix | Out-Null
$left = (& (Join-Path $PSScriptRoot 'fix-ps1-bom.ps1') -Root (Split-Path -Parent $PSScriptRoot) | Select-String '\u9700\u4fee\u590d: (\d+)').Matches.Groups[1].Value
if ($left -ne '0') { throw ("BOM-GATE failed: {0} .ps1 files missing UTF-8 BOM (run scripts\fix-ps1-bom.ps1 -Fix)" -f $left) }
Write-Host '    BOM-GATE passed' 
$ErrorActionPreference = 'Stop'
# 裁定 A：版本唯一来源 = VERSION；-Version 缺省取 VERSION，显式传入必须与之全等
$__verRoot = Split-Path -Parent $PSScriptRoot
$__verVal = ([System.IO.File]::ReadAllText((Join-Path $__verRoot 'VERSION'), [System.Text.Encoding]::UTF8)).Trim()
if (-not $Version) { $Version = $__verVal }
elseif ($Version -ne $__verVal) { throw "✗ -Version($Version) 与 VERSION($__verVal) 不一致：版本唯一来源为 VERSION" }
$Root = Split-Path -Parent $PSScriptRoot
$Dist = Join-Path $Root 'dist'
$script:FailReason = ''   # v4.3.8:各阶段失败原因采集,写入对接发布执行记录日志

# ---- 对接发布执行记录(双向回写,各保留最新 181 天) ----
# 本机权威源: release-log.md；服务器镜像: incoming/DEV-STATUS.md（发布机 dsh 可读）
function Write-ReleaseLog {
    param([string]$Stage, [string]$Result, [string]$Reason = '')
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $r = ($Reason -replace '\r?\n', ' / ').Trim()
    if ($r.Length -gt 200) { $r = $r.Substring(0, 200) + '…' }
    $line = "- $stamp [dev-machine(dsh)] v$Version $Stage`: $Result" + $(if ($r) { " — 原因: $r" } else { '' })
    $logFile = Join-Path $Root 'release-log.md'
    Add-Content $logFile $line -Encoding UTF8
    # 保留最新 181 天:清理过期记录行(表头/非记录行保留)
    $logKeep = (Get-Date).AddDays(-181)
    $all = Get-Content $logFile -Encoding UTF8 -ErrorAction SilentlyContinue
    $kept = $all | Where-Object {
        $l = $_
        if ($l -match '^- (\d{4}-\d{2}-\d{2}) ') {
            try { [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd', $null) -ge $logKeep } catch { $true }
        } else { $true }
    }
    $kept | Set-Content $logFile -Encoding UTF8
    # 服务器镜像:整文件覆盖上传
    scp -q -i $Key -P $Port -o BatchMode=yes $logFile "$Server`:/opt/dsh/workspace/incoming/DEV-STATUS.md"
}

# ---- v5.1.6:应急回滚模式(-Rollback) ----
# 用法: push-release.ps1 -Version 5.1.4 -Rollback  → 官网发布回滚到 v5.1.4 发布前状态
# 依据: intake 发布前自动快照(easyssh-site/rollback/snapshot-v*)，详见服务器 tools/rollback-release.sh
if ($Rollback) {
    Write-Host "==> 应急回滚: 官网发布回滚到 v$Version"
    ssh -i $Key -p $Port -o BatchMode=yes $Server ("bash /opt/dsh/workspace/easyssh-site/tools/rollback-release.sh " + $Version + " 2>&1")
    $rc = $LASTEXITCODE
    if ($rc -eq 0) {
        Write-ReleaseLog -Stage '应急回滚' -Result "成功(回滚到 v$Version)"
        Write-Host "✅ 已回滚到 v$Version（webroot 约 5 分钟内生效）" -ForegroundColor Green
    } else {
        Write-ReleaseLog -Stage '应急回滚' -Result '失败' -Reason "rollback-release.sh 退出码 $rc(详见上方输出)"
        Write-Host '✗ 回滚失败——原因已记录到 release-log.md' -ForegroundColor Red
    }
    exit $rc
}

# ---- 1. 收集交付六件套 ----
$incoming = Join-Path $Root "dist\incoming-v$Version"
Remove-Item $incoming -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $incoming | Out-Null
$files = @(
    "EasySSH-$Version.exe",
    "EasySSH-$Version-update.exe",
    "EasySSH-$Version-portable.exe",
    "EasySSH-$Version-win32-x64-portable.zip",
    "EasySSH-$Version-source.zip"
)
foreach ($f in $files) {
    $src = Join-Path $Dist $f
    if (-not (Test-Path $src)) {
        $script:FailReason = "缺少产物 $f —— 请先跑 build-v4-local.ps1"
        Write-Host "✗ $script:FailReason" -ForegroundColor Red
        Write-ReleaseLog -Stage '交付组装' -Result '失败' -Reason $script:FailReason
        exit 1
    }
    Copy-Item $src (Join-Path $incoming $f)
}
# ---- 1.1 EasySSH-gateway 部署套件随版交付（R-20261120-009：有则交付；intake 仅落位+SHA256 校验，不自动重启网关服务） ----
# 生成源: build-v4-local.ps1 的 dist\EasySSH-gateway-<ver>\ 目录（优先整目录交付，保留 SHA256SUMS 供 intake 校验）
$gdeployDir = Join-Path $Dist "EasySSH-gateway-$Version"
$gdeployZip = Join-Path $Dist "EasySSH-$Version-gateway-deploy.zip"
if (Test-Path $gdeployDir) {
    Copy-Item $gdeployDir (Join-Path $incoming "EasySSH-gateway-$Version") -Recurse -Force
    Write-Host '    已包含 EasySSH-gateway 部署套件（intake 落位不重启，网关更新由运维按 HANDOFF 手册执行）'
} elseif (Test-Path $gdeployZip) {
    Copy-Item $gdeployZip (Join-Path $incoming "EasySSH-$Version-gateway-deploy.zip") -Force
    Write-Host '    已包含 EasySSH-<ver>-gateway-deploy.zip 网关部署套件（intake 解压落位不重启）'
} else {
    Write-Host 'ℹ 本版无 EasySSH-gateway 部署套件（网关未随版更新，intake 自动跳过网关步骤）'
}
$readme = Join-Path $Root 'README.md'
Copy-Item $readme (Join-Path $incoming 'README.md') -Force
# features.html:默认交付仓库根副本(每次发版随功能变更更新);-FeaturesHtml 可显式指定其他路径
# en/features.html:英文版功能页,必须与中文版同步携带新版本号标注(双语同步强校验)
$featSrc = if ($FeaturesHtml) { $FeaturesHtml } else { Join-Path $Root 'features.html' }
if (Test-Path $featSrc) {
    Copy-Item $featSrc (Join-Path $incoming 'features.html') -Force
    Write-Host '    已包含 features.html(功能页交付)'
} else {
    Write-Host '⚠ 仓库根无 features.html——intake 将校验服务器现有页已含新版本号' -ForegroundColor Yellow
}
$featSrcEn = if ($FeaturesHtmlEn) { $FeaturesHtmlEn } else { Join-Path $Root 'en\features.html' }
if (Test-Path $featSrcEn) {
    $enHasVer = Select-String -Path $featSrcEn -Pattern ("v" + $Version) -Quiet
    $zhHasVer = Test-Path (Join-Path $incoming 'features.html') -PathType Leaf -ErrorAction SilentlyContinue
    if ($zhHasVer) {
        $zhHasVer = Select-String -Path (Join-Path $incoming 'features.html') -Pattern ("v" + $Version) -Quiet
    }
    if ($zhHasVer -and -not $enHasVer) {
        $script:FailReason = "英文版 en\features.html 未携带新版本号 v$Version 标注——中英文功能页必须同步更新"
        Write-Host "✗ $script:FailReason" -ForegroundColor Red
        Write-ReleaseLog -Stage '交付组装' -Result '失败' -Reason $script:FailReason
        exit 1
    }
    New-Item -ItemType Directory -Force (Join-Path $incoming 'en') | Out-Null
    Copy-Item $featSrcEn (Join-Path $incoming 'en\features.html') -Force
    Write-Host '    已包含 en/features.html(英文功能页交付)'
} else {
    Write-Host '⚠ 仓库根无 en\features.html——intake 将校验服务器英文功能页已含新版本号(双语同步要求)' -ForegroundColor Yellow
}
Select-String -Path (Join-Path $incoming 'README.md') -Pattern ("^### v" + $Version + ' ') -Quiet | ForEach-Object {
    if (-not $_) {
        $script:FailReason = "README.md 缺少 ### v$Version 更新历史小节（官网 changelog 权威源）"
        Write-Host "✗ $script:FailReason" -ForegroundColor Red
        Write-ReleaseLog -Stage '交付组装' -Result '失败' -Reason $script:FailReason
        exit 1
    }
}
Write-Host "==> 交付目录就绪: $incoming"

# ---- 1.5 v5(M2)/F-P-02:发版冒烟门禁(上传前强制) ----
#   产物存在性 / FileVersion 一致性 / 启动冒烟(8 秒存活→taskkill);
#   任一失败 → 中止发布(原因已由 smoke-gate.ps1 写入 release-log.md)
& (Join-Path $PSScriptRoot 'smoke-gate.ps1') -Version $Version -Dist $Dist -Root $Root -SkipSmoke:$SkipSmoke
if ($LASTEXITCODE -ne 0) {
    Write-Host '✗ 冒烟门禁未通过——发布中止(原因见上方输出与 release-log.md)' -ForegroundColor Red
    exit 1
}

# ---- 1.6 发布件脱敏门禁（R-20261214：便携版/更新包曾各带 1704 处构建路径泄露） ----
#   对 incoming 下**整批** exe 逐个：先 -Check 出 LEAK-BEFORE，非 0 即原地脱敏，再复扫必须为 0。
#   脱敏改变 sha ⇒ 之后生成的 SHA256SUMS / Release 附件必须用脱敏后哈希。
#   任一文件脱敏失败 → 中止发布（不得把带构建路径的件发出去）。
$scrub = Join-Path $PSScriptRoot 'desensitize-exe.ps1'
if (-not (Test-Path $scrub)) {
    Write-Host '✗ 缺少 scripts\desensitize-exe.ps1 —— 发布中止（无法保证产物脱敏）' -ForegroundColor Red
    exit 1
}
$exes = @(Get-ChildItem -Path $incoming -Filter '*.exe' -Recurse -File -ErrorAction SilentlyContinue)
if ($exes.Count -eq 0) {
    Write-Host '✗ incoming 下没有任何 exe —— 产物缺失，发布中止' -ForegroundColor Red
    exit 1
}
Write-Host ("==> 发布件脱敏门禁：{0} 个 exe" -f $exes.Count)
foreach ($e in $exes) {
    $before = (& powershell -NoProfile -ExecutionPolicy Bypass -File $scrub -ExePath $e.FullName 2>&1 | Out-String)
    $rcCheck = $LASTEXITCODE
    if ($before -match 'LEAK-BEFORE=(\d+)') { $leak = [int]$Matches[1] } else { $leak = -1 }
    if ($leak -lt 0) {
        Write-Host ("✗ 脱敏脚本未给出 LEAK-BEFORE：{0}" -f $e.Name) -ForegroundColor Red
        exit 1
    }
    if ($leak -eq 0) {
        Write-Host ("     {0}: LEAK-BEFORE=0（已干净）" -f $e.Name)
        continue
    }
    $after = (& powershell -NoProfile -ExecutionPolicy Bypass -File $scrub -ExePath $e.FullName 2>&1 | Out-String)
    $rcScrub = $LASTEXITCODE
    if ($rcScrub -ne 0 -or $after -notmatch 'SCRUB-RESULT=PASS') {
        Write-Host ("✗ 脱敏失败：{0}`n{1}" -f $e.Name, $after) -ForegroundColor Red
        exit 1
    }
    $newSha = if ($after -match 'SHA256=([0-9A-Fa-f]{64})') { $Matches[1] } else { '' }
    Write-Host ("     {0}: LEAK {1} → 0   SHA256={2}" -f $e.Name, $leak, $newSha)
}

# ---- 1.65 双维度复扫（R-20261214b：脱敏曾只覆盖 ASCII，UTF-16LE 残留 4 处且已上线） ----
#   脱敏/上传前**必须**对整批 exe 再跑一次 -Check，并要求 LEAK-ASCII=0 **且** LEAK-UTF16=0；
#   任一维度非 0 → 中止发布。只扫 ASCII 不算验过（审核口径）。
foreach ($e in $exes) {
    $chk = (& powershell -NoProfile -ExecutionPolicy Bypass -File $scrub -ExePath $e.FullName -Check 2>&1 | Out-String)
    $rcChk = $LASTEXITCODE
    $a = if ($chk -match 'LEAK-ASCII=(\d+)') { [int]$Matches[1] } else { -1 }
    $u = if ($chk -match 'LEAK-UTF16=(\d+)') { [int]$Matches[1] } else { -1 }
    if ($a -lt 0 -or $u -lt 0) {
        Write-Host ("✗ 双维度复扫拿不到计数：{0}`n{1}" -f $e.Name, $chk) -ForegroundColor Red
        exit 1
    }
    if ($rcChk -ne 0 -or $a -ne 0 -or $u -ne 0) {
        Write-Host ("✗ 双维度复扫未清零：{0} ASCII={1} UTF16={2}" -f $e.Name, $a, $u) -ForegroundColor Red
        exit 1
    }
    Write-Host ("     {0}: 双维度复扫 CLEAN（ASCII=0 UTF16=0）" -f $e.Name)
}

# ---- 1.7 顺序断言：脱敏必须在生成 SHA256SUMS 之前（脱敏改字节 ⇒ sha 必变） ----
#   本脚本不生成 SHA256SUMS（生成器是 scripts\gen-sums.ps1，唯一生成点），因此这里做两件事：
#   ① 若 incoming 下已存在 SHA256SUMS*（说明上游先生成了清单），则用当前（已脱敏）字节重算并比对；
#      不一致即中止 —— 这正是"顺序反了"的现场（清单记录的是脱敏前 sha）。
#   ② 打印提示：发布链必须在 1.6 之后才调用 gen-sums.ps1。
$sumsFiles = @(Get-ChildItem -Path $incoming -Filter 'SHA256SUMS*' -File -Recurse -ErrorAction SilentlyContinue)
foreach ($sf in $sumsFiles) {
    $lines = Get-Content -LiteralPath $sf.FullName -ErrorAction SilentlyContinue
    $bad = @()
    foreach ($ln in $lines) {
        if ($ln -match '^\s*([0-9A-Fa-f]{64})\s+\*?(.+?)\s*$') {
            $want = $Matches[1].ToLower(); $rel = $Matches[2]
            $path = if ([System.IO.Path]::IsPathRooted($rel)) { $rel } else { Join-Path $sf.DirectoryName $rel }
            if (Test-Path -LiteralPath $path) {
                $have = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLower()
                if ($have -ne $want) { $bad += "$rel 清单=$($want.Substring(0,16))… 实际=$($have.Substring(0,16))…" }
            }
        }
    }
    if ($bad.Count -gt 0) {
        Write-Host ("✗ SHA256SUMS 与已脱敏产物不一致（顺序反了？脱敏必须在 gen-sums 之前）：{0}" -f $sf.Name) -ForegroundColor Red
        $bad | ForEach-Object { Write-Host ("     " + $_) -ForegroundColor Red }
        exit 1
    }
    Write-Host ("     {0}: 清单与当前字节一致（{1} 行）" -f $sf.Name, $lines.Count)
}
Write-Host '    提示：发布链顺序 = 构建 → 脱敏门禁(1.6) → gen-sums.ps1 → 上传(2)'

# ---- 1.8 反向核：**文件 → 清单**（R-20261214c：今晚两次"换了文件没换清单"，都因缺这一步） ----
#   目录里存在、但清单未列入的"产物文件"⇒ 中止（README/*.txt/*.md 等说明文件豁免）。
#   与 1.7 的"清单 → 文件"合起来才是双向核。
foreach ($sf in $sumsFiles) {
    $listed = @{}
    foreach ($ln in (Get-Content -LiteralPath $sf.FullName -ErrorAction SilentlyContinue)) {
        if ($ln -match '^\s*[0-9A-Fa-f]{64}\s+\*?(.+?)\s*$') { $listed[$Matches[1].Trim()] = $true }
    }
    $unlisted = @()
    $scanRoot = Split-Path -Parent $sf.FullName
    foreach ($f in (Get-ChildItem -Path $scanRoot -File -Recurse -ErrorAction SilentlyContinue)) {
        if ($f.Name -match '^SHA256SUMS') { continue }
        if ($f.Extension -match '^\.(txt|md|json|html)$') { continue }
        $rel = $f.FullName.Substring($scanRoot.Length).TrimStart('\', '/')
        $rel = $rel -replace '\\', '/'
        if (-not $listed.ContainsKey($rel)) { $unlisted += $rel }
    }
    if ($unlisted.Count -gt 0) {
        Write-Host ("✗ 反向核失败：以下产物在目录内但未列入 {0}（换发后忘记重算清单）" -f $sf.Name) -ForegroundColor Red
        $unlisted | ForEach-Object { Write-Host ("     NOT_LISTED " + $_) -ForegroundColor Red }
        exit 1
    }
    Write-Host ("     {0}: 反向核通过（目录内产物均在清单内）" -f $sf.Name)
}

# ---- 2. 上传到发布机 incoming ----
$remoteIncoming = "/opt/dsh/workspace/incoming/v$Version"
ssh -i $key -p $Port -o BatchMode=yes $Server ("rm -rf " + $remoteIncoming + " && mkdir -p " + $remoteIncoming + "/en")
scp -q -r -i $key -P $Port -o BatchMode=yes (Join-Path $incoming '*') ("$Server`:$remoteIncoming/")
Write-Host "==> 已上传到 $remoteIncoming"
if ($StageOnly) {
    $remote = ssh -i $key -p $Port -o BatchMode=yes $Server ("ls -la " + $remoteIncoming + " && grep -c '^### v" + $Version + " ' " + $remoteIncoming + "/README.md")
    $remote | ForEach-Object { Write-Host "  [remote] $_" }
    Write-Host "✅ StageOnly: 交付目录已就绪,未执行 intake。确认无误后去掉 -StageOnly 正式发布。" -ForegroundColor Green
    exit 0
}

# ---- 3. 远程执行 intake(官网发布唯一入口) ----
$intakeLog = ssh -i $key -p $Port -o BatchMode=yes $Server ("bash /opt/dsh/workspace/easyssh-site/tools/intake-release.sh " + $remoteIncoming + " 2>&1")
$intakeLog | ForEach-Object { Write-Host "  [intake] $_" }
$ok = ($intakeLog -join "`n") -match '发布完成'

# ---- 4. 对接发布执行记录日志（双向回写，各保留最新 181 天） ----
# 本机权威源: release-log.md；服务器镜像: incoming/DEV-STATUS.md（发布机 dsh 可读）
if ($ok) {
    Write-ReleaseLog -Stage '交付+intake' -Result '成功'
} else {
    # v4.3.8:失败记录携带具体原因——优先取 intake 日志的 '!!' 错误行,否则取含 失败/错误 的行
    $reason = (($intakeLog | Where-Object { $_ -match '^\s*!!\s*(.+)$' } | ForEach-Object { $Matches[1] }) -join ' / ')
    if (-not $reason) { $reason = (($intakeLog | Where-Object { $_ -match '失败|错误' }) -join ' / ') }
    if (-not $reason) { $reason = 'intake 执行失败(详见上传日志)' }
    Write-ReleaseLog -Stage '交付+intake' -Result '失败' -Reason $reason
}

if ($ok) {
    Write-Host "✅ v$Version 已通过 intake 发布上线(webroot 约 5 分钟内生效)" -ForegroundColor Green
    # ---- 4.2 webroot 升级入口同步（机制化，2026-12-13 立）----
    # intake 只写 easyssh-site/site/data/site-data.json，客户端实际读 /www/wwwroot/easyssh.cn/data/site-data.json；
    # v5.3.10 首发时两者脱节（webroot 仍 5.3.2），手工补过。此后每次发布自动比对并同步 + 回读 latestVersion。
    # 密钥唯一写入点 = 本脚本 param 的 $Key（L14）。此处以下一律用 $key 复用（PS 变量名不分大小写），
    # 不再在调用点写第二份 'P:\...\id_ed25519_easyssh' 字面量；子脚本走 -SshKey 显式传入，避免默认值成为第二个事实源。
    $syncScript = Join-Path $PSScriptRoot 'sync-webroot-sitedata.ps1'
    if (Test-Path $syncScript) {
        # 子脚本失败时会把远端错误写 stderr；本作用域 $ErrorActionPreference='Stop' 会把重定向来的
        # NativeCommandError 变成终止错误（实测：未读到 $LASTEXITCODE 就抛），使下面的 FAIL 分支走不到。
        # 因此这一段临时降为 'Continue'：stderr 只作为内容合并进 $syncOut，成败一律由退出码判定。
        $prevEapSync = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        $syncOut = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $syncScript -SshKey $key *>&1
        $syncRc = $LASTEXITCODE   # 先取退出码：成败以进程返回值为准，不只看输出文本（子脚本 FAIL 时 exit 1）
        $ErrorActionPreference = $prevEapSync
        $syncLine = ($syncOut | Where-Object { $_ -match 'SYNC-RESULT=' } | Select-Object -Last 1)
        Write-Host ("    [webroot-sync] " + ($syncLine -join ''))
        if ($syncRc -eq 0 -and $syncLine -match 'SYNC-RESULT=PASS') {
            Write-ReleaseLog -Stage 'webroot 入口同步' -Result 'PASS'
        } else {
            # 同步失败必须阻断发布（LEAD 2026-12-13 裁定）：
            #   同步失败 = 客户端升级接口读到的 latestVersion 还是旧版本号，用户根本升不了级；
            #   这比 verify-release 失败更直接伤用户（verify 失败至少说明线上已是新产物）。
            #   故与 verify 分支保持一致：落日志 + 红字 + 非零退出，不允许"只黄字警告然后继续"。
            $syncReason = ("sync-webroot-sitedata.ps1 退出码 $syncRc；判定行: " + ($syncLine -join '')).Trim()
            Write-ReleaseLog -Stage 'webroot 入口同步' -Result '失败' -Reason $syncReason
            Write-Host ("✗ webroot site-data 未与 VERSION 对齐（同步脚本退出码 $syncRc）——升级接口仍报旧版本号，发布中止") -ForegroundColor Red
            Write-Host '  对齐后单独重跑 scripts\sync-webroot-sitedata.ps1 复核（该步幂等：版本相同则不覆盖），原因已记录 release-log.md 与服务器 DEV-STATUS.md' -ForegroundColor Red
            exit 1
        }
    } else {
        Write-ReleaseLog -Stage 'webroot 入口同步' -Result '已跳过' -Reason '未找到 sync-webroot-sitedata.ps1'
        Write-Host "⚠ 未找到 sync-webroot-sitedata.ps1，跳过 webroot 入口同步" -ForegroundColor Yellow
    }

    # ---- 4.5 接收区清理：dist/release/incoming 只保留最新 3 版(历史版本只在本地归档与 GitHub/Gitee) ----
    ssh -i $key -p $Port -o BatchMode=yes $Server ("bash /opt/dsh/workspace/easyssh-site/tools/prune-v4-intake.sh 3 2>&1 | tail -4")
    $pruneRc = $LASTEXITCODE
    # 接收区清理属"尽力而为"：发布已上线，清理失败不影响发布结果，只记录退出码便于排查（不在此 exit）
    if ($pruneRc -ne 0) { Write-Host ("⚠ 接收区清理 prune-v4-intake.sh 退出码 $pruneRc（不影响发布结果，仅记录）") -ForegroundColor Yellow }
    # ---- 5. 仓库同步(GitHub + Gitee)：本机 commit → bundle 上传 → 服务器执行 push ----
    # v4.3.8:仓库同步结果同样写入执行记录(SUCCESS/FAILED+原因)
    $git = Join-Path $Root 'tools\MinGit\cmd\git.exe'
    if (Test-Path $git) {
        $prevEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
        Push-Location $Root   # git/bundle 必须在项目根执行
        # 2026-12-13 修：原为 `git add -A`，会把工作树里任何未忽略改动（含取证件、临时件）无审阅地卷进
        # "release: vX" 提交，且污染主索引（同 build-v4-local 11:28 事故）。改为：
        #   1) 只暂存**已跟踪**文件的改动（git add -u）
        #   2) 若仍有未跟踪且未被忽略的文件 → 说明有未分类内容，**中止仓库同步并留痕**，不静默吞掉
        & $git add -u 2>$null
        $untrackedList = @(& $git status --porcelain 2>$null | Where-Object { $_ -match '^\?\?' })
        if ($untrackedList.Count -gt 0) {
            Write-Host ("⚠ 存在 {0} 个未跟踪且未被忽略的文件，拒绝自动提交；请在 .gitignore 收口或显式登记后重试" -f $untrackedList.Count) -ForegroundColor Yellow
            $untrackedList | Select-Object -First 5 | ForEach-Object { Write-Host ("    " + $_) }
            Write-ReleaseLog -Stage '仓库同步(GitHub+Gitee)' -Result "失败(未跟踪文件 $($untrackedList.Count) 个，拒绝 add -A)"
            Pop-Location
            $ErrorActionPreference = $prevEap
            throw "工作树存在未分类文件，已中止仓库同步"
        }
        & $git commit -q -m "release: v$Version" 2>$null
        $bundle = Join-Path $env:TEMP ("easyssh-v4-$Version.bundle")
        & $git bundle create $bundle --all 2>&1 | Out-Null
        Pop-Location
        $ErrorActionPreference = $prevEap
        scp -q -i $key -P $Port -o BatchMode=yes $bundle ("$Server`:/tmp/easyssh-v4-$Version.bundle")
        $syncOut = ssh -i $key -p $Port -o BatchMode=yes $Server ("bash /opt/dsh/workspace/easyssh-site/tools/repo-sync.sh /tmp/easyssh-v4-$Version.bundle " + $Version + " 2>&1; rm -f /tmp/easyssh-v4-$Version.bundle")
        $rsRc = $LASTEXITCODE   # 记录 ssh 退出码：本步不决定发布成败（已上线），但失败原因里要带上退出码才能区分"远端拒绝"与"输出被截断"
        $syncOut | ForEach-Object { Write-Host "  [repo-sync] $_" }
        $syncOk = ($syncOut -join "`n") -match '仓库同步\+Release 完成'
        if ($syncOk) {
            Write-ReleaseLog -Stage '仓库同步(GitHub+Gitee)' -Result '成功'
        } else {
            $sr = (($syncOut | Where-Object { $_ -match '失败|fatal|error|!!' }) -join ' / ')
            if (-not $sr) { $sr = '输出无完成标记' }
            Write-ReleaseLog -Stage '仓库同步(GitHub+Gitee)' -Result '失败' -Reason ("ssh 退出码 $rsRc；输出报错(原文): " + $sr)
        }
    } else {
        Write-Host '⚠ 未找到本机 git(tools\MinGit),跳过仓库同步' -ForegroundColor Yellow
        Write-ReleaseLog -Stage '仓库同步(GitHub+Gitee)' -Result '已跳过' -Reason '本机未找到 git'
    }
    # ---- 6. 发布后自动验证（2026-11-28 固化：脚本化替代人工浏览器验证） ----
    # verify-release.ps1: ① 官网 site-data latestVersion / 首页含 v<版本> ② changelog 含新版本
    # ③ /api/download/token.php 双产物 ok:true；FAIL → 记录执行日志并以退出码 1 提醒人工关注
    $verify = Join-Path $PSScriptRoot 'verify-release.ps1'
    if (Test-Path $verify) {
        & powershell -NoProfile -ExecutionPolicy Bypass -File $verify -Version $Version
        $vrc = $LASTEXITCODE
        if ($vrc -eq 0) {
            Write-ReleaseLog -Stage '发布后自动验证' -Result 'PASS'
        } else {
            Write-ReleaseLog -Stage '发布后自动验证' -Result 'FAIL' -Reason 'verify-release.ps1 校验未全过，请人工核对官网状态'
            Write-Host '✗ 发布后自动验证 FAIL——发布已上线但校验未全过，请人工核对（原因已记录 release-log.md）' -ForegroundColor Red
            exit 1
        }
    } else {
        Write-Host '⚠ 未找到 verify-release.ps1，跳过发布后自动验证' -ForegroundColor Yellow
    }

    # ---- 7. 恢复 360 实时防护（若 prepare-release 曾关闭；尽力而为，诚实报告） ----
    # 2026-12-13 R2：备份目录移出项目树；可用 $env:EASYSSH_BACKUP_ROOT 覆盖
    $bkRoot = if ($env:EASYSSH_BACKUP_ROOT) { $env:EASYSSH_BACKUP_ROOT } else { throw '缺少备份根：请设置环境变量 EASYSSH_BACKUP_ROOT（备份目录不放在仓库内）' }
    $flag = Join-Path $bkRoot ("360-killed-$Version.flag")
    if (Test-Path $flag) {
        $svc = Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -like '*360*' -or $_.DisplayName -like '*360实时防护*' }
        $restored = $false
        foreach ($s in $svc) {
            try { Start-Service $s.Name -ErrorAction Stop; Write-Host ("已恢复服务 " + $s.Name) -ForegroundColor Green; $restored = $true } catch {}
        }
        if (-not $restored) {
            Write-Host '⚠ 360 服务自动恢复未成功（可能需管理员权限）——请手动开启 360 实时防护：管理员 PowerShell 执行 Start-Service "360实时防护"，或打开 360 主界面开启实时防护' -ForegroundColor Yellow
        }
        Remove-Item $flag -Force -ErrorAction SilentlyContinue
        Write-Host '   360 状态标记已清除（下次发布会话重新按需关闭）' 
    }
    Write-Host '   官网 healthcheck 可再跑一次确认'
} else {
    Write-Host '✗ intake 失败——失败原因已记录到 release-log.md 与服务器 DEV-STATUS.md' -ForegroundColor Red
    exit 1
}
