# set-version.ps1 -- 版本单一来源注入器（裁定 A）
#
# 唯一可手写的版本事实: <repo>/VERSION。本脚本负责把它注入派生文件，并做幂等/断言/回滚。
# 派生文件: src-tauri/tauri.conf.json (JSON 解析->改对象->2 空格序列化)
#           src-tauri/Cargo.toml      ([package] version，恰好 1 处)
#           [可选 -IncludeMobile] android/app/build.gradle.kts, harmony/AppScope/app.json5
#
# 用法:
#   powershell -File scripts\set-version.ps1                  # 用 VERSION 的值注入（幂等）
#   powershell -File scripts\set-version.ps1 -Version 5.3.10  # 显式指定（VERSION 与派生文件不一致时用它纠偏）
#   powershell -File scripts\set-version.ps1 -Check           # 只比对不写；漂移 exit 1
#   powershell -File scripts\set-version.ps1 -Rollback        # 恢复最近一次备份
#   powershell -File scripts\set-version.ps1 -IncludeMobile   # 同时注入移动端两处
#   powershell -File scripts\set-version.ps1 -AllowDowngrade  # 允许 versionCode 下调（默认禁止）
#
# 退出码: 0 = 成功/无漂移, 1 = 失败/有漂移
param(
    [string]$Version,
    [string]$RepoRoot,
    [switch]$Check,
    [switch]$Rollback,
    [switch]$IncludeMobile,
    [switch]$AllowDowngrade
)
$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }

function Fail([string]$msg) {
    Write-Output "SET-VERSION=FAIL"
    Write-Output "  原因: $msg"
    exit 1
}

function Backup-File([string]$path) {
    $stamp = (Get-Date).ToString('yyyyMMddHHmmss')
    $bak = "$path.bak-version-$stamp"
    Copy-Item $path $bak -Force
    return $bak
}

# 保留原文件的 BOM 状态：注入只应改「值」，不应顺手改编码（否则 diff 里会混入 BOM 噪声）
function Test-HasBom([string]$path) {
    $b = [System.IO.File]::ReadAllBytes($path)
    return ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
}
function Write-TextPreserveBom([string]$path, [string]$text, [bool]$hadBom) {
    $enc = New-Object System.Text.UTF8Encoding($hadBom)
    [System.IO.File]::WriteAllText($path, $text, $enc)
}

# ---------- 0. 读 VERSION（去 BOM/CR/LF/空白） ----------
function Read-VersionFile([string]$root) {
    $p = Join-Path $root 'VERSION'
    if (-not (Test-Path $p)) { Fail "缺少 VERSION 文件: $p" }
    $raw = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
    return $raw.Trim()
}

$verFile = Read-VersionFile $RepoRoot
if (-not $Version) { $Version = $verFile }

# ---------- 1. 格式与位宽断言（裁定 A 第 1 条） ----------
if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    Fail "版本格式非法: '$Version'（期望 x.y.z，禁止 v 前缀/后缀/空格）"
}
$vp = $Version.Split('.')
$maj = [int]$vp[0]; $min = [int]$vp[1]; $pat = [int]$vp[2]
if ($min -ge 100 -or $pat -ge 100) {
    Fail "位宽越界: major=$maj minor=$min patch=$pat —— 要求 0<=minor<100 且 0<=patch<100（patch>=100 会溢进 minor 位，minor>=100 会溢进 major 位）"
}
$newCode = $maj * 1000000 + $min * 10000 + $pat * 100

$confPath  = Join-Path $RepoRoot 'src-tauri\tauri.conf.json'
$cargoPath = Join-Path $RepoRoot 'src-tauri\Cargo.toml'
$gradlePath = Join-Path $RepoRoot 'android\app\build.gradle.kts'
$appJson5Path = Join-Path $RepoRoot 'harmony\AppScope\app.json5'

foreach ($p in @($confPath, $cargoPath)) {
    if (-not (Test-Path $p)) { Fail "缺少派生文件: $p" }
}

# ---------- 2. 回滚模式 ----------
if ($Rollback) {
    $targets = @($confPath, $cargoPath)
    if ($IncludeMobile) { $targets += @($gradlePath, $appJson5Path) }
    $done = 0
    foreach ($t in $targets) {
        $bak = Get-ChildItem "$t.bak-version-*" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($bak) { Copy-Item $bak.FullName $t -Force; Write-Output "  rollback: $t <= $($bak.Name)"; $done++ }
    }
    if ($done -eq 0) { Fail '未找到任何 .bak-version-* 备份，无法回滚' }
    Write-Output "SET-VERSION=ROLLEDBACK files=$done"
    exit 0
}

# ---------- 3. 逐文件比对/写入 ----------
$drift = @()
$changed = @()

# ---------- 3.0 预校验（两阶段：先把所有致命条件查完，任一不满足都不写盘，避免半写状态） ----------
$fatal = @()
# 3.0.1 tauri.conf.json 可解析且是对象
try {
    $confProbe = Get-Content $confPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $confProbe.PSObject.Properties['version']) { $fatal += "tauri.conf.json 无 version 字段" }
} catch { $fatal += "tauri.conf.json 解析失败: $($_.Exception.Message)" }
# 3.0.2 Cargo.toml 裸 version 行恰好 1 处
$cargoProbe = [regex]::Matches([System.IO.File]::ReadAllText($cargoPath, [System.Text.Encoding]::UTF8), '(?m)^version\s*=\s*"([^"]+)"\s*$')
if ($cargoProbe.Count -ne 1) { $fatal += "Cargo.toml 期望恰好 1 处裸 version 行，实际 $($cargoProbe.Count) 处" }
# 3.0.3 移动端：模式命中数 + versionCode 下调
$mobilePlan = @()
if ($IncludeMobile) {
    foreach ($pair in @(@{ Path = $gradlePath; CodePat = '(?m)^(\s*versionCode\s*=\s*)(\d+)(\s*)$'; NamePat = '(?m)^(\s*versionName\s*=\s*")([^"]+)("\s*)$' },
                        @{ Path = $appJson5Path; CodePat = '(?m)^(\s*"versionCode"\s*:\s*)(\d+)(\s*,?\s*)$'; NamePat = '(?m)^(\s*"versionName"\s*:\s*")([^"]+)("\s*,?\s*)$' })) {
        $p = $pair.Path
        if (-not (Test-Path $p)) { $fatal += "缺少移动端派生文件: $p"; continue }
        $txt0 = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
        $cm0 = [regex]::Matches($txt0, $pair.CodePat)
        $nm0 = [regex]::Matches($txt0, $pair.NamePat)
        if ($cm0.Count -ne 1) { $fatal += "$p 期望恰好 1 处 versionCode，实际 $($cm0.Count)" }
        if ($nm0.Count -ne 1) { $fatal += "$p 期望恰好 1 处 versionName，实际 $($nm0.Count)" }
        if ($cm0.Count -eq 1 -and $nm0.Count -eq 1) {
            $curCode0 = [int]$cm0[0].Groups[2].Value
            if (-not $AllowDowngrade -and $newCode -lt $curCode0) {
                $fatal += "$p versionCode 下调被拒: 现 $curCode0 -> 目标 $newCode（确需下调请显式 -AllowDowngrade，并在证据里写明原因）"
            }
            $mobilePlan += @{ Pair = $pair; Code = $curCode0; Name = $nm0[0].Groups[2].Value }
        }
    }
}
if ($fatal.Count -gt 0) {
    foreach ($f in $fatal) { Write-Output "  预校验失败: $f" }
    Fail "预校验未通过（共 $($fatal.Count) 项），未写入任何文件"
}

# 3.1 tauri.conf.json —— JSON 解析 -> 改对象 -> node 2 空格序列化（裁定 A 第 4 条）
$confObj = Get-Content $confPath -Raw -Encoding UTF8 | ConvertFrom-Json
$confCur = [string]$confObj.version
if ($confCur -ne $Version) {
    $drift += "src-tauri/tauri.conf.json=$confCur"
    if (-not $Check) {
        $bak = Backup-File $confPath
        $confBom = Test-HasBom $confPath
        # 走临时 .js 文件调用 node，避免 PS 5.1 对 -e 内联双引号的再引用剥除（已实测踩坑）
        $nodeJs = Join-Path $env:TEMP ("setver-" + [guid]::NewGuid().ToString('N') + '.js')
        $nodeSrc = "const fs=require('fs');" + "const ver=process.argv[2];const file=process.argv[3];" +
                   "const o=JSON.parse(fs.readFileSync(file,'utf8'));o.version=ver;" +
                   "fs.writeFileSync(file,JSON.stringify(o,null,2)+'\n','utf8');"
        [System.IO.File]::WriteAllText($nodeJs, $nodeSrc, (New-Object System.Text.UTF8Encoding($false)))
        & node $nodeJs $Version $confPath
        $nodeExit = $LASTEXITCODE
        Remove-Item $nodeJs -Force -ErrorAction SilentlyContinue
        if ($nodeExit -ne 0) { Fail "node 写 tauri.conf.json 失败(exit=$nodeExit)" }
        if ($confBom -and -not (Test-HasBom $confPath)) {
            $raw = [System.IO.File]::ReadAllBytes($confPath)
            $bom = [byte[]](0xEF, 0xBB, 0xBF)
            $withBom = New-Object byte[] ($bom.Length + $raw.Length)
            [Array]::Copy($bom, 0, $withBom, 0, 3); [Array]::Copy($raw, 0, $withBom, 3, $raw.Length)
            [System.IO.File]::WriteAllBytes($confPath, $withBom)
        }
        $after = (Get-Content $confPath -Raw -Encoding UTF8 | ConvertFrom-Json)
        if ([string]$after.version -ne $Version) { Fail "tauri.conf.json 回读不符: $($after.version) != $Version（备份 $bak）" }
        if (-not $after.productName) { Fail "tauri.conf.json 序列化后结构丢失(productName 为空)，已中止（备份 $bak）" }
        $changed += "src-tauri/tauri.conf.json: $confCur -> $Version"
    }
}

# 3.2 Cargo.toml —— [package] version 恰好 1 处
$cargoText = [System.IO.File]::ReadAllText($cargoPath, [System.Text.Encoding]::UTF8)
$cargoMs = [regex]::Matches($cargoText, '(?m)^version\s*=\s*"([^"]+)"\s*$')
if ($cargoMs.Count -ne 1) { Fail "Cargo.toml 期望恰好 1 处裸 version 行，实际 $($cargoMs.Count) 处" }
$cargoCur = $cargoMs[0].Groups[1].Value
if ($cargoCur -ne $Version) {
    $drift += "src-tauri/Cargo.toml=$cargoCur"
    if (-not $Check) {
        $bak = Backup-File $cargoPath
        $newText = [regex]::Replace($cargoText, '(?m)^(version\s*=\s*")[^"]+(")', '${1}' + $Version + '${2}')
        $cargoBom = Test-HasBom $cargoPath
        Write-TextPreserveBom $cargoPath $newText $cargoBom
        $reMs = [regex]::Matches([System.IO.File]::ReadAllText($cargoPath, [System.Text.Encoding]::UTF8), '(?m)^version\s*=\s*"([^"]+)"\s*$')
        if ($reMs.Count -ne 1 -or $reMs[0].Groups[1].Value -ne $Version) { Fail "Cargo.toml 回读不符（备份 $bak）" }
        $changed += "src-tauri/Cargo.toml: $cargoCur -> $Version"
    }
}

# 3.3 移动端（可选）
if ($IncludeMobile) {
    foreach ($pair in @(@{ Path = $gradlePath; CodePat = '(?m)^(\s*versionCode\s*=\s*)(\d+)(\s*)$'; NamePat = '(?m)^(\s*versionName\s*=\s*")([^"]+)("\s*)$' },
                        @{ Path = $appJson5Path; CodePat = '(?m)^(\s*"versionCode"\s*:\s*)(\d+)(\s*,?\s*)$'; NamePat = '(?m)^(\s*"versionName"\s*:\s*")([^"]+)("\s*,?\s*)$' })) {
        $p = $pair.Path
        if (-not (Test-Path $p)) { Fail "缺少移动端派生文件: $p" }
        $txt = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
        $cm = [regex]::Matches($txt, $pair.CodePat)
        $nm = [regex]::Matches($txt, $pair.NamePat)
        if ($cm.Count -ne 1) { Fail "$p 期望恰好 1 处 versionCode，实际 $($cm.Count)" }
        if ($nm.Count -ne 1) { Fail "$p 期望恰好 1 处 versionName，实际 $($nm.Count)" }
        $curCode = [int]$cm[0].Groups[2].Value
        $curName = $nm[0].Groups[2].Value
        $targetCode = $newCode
        if (-not $AllowDowngrade -and $targetCode -lt $curCode) {
            Fail "$p versionCode 下调被拒: 现 $curCode -> 目标 $targetCode（确需下调请显式 -AllowDowngrade，并在证据里写明原因）"
        }
        if ($curName -ne $Version) { $drift += "$($p.Replace($RepoRoot + '\',''))=$curName" }
        if ($curName -ne $Version -or $curCode -ne $targetCode) {
            if (-not $Check) {
                $bak = Backup-File $p
                $txt2 = [regex]::Replace($txt, $pair.CodePat, '${1}' + $targetCode + '${3}')
                $txt2 = [regex]::Replace($txt2, $pair.NamePat, '${1}' + $Version + '${3}')
                $hadBom = Test-HasBom $p
                Write-TextPreserveBom $p $txt2 $hadBom
                $cm2 = [regex]::Matches([System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8), $pair.CodePat)
                $nm2 = [regex]::Matches([System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8), $pair.NamePat)
                if ($cm2.Count -ne 1 -or [int]$cm2[0].Groups[2].Value -ne $targetCode) { Fail "$p versionCode 回读不符（备份 $bak）" }
                if ($nm2.Count -ne 1 -or $nm2[0].Groups[2].Value -ne $Version) { Fail "$p versionName 回读不符（备份 $bak）" }
                $changed += "$($p.Replace($RepoRoot + '\','')): $curName/$curCode -> $Version/$targetCode"
            }
        }
    }
}

# ---------- 4. 结论 ----------
Write-Output "  期望版本: $Version  versionCode: $newCode"
if ($Check) {
    if ($drift.Count -gt 0) {
        Write-Output "SET-VERSION=DRIFT"
        foreach ($d in $drift) { Write-Output "  漂移: $d" }
        exit 1
    }
    Write-Output "SET-VERSION=CHECK-PASS"
    exit 0
}
if ($changed.Count -gt 0) {
    foreach ($c in $changed) { Write-Output "  注入: $c" }
    Write-Output "SET-VERSION=APPLIED changes=$($changed.Count)"
} else {
    Write-Output "SET-VERSION=NOOP（派生文件已等于 $Version，未写入）"
}
exit 0
