# EasySSH · CH-A 窗口开场脚本（装包→核版本→启动→dump）
# 用法：powershell -ExecutionPolicy Bypass -File tools\ch-a-open.ps1 [-Apk <path>]
# 产物：docs\it-e5\open-*.xml / open-*.png（供下一步取点用）
# 铁律：先装包并核 versionName；首个 dump 可能为空 → 自动重试一次。

param([string]$Apk = '')

$ErrorActionPreference = 'Stop'
$ROOT = 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH'
$ADB = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $ADB)) { $ADB = 'adb' }
$DEV = '192.168.200.161:5555'
$PKG = 'cn.easyssh.app'
if (-not $Apk) { $Apk = Join-Path $ROOT 'android\app\build\outputs\apk\debug\app-debug.apk' }
$OUT = Join-Path $ROOT 'docs\it-e5'
New-Item -ItemType Directory -Force $OUT | Out-Null

function A([string[]]$a) { & $ADB -s $DEV @a }

Write-Host '--- 1) 连接设备 ---'
& $ADB connect $DEV | Out-Null
& $ADB devices | Select-Object -Last 3

Write-Host '--- 2) 装包并核版本 ---'
$apkInfo = Get-Item $Apk
Write-Host ("APK: {0} bytes @ {1}" -f $apkInfo.Length, $apkInfo.LastWriteTime)
A install -r $Apk | Select-Object -Last 1
$ver = A shell "dumpsys package $PKG" | Select-String -Pattern 'versionName|lastUpdateTime|firstInstallTime' | Select-Object -First 3
$ver | ForEach-Object { Write-Host ('  ' + $_.Line.Trim()) }

Write-Host '--- 3) 启动（-W 等待窗口就绪）---'
A shell "am force-stop $PKG" | Out-Null
A shell "am start -W -n $PKG/.MainActivity" | Select-String -Pattern 'TotalTime|WaitTime|Status' | ForEach-Object { Write-Host ('  ' + $_.Line.Trim()) }
Start-Sleep -Seconds 3

Write-Host '--- 4) dump（失败或空节点自动重试一次）---'
$ok = $false
for ($i = 1; $i -le 2; $i++) {
  A shell 'uiautomator dump /sdcard/u.xml' | Out-Null
  $tmp = Join-Path $OUT ("open-$i.xml")
  A pull /sdcard/u.xml $tmp 2>$null | Out-Null
  if (Test-Path $tmp) {
    $raw = Get-Content $tmp -Raw -Encoding UTF8
    $cnt = ([regex]::Matches($raw, '<node ')).Count
    Write-Host ("  dump#$i nodes=$cnt")
    if ($cnt -gt 5) { $ok = $true; break }
  }
  Start-Sleep -Seconds 2
}
if (-not $ok) { Write-Host '  [WARN] dump 两次都不足 5 个节点，界面可能未就绪' -ForegroundColor Yellow }

Write-Host '--- 5) 截图 ---'
A shell 'screencap -p /sdcard/s.png' | Out-Null
A pull /sdcard/s.png (Join-Path $OUT 'open.png') | Out-Null

Write-Host '--- 6) 当前可点节点（供取点）---'
$xmlPath = Join-Path $OUT 'open-2.xml'
if (-not (Test-Path $xmlPath)) { $xmlPath = Join-Path $OUT 'open-1.xml' }
if (Test-Path $xmlPath) {
  [xml]$x = Get-Content $xmlPath -Encoding UTF8
  $x.SelectNodes('//node[@clickable="true"][@text!=""]') | ForEach-Object {
    Write-Host ("  '{0}' | {1}" -f $_.text, $_.bounds)
  }
}
Write-Host ''
Write-Host '下一步：按上面 bounds 取中心点击；任何输入动作后必须重新 dump 再取点。'
