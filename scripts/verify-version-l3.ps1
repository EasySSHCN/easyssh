# verify-version-l3.ps1 -- 产物级版本回读（裁定 A 第 2/3/6 条，L3 层）
#
# 只认"产物里那一格的实际值"，不认"注入脚本跑过了"。
#
# 阶段划分（裁定 A 第 6 条）:
#   -Phase Build   构建期可判: VERSION = 产物内(桌面 exe 的 FileVersion 与 ProductVersion 都要等) = 本地 manifest = SUMS
#   -Phase Publish 发布期再判: 追加 线上 site-data latestVersion = 线上 OTA manifest version
#
# 用法:
#   powershell -File scripts\verify-version-l3.ps1                         # Build 阶段，自动找 dist 产物
#   powershell -File scripts\verify-version-l3.ps1 -Phase Publish          # 追加线上两处
#   powershell -File scripts\verify-version-l3.ps1 -Exe a.exe -Apk b.apk -Hap c.hap
# 退出码: 0 = 全 PASS, 1 = 有 FAIL
param(
    [ValidateSet('Build', 'Publish')][string]$Phase = 'Build',
    [string]$Version,
    [string]$RepoRoot,
    [string]$Exe,
    [string]$Apk,
    [string]$Hap,
    [string]$OutFile,
    [switch]$AllowNoExe,   # 仅移动端发布等无桌面产物场景才允许跳过 exe 回读（默认要求 exe 必须存在）
    [string]$BaseUrl = 'https://easyssh.cn'
)
$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
if (-not $Version) { $Version = ([System.IO.File]::ReadAllText((Join-Path $RepoRoot 'VERSION'), [System.Text.Encoding]::UTF8)).Trim() }
if ($Version -notmatch '^\d+\.\d+\.\d+$') { Write-Output "L3-RESULT=FAIL"; Write-Output "  原因: 版本格式非法 '$Version'"; exit 1 }

$rows = New-Object System.Collections.ArrayList
function Check([string]$artifact, [string]$expected, [string]$actual) {
    $ok = ($actual -eq $expected)
    $tag = if ($ok) { 'PASS' } else { 'FAIL' }
    [void]$rows.Add(("artifact={0} expected={1} actual={2} {3}" -f $artifact, $expected, $(if ($actual) { $actual } else { '<空>' }), $tag))
    Write-Output ("  [{0}] {1}: 期望 {2} / 实际 {3}" -f $tag, $artifact, $expected, $(if ($actual) { $actual } else { '<空>' }))
}
function Note([string]$artifact, [string]$text) {
    [void]$rows.Add(("artifact={0} note={1}" -f $artifact, $text))
    Write-Output ("  [SKIP] {0}: {1}" -f $artifact, $text)
}
function Warn([string]$artifact, [string]$text) {
    [void]$rows.Add(("artifact={0} warn={1}" -f $artifact, $text))
    Write-Output ("  [WARN] {0}: {1}" -f $artifact, $text)
}
# 显式通过（用于"判据允许但字面不同"的情形，如 NSIS 安装器四段式版本）
function CheckOk([string]$artifact, [string]$expected, [string]$actual, [string]$why) {
    [void]$rows.Add(("artifact={0} expected={1} actual={2} PASS note={3}" -f $artifact, $expected, $actual, $why))
    Write-Output ("  [PASS] {0}: 期望 {1} / 实际 {2} — {3}" -f $artifact, $expected, $actual, $why)
}

# 产物类型判定：NSIS 引导安装器（按内容里是否有 "Nullsoft" 标记，不按文件名模糊匹配）
function Test-NsisInstaller([string]$path) {
    try {
        $bytes = [System.IO.File]::ReadAllBytes($path)
        $ascii = [System.Text.Encoding]::ASCII.GetString($bytes)
        return ($ascii -match 'Nullsoft')
    } catch { return $false }
}

# FileVersion 判据（裁定：NSIS 安装器允许四段式，但前三段必须严格等于 VERSION；裸 exe 仍严格全等）
function Check-ExeFileVersion([string]$artifact, [string]$actual, [bool]$allowFourPart) {
    if ($actual -eq $Version) { Check $artifact $Version $actual; return }
    if ($allowFourPart) {
        $m4 = [regex]::Match($actual, '^(\d+)\.(\d+)\.(\d+)\.(\d+)$')
        if ($m4.Success) {
            $head = "{0}.{1}.{2}" -f $m4.Groups[1].Value, $m4.Groups[2].Value, $m4.Groups[3].Value
            $tail = $m4.Groups[4].Value
            if ($head -eq $Version) {
                CheckOk $artifact $Version $actual 'NSIS 安装器：FileVersion 四段式，前三段严格等于 VERSION'
                if ($tail -ne '0') { Warn $artifact "第四段非 0（$actual）：前三段与 VERSION 一致已放过，但第四段被写脏，需人工确认版本字段来源" }
                return
            }
        }
    }
    Check $artifact $Version $actual
}

# ---------- 1. 桌面 exe：FileVersion 与 ProductVersion 都要等（第 3 条） ----------
$exeList = @()
if ($Exe) { $exeList = @($Exe) }
else {
    foreach ($c in @((Join-Path $RepoRoot "dist\EasySSH-$Version-portable.exe"),
                     (Join-Path $RepoRoot "dist\EasySSH-$Version.exe"))) {
        if (Test-Path $c) { $exeList += $c }
    }
}
if ($exeList.Count -eq 0) {
    if ($AllowNoExe) { Note 'desktop-exe' "dist 下未找到 v$Version 的 exe（已显式 -AllowNoExe，跳过）" }
    else { Check 'desktop-exe' $Version "<dist 下无 v$Version 的 exe（portable/安装版）>" }
} else {
    foreach ($e in $exeList) {
        if (-not (Test-Path $e)) { Check ("exe:" + (Split-Path $e -Leaf)) $Version '<文件不存在>'; continue }
        $vi = (Get-Item $e).VersionInfo
        $leaf = Split-Path $e -Leaf
        $isNsis = Test-NsisInstaller $e
        Check-ExeFileVersion "exe:$leaf#FileVersion" ([string]$vi.FileVersion) $isNsis
        Check "exe:$leaf#ProductVersion" $Version ([string]$vi.ProductVersion)
        if ($isNsis) { Note "exe:$leaf#type" '判定为 NSIS 引导安装器（内容含 Nullsoft 标记）→ FileVersion 允许四段式，前三段须等于 VERSION' }
    }
}

# ---------- 2. 移动端产物（可选） ----------
if ($Apk) {
    if (-not (Test-Path $Apk)) { Check "apk:" + (Split-Path $Apk -Leaf) $Version '<文件不存在>' }
    else {
        $aapt = Get-Command aapt2 -ErrorAction SilentlyContinue
        if (-not $aapt) {
            $cand = Get-ChildItem "$env:LOCALAPPDATA\Android\Sdk\build-tools" -Filter 'aapt2.exe' -Recurse -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | Select-Object -First 1
            if ($cand) { $aapt = $cand.FullName } else { $aapt = $null }
        }
        if (-not $aapt) { Note ("apk:" + (Split-Path $Apk -Leaf)) '本机无 aapt2，无法回读 APK 内部版本（不算 PASS）' }
        else {
            $badging = & $aapt dump badging $Apk 2>$null
            $line = ($badging | Select-String -Pattern "^package: name=" | Select-Object -First 1).Line
            if (-not $line) { Check ("apk:" + (Split-Path $Apk -Leaf)) $Version '<badging 无 package 行>' }
            else {
                $vn = ([regex]::Match($line, "versionName='([^']*)'")).Groups[1].Value
                $vc = ([regex]::Match($line, "versionCode='([^']*)'")).Groups[1].Value
                $vp = $Version.Split('.')
                $expectCode = [string]([int]$vp[0] * 1000000 + [int]$vp[1] * 10000 + [int]$vp[2] * 100)
                Check ("apk:" + (Split-Path $Apk -Leaf) + "#versionName") $Version $vn
                Check ("apk:" + (Split-Path $Apk -Leaf) + "#versionCode") $expectCode $vc
            }
        }
    }
}
if ($Hap) {
    if (-not (Test-Path $Hap)) { Check ("hap:" + (Split-Path $Hap -Leaf)) $Version '<文件不存在>' }
    else {
        $tmp = Join-Path $env:TEMP ("verl3-hap-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            Expand-Archive -Path $Hap -DestinationPath $tmp -Force -ErrorAction Stop
            $mj = Get-ChildItem $tmp -Recurse -Filter 'module.json' -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $mj) { Check ("hap:" + (Split-Path $Hap -Leaf)) $Version '<解包无 module.json>' }
            else {
                $jo = Get-Content $mj.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                $app = $jo.app
                $vn = [string]$app.versionName
                $vc = [string]$app.versionCode
                $vp = $Version.Split('.')
                $expectCode = [string]([int]$vp[0] * 1000000 + [int]$vp[1] * 10000 + [int]$vp[2] * 100)
                Check ("hap:" + (Split-Path $Hap -Leaf) + "#versionName") $Version $vn
                Check ("hap:" + (Split-Path $Hap -Leaf) + "#versionCode") $expectCode $vc
            }
        } catch { Check ("hap:" + (Split-Path $Hap -Leaf)) $Version ('<解包失败: ' + $_.Exception.Message + '>') }
        finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# ---------- 3. 本地 manifest 与 SUMS（构建期） ----------
$man = Join-Path $RepoRoot 'dist\release\manifest.json'
if (Test-Path $man) {
    $mv = [string](Get-Content $man -Raw -Encoding UTF8 | ConvertFrom-Json).version
    Check 'local-manifest:dist/release/manifest.json' $Version $mv
} else { Note 'local-manifest' 'dist/release/manifest.json 不存在，跳过' }

# 3.1 发布清单（dist\SHA256SUMS.txt，发布页引用）——逐行回读本版产物
$distSums = Join-Path $RepoRoot 'dist\SHA256SUMS.txt'
if (Test-Path $distSums) {
    $dEntries = @()
    foreach ($l in (Get-Content $distSums -Encoding UTF8)) {
        if ($l -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') { $dEntries += @{ Hash = $Matches[1].ToLower(); Name = $Matches[2].Trim() } }
    }
    $dMine = @($dEntries | Where-Object { $_.Name -like "*$Version*" })
    if ($dMine.Count -eq 0) { Note 'dist-sums' "dist/SHA256SUMS.txt 无 v$Version 条目（发布清单未收本版）" }
    else {
        foreach ($e in $dMine) {
            $fp2 = Join-Path $RepoRoot ('dist\' + $e.Name)
            if (-not (Test-Path $fp2)) { Check ("dist-sums:" + $e.Name) 'exists' '<文件不存在>'; continue }
            Check ("dist-sums:" + $e.Name) $e.Hash (Get-FileHash $fp2 -Algorithm SHA256).Hash.ToLower()
        }
    }
} else { Note 'dist-sums' 'dist/SHA256SUMS.txt 不存在，跳过发布清单回读' }

$sumsFiles = @((Join-Path $RepoRoot 'SHA256SUMS.txt'), (Join-Path $RepoRoot 'SHA256SUMS')) | Where-Object { Test-Path $_ }
if ($sumsFiles.Count -eq 0) { Note 'sums' '未找到 SHA256SUMS(.txt)' }
else {
    foreach ($s in $sumsFiles) {
        $leaf = Split-Path $s -Leaf
        $entries = @()
        foreach ($l in (Get-Content $s -Encoding UTF8)) {
            if ($l -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') { $entries += @{ Hash = $Matches[1].ToLower(); Name = $Matches[2].Trim() } }
        }
        $mine = @($entries | Where-Object { $_.Name -like "*$Version*" })
        if ($mine.Count -eq 0) { Note "sums:$leaf" "无 v$Version 条目（历史 SUMS 未更新，不算 FAIL，但需在交付说明里标注）" ; continue }
        foreach ($e in $mine) {
            $fp = Join-Path $RepoRoot ("dist\release\" + $e.Name)
            if (-not (Test-Path $fp)) { Check ("sums:${leaf}:" + $e.Name) 'exists' '<文件不存在>'; continue }
            $h = (Get-FileHash $fp -Algorithm SHA256).Hash.ToLower()
            Check ("sums:${leaf}:" + $e.Name) $e.Hash $h
        }
    }
}

# ---------- 4. 线上（发布期） ----------
if ($Phase -eq 'Publish') {
    $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36'
    try {
        $sd = Invoke-RestMethod -Uri ($BaseUrl + '/data/site-data.json') -Headers @{ 'User-Agent' = $ua; 'Cache-Control' = 'no-cache' } -TimeoutSec 30
        $lv = $null
        if ($sd.PSObject.Properties['latestVersion']) { $lv = [string]$sd.latestVersion }
        elseif ($sd.PSObject.Properties['version']) { $lv = [string]$sd.version }
        Check 'live:site-data.latestVersion' $Version $lv
    } catch { Check 'live:site-data.latestVersion' $Version ('<请求失败: ' + $_.Exception.Message + '>') }
    try {
        $om = Invoke-RestMethod -Uri ($BaseUrl + '/ota/android/manifest.json') -Headers @{ 'User-Agent' = $ua; 'Cache-Control' = 'no-cache' } -TimeoutSec 30
        Check 'live:ota-android-manifest.version' $Version ([string]$om.version)
    } catch { Check 'live:ota-android-manifest.version' $Version ('<请求失败: ' + $_.Exception.Message + '>') }

    # 追加1：对外发布前，SUMS 必须由生成器回读校验通过（禁止手写/复制第二份）
    $gsScript = Join-Path $RepoRoot 'scripts\gen-sums.ps1'
    if (Test-Path $gsScript) {
        $gsOut = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $gsScript -RepoRoot $RepoRoot -Check 2>&1 | ForEach-Object { "$_" })
        if (($gsOut -join "`n") -match 'GEN-SUMS=PASS') {
            Check 'sums:gen-sums-check' 'GEN-SUMS=PASS' 'GEN-SUMS=PASS'
        } else {
            Check 'sums:gen-sums-check' 'GEN-SUMS=PASS' ('<未通过: ' + (($gsOut -join ' / ').Substring(0, [Math]::Min(160, ($gsOut -join ' / ').Length))) + '>')
        }
    } else {
        Note 'sums:gen-sums-check' '未找到 scripts\gen-sums.ps1，跳过生成器校验'
    }
}

# ---------- 5. 证据落盘 + 结论 ----------
if (-not $OutFile) {
    $dir = Join-Path $RepoRoot ("docs\it-" + ($Version -replace '\.', ''))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $OutFile = Join-Path $dir 'version-readback.txt'
}
$fails = @($rows | Where-Object { $_ -like '* FAIL' })
$passes = @($rows | Where-Object { $_ -like '* PASS' })
if ($passes.Count -eq 0 -and $fails.Count -eq 0) {
    # 0 命中不等于通过：一条判据都没读到时必须报 FAIL，否则"空证据"会被当成绿
    [void]$rows.Add('artifact=<none> expected=至少一条回读 actual=0 条 FAIL')
    $fails = @($rows | Where-Object { $_ -like '* FAIL' })
}
$header = @(
    "# verify-version-l3  phase=$Phase  version=$Version  at=$((Get-Date).ToString('s'))",
    "# repo=$RepoRoot"
)
$all = $header + @($rows) + @(("L3-RESULT=" + $(if ($fails.Count -eq 0) { 'PASS' } else { 'FAIL' }) + " checks=$($rows.Count) fail=$($fails.Count)"))
[System.IO.File]::WriteAllText($OutFile, (($all -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
Write-Output ("  证据: {0}（{1} 行，FAIL={2}）" -f $OutFile, $rows.Count, $fails.Count)
if ($fails.Count -eq 0) { Write-Output 'L3-RESULT=PASS'; exit 0 } else { Write-Output 'L3-RESULT=FAIL'; exit 1 }
