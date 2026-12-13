# sync-webroot-sitedata.ps1 - 官网升级入口的 webroot 同步（机制化，2026-12-13 立）
#
# 背景：intake 只把 site-data.json 写到 /opt/dsh/workspace/easyssh-site/site/data/，
#       而客户端实际读的是 /www/wwwroot/easyssh.cn/data/site-data.json。
#       2026-12-13 发布 v5.3.10 时两者脱节（webroot 仍 5.3.2），手工补过一次；
#       本脚本把这一步机制化：比对 -> 需要时备份并同步 -> 回读 latestVersion 必须等于 VERSION。
#
# 判据：SYNC-RESULT=PASS 且回读 latestVersion == VERSION；否则 SYNC-RESULT=FAIL 非零退出。
# 实现：把远端逻辑写成临时 .sh 再 scp 执行（避免 PowerShell 引号与远端 shell 打架）。

param(
    [string]$Server = 'root@la.trae.show',
    [int]$Port = 4685,
    [string]$SshKey = 'P:\Program Files (x86)\EasySSH\keys\id_ed25519_easyssh',
    [string]$SrcPath = '/opt/dsh/workspace/easyssh-site/site/data/site-data.json',
    [string]$DstPath = '/www/wwwroot/easyssh.cn/data/site-data.json',
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot)
)

$ErrorActionPreference = 'Stop'

$verFile = Join-Path $RepoRoot 'VERSION'
if (-not (Test-Path $verFile)) { Write-Output 'SYNC-RESULT=FAIL reason=VERSION_missing'; exit 1 }
$Version = ((Get-Content $verFile -Raw) -replace '\s', '')
Write-Output "  target_version=$Version"

$sh = @"
#!/bin/sh
set -e
SRC="$SrcPath"
DST="$DstPath"
gv() { grep -o 'latestVersion[^,]*' "`$1" | head -1 | sed -e 's/.*latestVersion[": ]*//' -e 's/["].*//' ; }
sv=`$(gv "`$SRC"); dv=`$(gv "`$DST")
echo "src=`$sv dst=`$dv"
if [ "`$sv" != "`$dv" ]; then
  cp -p "`$DST" "`$DST.bak-`$(date +%Y%m%d-%H%M%S)"
  cp "`$SRC" "`$DST"
  chown www:www "`$DST" 2>/dev/null || true
  chmod 644 "`$DST"
  echo "copied=1"
else
  echo "copied=0"
fi
echo "final=`$(gv "`$DST")"
"@

$tmp = Join-Path $env:TEMP ('sync-sitedata-' + [guid]::NewGuid().ToString('N') + '.sh')
[System.IO.File]::WriteAllText($tmp, ($sh -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))

$remoteSh = '/tmp/sync-sitedata-run.sh'
& scp -q -i $SshKey -P $Port $tmp "${Server}:$remoteSh"
Remove-Item $tmp -Force -ErrorAction SilentlyContinue

$out = & ssh -i $SshKey -p $Port -o BatchMode=yes $Server "sh $remoteSh; rc=`$?; rm -f $remoteSh; exit `$rc" 2>&1
$out | ForEach-Object { Write-Output ("  " + $_) }

$final = ($out | Where-Object { $_ -match '^final=' } | Select-Object -Last 1)
$final = (($final -replace '^final=', '') -replace '\s', '')
if ($final -eq $Version) {
    Write-Output "SYNC-RESULT=PASS webroot_version=$final"
    exit 0
}
Write-Output "SYNC-RESULT=FAIL expected=$Version actual=$final"
exit 1
