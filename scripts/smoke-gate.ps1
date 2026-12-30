# smoke-gate.ps1 —— v5(M2)/F-P-02 发版冒烟门禁（push-release.ps1 上传前强制执行）
# 门禁项:
#   1) 产物存在性（便携版 exe 必须在 dist 目录）
#   2) 版本一致性（exe FileVersion == 配置版本）
#   3) 启动冒烟（分离启动便携版 → 8 秒内进程存活 → 强制结束）
# 任一失败 → 中止发布并写入 release-log.md（与 v5(M1) 对接发布执行记录日志规范一致）。
# 应急绕过：-SkipSmoke（仅限应急发布，须在执行记录中留痕）。
# 文档：docs/v5/冒烟门禁.md
param(
    [string]$Version,   # 裁定 A：缺省取 VERSION（唯一来源）；显式传入必须与之全等
    [string]$Dist,   # 产物目录（默认 <repo>\dist）
    [string]$Root,   # 仓库根（默认脚本上级目录）
    [switch]$SkipSmoke
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
if (-not $Dist) { $Dist = Join-Path $Root 'dist' }
$__verVal = ([System.IO.File]::ReadAllText((Join-Path $Root 'VERSION'), [System.Text.Encoding]::UTF8)).Trim()
if (-not $Version) { $Version = $__verVal }
elseif ($Version -ne $__verVal) {
    Write-Host "✗ -Version($Version) 与 VERSION($__verVal) 不一致：版本唯一来源为 VERSION" -ForegroundColor Red
    exit 1
}

# ---- 执行记录日志（与 push-release.ps1 的 Write-ReleaseLog 格式一致） ----
function Write-GateLog {
    param([string]$Stage, [string]$Result, [string]$Reason = '')
    $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $r = ($Reason -replace '\r?\n', ' / ').Trim()
    if ($r.Length -gt 200) { $r = $r.Substring(0, 200) + '…' }
    $line = "- $stamp [dev-machine(dsh)] v$Version $Stage`: $Result" + $(if ($r) { " — 原因: $r" } else { '' })
    $logFile = Join-Path $Root 'release-log.md'
    Add-Content $logFile $line -Encoding UTF8
}

function Fail {
    param([string]$Reason)
    Write-Host "✗ 冒烟门禁失败: $Reason" -ForegroundColor Red
    Write-GateLog '冒烟门禁' '失败' $Reason
    exit 1
}

# ---- 应急绕过 ----
if ($SkipSmoke) {
    Write-Host '⚠ --skip-smoke：已跳过冒烟门禁（仅限应急发布，已在执行记录留痕）' -ForegroundColor Yellow
    Write-GateLog '冒烟门禁' '已跳过' '调用方显式指定 skip-smoke（应急发布）'
    $global:LASTEXITCODE = 0
    exit 0
}

Write-Host "==> 冒烟门禁(v$Version)..."

# ---- 门禁 1：产物存在性 ----
$portable = Join-Path $Dist "EasySSH-$Version-portable.exe"
if (-not (Test-Path $portable)) {
    Fail "缺少便携版产物 $portable —— 请先跑构建脚本"
}

# ---- 门禁 2：版本一致性（FileVersion 与 ProductVersion 都要等于 VERSION —— 裁定 A 第 3 条） ----
$vi = (Get-Item $portable).VersionInfo
$fv = $vi.FileVersion
$pv = $vi.ProductVersion
if ($fv -ne $Version -or $pv -ne $Version) {
    Fail "便携版版本不符: FileVersion=$fv ProductVersion=$pv 期望 $Version（两者都必须相等）"
}
Write-Host "  [gate-1/2] 产物存在且 FileVersion=$fv / ProductVersion=$pv ✅"

# ---- 门禁 3：启动冒烟（分离启动 → 8 秒存活 → taskkill） ----
# v5.0.8:传 --smoke 跳过单实例注册——本机已有 EasySSH 运行时,门禁仍可独立验证新 exe 可正常启动
$p = Start-Process -FilePath $portable -ArgumentList '--smoke' -PassThru
Start-Sleep -Seconds 8
$alive = -not $p.HasExited
if ($alive) {
    try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch {}
}
if (-not $alive) {
    $code = $null
    try { $code = $p.ExitCode } catch {}
    $reason = "启动冒烟失败：进程 8 秒内退出(ExitCode=$code)。若本机已运行 360 安全卫士，请确认已将 dist 目录加入白名单后重试 —— 360 疑似拦截。"
    Fail $reason
}
Write-Host '  [gate-3]   启动冒烟通过(8 秒存活→已结束) ✅'

Write-Host "✅ 冒烟门禁通过(v$Version)" -ForegroundColor Green
Write-GateLog '冒烟门禁' '通过'
exit 0
