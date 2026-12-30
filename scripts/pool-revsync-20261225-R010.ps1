# pool-revsync-20261225-R010.ps1 - 状态同步：R-20261212-010（记录类）撤掉误挂的 releaseVersion（消除 release-check 告警）
# 依据：2026-12-25 核查——5.3.9 产物构建（APK 07:30 / HAP 07:40 / manifest 13:22）早于该条 14:11 登记；5.3.9 HAP 无「已从剪贴板粘贴」文案（5.3.10 HAP 才有）；同批 005/009 同带 5.3.9，属整批回写
# 口径同 pool-sync-releaseversion-20261214.ps1：脚本备份 + 写后读回 + 留日志
param([string]$Id = 'R-20261212-010')
$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$PoolFile = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\requirements-pool.json'
$LOG = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\pool-add.log'
$Bak = "$PoolFile.backup-20261225-revsync"
Copy-Item $PoolFile $Bak
$pool = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
$item = $pool.items | Where-Object { $_.id -eq $Id } | Select-Object -First 1
if (-not $item) { Write-Output "ERR 未找到 $Id"; Copy-Item $Bak $PoolFile -Force; exit 1 }
if ($item.status -ne '记录') { Write-Output "ERR $Id 状态不是「记录」: $($item.status)"; Copy-Item $Bak $PoolFile -Force; exit 1 }
$old = if (@($item.PSObject.Properties.Name) -contains 'releaseVersion') { $item.releaseVersion } else { '' }
if (@($item.PSObject.Properties.Name) -contains 'releaseVersion') { $item.PSObject.Properties.Remove('releaseVersion') }
$item.detail = $item.detail + "`n【状态同步 2026-12-25】核查：v5.3.9 产物构建（APK 07:30 / HAP 07:40 / manifest 13:22）早于本条 14:11 登记，5.3.9 发布说明未列、5.3.9 HAP 无接力弹层剪贴板粘贴文案（5.3.10 HAP 才有），本条未随 5.3.9 发布；移除误挂的 releaseVersion（原值 $old），状态保持「记录」，消除 release-check 告警（备份 $Bak）。"
ConvertTo-Json $pool -Depth 12 | Set-Content $PoolFile -Encoding UTF8
# 写后读回复核
$fail = @()
$check = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
$c = $check.items | Where-Object { $_.id -eq $Id } | Select-Object -First 1
if (-not $c) { $fail += '读回未找到条目' }
if ($c -and (@($c.PSObject.Properties.Name) -contains 'releaseVersion')) { $fail += 'releaseVersion 仍存在' }
if ($c -and $c.status -ne '记录') { $fail += '状态被改' }
if ($c -and (-not $c.detail.Contains('【状态同步 2026-12-25】'))) { $fail += '备注未写入' }
if ($fail.Count -gt 0) { Write-Output ("ERR " + ($fail -join '; ')); Copy-Item $Bak $PoolFile -Force; exit 1 }
Add-Content -Path $LOG -Value "$(Get-Date -Format s) [pool-revsync] $Id releaseVersion 移除并复核通过（备份 $Bak）" -Encoding UTF8
Write-Output "OK $Id 状态同步完成并复核通过"
