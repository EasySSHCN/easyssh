# pool-sync-releaseversion-20261214.ps1 - 状态同步：记录类条目移除 releaseVersion 字段（消除 release-check 连日告警）
# 口径：不直改 json——走脚本（备份+写后读回+留日志），模式对齐 pool-update.ps1
# 依据：LEAD 审计指令 schedule-644b05ae ①：R-20261212-006/007/008 "记录但带 releaseVersion=5.3.9" 属状态未同步
param([string[]]$Ids = @('R-20261212-006','R-20261212-007','R-20261212-008'))
$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$PoolFile = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\requirements-pool.json'
$LOG  = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\pool-add.log'
$Bak  = "$PoolFile.backup-20261214-revsync"
Copy-Item $PoolFile $Bak
$pool = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
$fail = @()
foreach ($id in $Ids) {
  $item = $pool.items | Where-Object { $_.id -eq $id } | Select-Object -First 1
  if (-not $item) { $fail += "$id 未找到"; continue }
  if (@($item.PSObject.Properties.Name) -contains 'releaseVersion') {
    $item.PSObject.Properties.Remove('releaseVersion')
  }
  $item.detail = $item.detail + "`n【状态同步 2026-12-14】LEAD 审计指令：本条为记录/已知限制类，与具体发布版本无绑定关系，移除 releaseVersion 字段（原值 5.3.9 为登记时点版本，见本文件备份 $Bak）；消除 release-check.log 连日「状态未同步」告警。"
}
ConvertTo-Json $pool -Depth 12 | Set-Content $PoolFile -Encoding UTF8
# 写后读回复核
$check = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
foreach ($id in $Ids) {
  $c = $check.items | Where-Object { $_.id -eq $id } | Select-Object -First 1
  if (-not $c -or (@($c.PSObject.Properties.Name) -contains 'releaseVersion')) { $fail += "$id 复核失败"; continue }
  if (-not $c.detail.Contains('【状态同步 2026-12-14】')) { $fail += "$id 备注复核失败" }
}
if ($fail.Count -gt 0) { Write-Output ("ERR " + ($fail -join '; ')); Copy-Item $Bak $PoolFile -Force; exit 1 }
Add-Content -Path $LOG -Value "$(Get-Date -Format s) [pool-revsync] $($Ids -join ',') releaseVersion 移除并复核通过（备份 $Bak）" -Encoding UTF8
Write-Output "OK $($Ids.Count) 条状态同步完成并复核通过"
