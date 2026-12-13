# prebuild-version-gate.ps1 -- 构建前版本闸门（裁定 A 第 3/4 条）
#
# 判据（任一不满足 -> GATE-RESULT=FAIL，exit 1）:
#   1. <repo>/VERSION 存在且格式 x.y.z、minor/patch < 100
#   2. 派生文件(tauri.conf.json / Cargo.toml[,移动端])与 VERSION **全等** —— 即 set-version.ps1 -Check 通过
#      （等价于"任何人手改 version 都会被拦下"；不依赖注释标记，标记可删可伪造，等值不可）
#   3. git diff 里 version 行的改动仅作留痕打印（等值已由 2 保证）；若 2 失败，用 diff 定位可疑文件
#
# 用法:
#   powershell -File scripts\prebuild-version-gate.ps1                # 全量（含移动端）
#   powershell -File scripts\prebuild-version-gate.ps1 -DesktopOnly   # 只查桌面两处
#   powershell -File scripts\prebuild-version-gate.ps1 -AsObject      # 供其它脚本点调用（不 exit，返回 $true/$false）
# 退出码: 0 = PASS, 1 = FAIL
param(
    [string]$RepoRoot,
    [switch]$DesktopOnly,
    [switch]$AsObject
)
$ErrorActionPreference = 'Stop'
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }

function Emit([string]$line) { Write-Output $line }
function Gate-Fail([string]$why) {
    Emit "GATE-RESULT=FAIL"
    Emit "  原因: $why"
    if ($AsObject) { return $false }
    exit 1
}

# ---- 1. VERSION 格式 ----
$verPath = Join-Path $RepoRoot 'VERSION'
if (-not (Test-Path $verPath)) { Gate-Fail "缺少 VERSION 文件: $verPath" }
$ver = ([System.IO.File]::ReadAllText($verPath, [System.Text.Encoding]::UTF8)).Trim()
if ($ver -notmatch '^\d+\.\d+\.\d+$') { Gate-Fail "VERSION 格式非法: '$ver'（期望 x.y.z）" }
$vp = $ver.Split('.')
if ([int]$vp[1] -ge 100 -or [int]$vp[2] -ge 100) { Gate-Fail "VERSION 位宽越界: $ver（要求 minor<100 且 patch<100）" }
Emit "  VERSION=$ver"

# ---- 2. 派生文件等值（调 set-version -Check） ----
$sv = Join-Path $RepoRoot 'scripts\set-version.ps1'
if (-not (Test-Path $sv)) { Gate-Fail "缺少注入器: $sv" }
$svArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $sv, '-Check', '-RepoRoot', $RepoRoot)
if (-not $DesktopOnly) { $svArgs += '-IncludeMobile' }
$svOut = & powershell.exe $svArgs 2>&1
$svCode = $LASTEXITCODE
$svText = ($svOut | Out-String)

if ($svCode -ne 0) {
    Emit '  ---- set-version -Check 输出 ----'
    foreach ($l in ($svOut -split "`r?`n")) { if ($l.Trim()) { Emit "  $l" } }
    # 用 git diff 定位可疑手改
    $files = @('src-tauri/tauri.conf.json', 'src-tauri/Cargo.toml')
    if (-not $DesktopOnly) { $files += @('android/app/build.gradle.kts', 'harmony/AppScope/app.json5') }
    $eapSave2 = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $diff = @(& git -C $RepoRoot diff -- $files 2>&1 | ForEach-Object { "$_" })
    $ErrorActionPreference = $eapSave2
    $hits = @()
    foreach ($l in $diff) {
        if ($l -match '^[+-][^+-]' -and $l -match '"version"\s*:|version\s*=\s*"|versionCode\s*=|versionName\s*=\s*"|"versionCode"\s*:|"versionName"\s*:') { $hits += $l.Trim() }
    }
    if ($hits.Count -gt 0) {
        Emit '  ---- git diff 中的 version 行（手改轨迹） ----'
        foreach ($h in $hits) { Emit "  $h" }
    }
    Gate-Fail "派生文件与 VERSION($ver) 不一致，先跑 scripts\set-version.ps1（或回滚手改）"
}
Emit '  派生文件 == VERSION（tauri.conf.json / Cargo.toml' + $(if ($DesktopOnly) { '）' } else { ' / gradle / app.json5）' })

# ---- 3. git diff 留痕（不阻断） ----
# 注: git 会把 LF/CRLF 提示写到 stderr，$ErrorActionPreference='Stop' 下会抛 NativeCommandError；
# 这里临时降级为 Continue 并把 stderr 一起接住（已实测踩坑）
$traceFiles = @('src-tauri/tauri.conf.json', 'src-tauri/Cargo.toml')
$eapSave = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$traceDiff = @(& git -C $RepoRoot diff --numstat -- $traceFiles 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -match '^\d+\s+\d+\s+' })
$ErrorActionPreference = $eapSave
if ($traceDiff.Count -gt 0) {
    Emit '  注入留痕(git diff --numstat):'
    foreach ($l in $traceDiff) { Emit "  $l" }
}

Emit "GATE-RESULT=PASS version=$ver"
if ($AsObject) { return $true }
exit 0
