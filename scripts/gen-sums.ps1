# gen-sums.ps1 -- SHA256SUMS 唯一生成器 + 回读校验（裁定 A 追加 1）
#
# 目的：消灭“手写/复制第二份 SUMS”与“SUMS 指向已不存在产物”两类事故。
#   1) 扫定版产物目录 -> 生成 SUMS（UTF-8 无 BOM，行尾 LF）；
#   2) 写完**逐行回读**并与文件实际 hash 比对，MISMATCH != 0 即 FAIL；
#   3) 根目录只允许一份 `SHA256SUMS.txt`；检测到无扩展名的 `SHA256SUMS` 直接 FAIL。
#
# 用法:
#   powershell -File scripts\gen-sums.ps1                 # 生成（默认 dist\release -> 根 SHA256SUMS.txt）
#   powershell -File scripts\gen-sums.ps1 -Check          # 只校验既有 SUMS，不重写
#   powershell -File scripts\gen-sums.ps1 -DistDir dist\release -OutFile SHA256SUMS.txt
# 退出码: 0 = PASS / 1 = FAIL
param(
    [string]$RepoRoot,
    [string]$DistDir,
    [string]$OutFile,
    [string[]]$Patterns = @('*.apk', '*.hap', '*.exe', '*.zip', 'manifest*.json', '*.esshbak'),
    [string]$VersionFilter,   # 只收文件名含该版本的产物（发布清单用）；不传=全量（审计用）
    [switch]$Check
)
$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
if (-not $DistDir) { $DistDir = Join-Path $RepoRoot 'dist\release' }
if (-not $OutFile) { $OutFile = Join-Path $RepoRoot 'SHA256SUMS.txt' }

function Fail([string]$msg) { Write-Output "GEN-SUMS=FAIL"; Write-Output "  原因: $msg"; exit 1 }

# ---- 0. 唯一写入点：根目录、产物父目录(dist)与定版产物目录(dist\release)都不得存在无扩展名 SHA256SUMS ----
$dupDirs = @($RepoRoot, (Split-Path $DistDir -Parent), $DistDir) | Where-Object { $_ } | Select-Object -Unique
foreach ($d in $dupDirs) {
    $dup = Join-Path $d 'SHA256SUMS'
    if (Test-Path $dup) {
        Fail "检测到第二份清单 $dup —— 该目录只允许 SHA256SUMS.txt（同一事实两个写入点；过期清单会让读到的人拿到旧哈希）"
    }
}

# ---- 1. 定版产物目录 ----
if (-not (Test-Path $DistDir)) { Fail "产物目录不存在: $DistDir" }
$files = @()
foreach ($pat in $Patterns) {
    $files += Get-ChildItem $DistDir -File -Filter $pat -ErrorAction SilentlyContinue
}
$files = @($files | Sort-Object Name -Unique)
if ($VersionFilter) {
    $files = @($files | Where-Object { $_.Name -like "*$VersionFilter*" })
    Write-Output "  版本过滤: -VersionFilter $VersionFilter → 命中 $($files.Count) 件"
}
if ($files.Count -eq 0) { Fail "产物目录内未匹配到任何定版产物（$DistDir，模式: $($Patterns -join ',')）" }

# ---- 2. 生成模式：写文件 ----
if (-not $Check) {
    $lines = @()
    foreach ($f in $files) {
        $h = (Get-FileHash $f.FullName -Algorithm SHA256).Hash.ToLower()
        $lines += ("{0}  {1}" -f $h, $f.Name)
    }
    $text = ($lines -join "`n") + "`n"
    $bakPath = $null
    if (Test-Path $OutFile) {
        # 2026-12-13：备份**不留在产物目录**（dist 是交付位，任何"像清单但不是清单"的文件都会让读的人犹豫）
        # 2026-12-13 R2：备份目录移出项目树（release-backup 曾是"密钥集散地"，751MB 全在树内）
        # 目标 B:\EasySSH-archive\release-backup；可用 $env:EASYSSH_BACKUP_ROOT 覆盖
        $bakDir = if ($env:EASYSSH_BACKUP_ROOT) { $env:EASYSSH_BACKUP_ROOT } else { throw '缺少备份根：请设置环境变量 EASYSSH_BACKUP_ROOT（备份目录不放在仓库内；见 docs/release-signing-requirements.md）' }
        if (-not (Test-Path $bakDir)) { New-Item -ItemType Directory -Path $bakDir -Force | Out-Null }
        $bakPath = Join-Path $bakDir ((Split-Path $OutFile -Leaf) + '.bak-gensums-' + (Get-Date).ToString('yyyyMMddHHmmss'))
        Copy-Item $OutFile $bakPath -Force
    }
    [System.IO.File]::WriteAllText($OutFile, $text, (New-Object System.Text.UTF8Encoding($false)))
    Write-Output "  生成: $OutFile（$($lines.Count) 行，来源 $DistDir）"
    if ($bakPath) { Write-Output "  旧清单已备份: $(Split-Path $bakPath -Leaf)" }
}

# ---- 3. 回读校验（生成后必跑；-Check 模式直接跑） ----
if (-not (Test-Path $OutFile)) { Fail "待校验清单不存在: $OutFile" }
$raw = [System.IO.File]::ReadAllText($OutFile, [System.Text.Encoding]::UTF8)
$entries = @()
foreach ($l in ($raw -split "`r?`n")) {
    if ($l -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') { $entries += @{ Hash = $Matches[1].ToLower(); Name = $Matches[2].Trim() } }
    elseif ($l.Trim()) { Fail "清单存在无法解析的行: '$l'" }
}
if ($entries.Count -eq 0) { Fail "清单为空或格式不符（0 条可解析）" }

$mismatch = 0; $missing = 0; $ok = 0
foreach ($e in $entries) {
    $fp = Join-Path $DistDir $e.Name
    if (-not (Test-Path $fp)) {
        Write-Output "  [MISSING] $($e.Name) —— 清单引用的文件在 $DistDir 不存在"
        $missing++; continue
    }
    $actual = (Get-FileHash $fp -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $e.Hash) {
        Write-Output "  [MISMATCH] $($e.Name) 清单=$($e.Hash.Substring(0,12))… 实际=$($actual.Substring(0,12))…"
        $mismatch++
    } else { $ok++ }
}
# 反向检查：目录里有产物但清单没收录
$listed = @($entries | ForEach-Object { $_.Name })
foreach ($f in $files) {
    if ($listed -notcontains $f.Name) { Write-Output "  [MISSING-ROW] $($f.Name) —— 产物在目录中但清单未收录"; $missing++ }
}

Write-Output ("  回读: OK=$ok MISMATCH=$mismatch MISSING=$missing")
if ($mismatch -ne 0 -or $missing -ne 0) { Fail "清单与实际产物不一致（MISMATCH=$mismatch MISSING=$missing）" }
Write-Output "GEN-SUMS=PASS files=$($entries.Count) out=$OutFile"
exit 0
