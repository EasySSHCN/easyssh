# EasySSH · CH-A（安卓）验收脚本
#
# 覆盖：E6 扫码接力导入建站 → E5 通知/前台服务 → E9 桌面快连 → 私钥 SAF 导入入口
# 用法：powershell -ExecutionPolicy Bypass -File tools\ch-a-android-verify.ps1 -Stage <prep|e6|e5|e9|teardown|all>
#
# 红线：adb reverse 只连 127.0.0.1；收尾 am force-stop + KEYCODE_HOME + pm clear + reverse --remove-all；APP 保留不卸载。

param(
  [ValidateSet('prep', 'e6', 'e5', 'e9', 'teardown', 'all')]
  [string]$Stage = 'prep'
)

$ErrorActionPreference = 'Stop'
$ROOT = 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH'
$ADB = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $ADB)) { $ADB = 'adb' }
$DEV = '192.168.200.161:5555'
$PKG = 'cn.easyssh.app'
$APK = Join-Path $ROOT 'android\app\build\outputs\apk\debug\app-debug.apk'
$OUT = Join-Path $ROOT 'docs\it-e5'
New-Item -ItemType Directory -Force $OUT | Out-Null

function A([string[]]$args) { & $ADB -s $DEV @args }
function Shot([string]$name) {
  A shell "screencap -p /sdcard/s.png" | Out-Null
  A pull /sdcard/s.png (Join-Path $OUT $name) | Out-Null
}
function Dump([string]$name) {
  A shell 'uiautomator dump /sdcard/u.xml' | Out-Null
  A pull /sdcard/u.xml (Join-Path $OUT $name) | Out-Null
}
function Tap([int]$x, [int]$y) { A shell "input tap $x $y" | Out-Null; Start-Sleep -Milliseconds 700 }
function TypeText([string]$t) { A shell "input text '$t'" | Out-Null; Start-Sleep -Milliseconds 500 }
function Hid([string]$n) { A shell "input keyevent $n" | Out-Null; Start-Sleep -Milliseconds 500 }

function DoPrep {
  Write-Host '--- prep ---'
  Start-Process -FilePath 'python' -ArgumentList 'tools\dev-ssh-server-any.py', '2222' -WorkingDirectory $ROOT -WindowStyle Hidden
  A install -r $APK | Select-Object -Last 1
  A shell "dumpsys package $PKG" | Select-String 'versionName' | Select-Object -First 1
  A shell "pm grant $PKG android.permission.POST_NOTIFICATIONS" | Out-Null
  A reverse tcp:2222 tcp:2222 | Out-Null
  A shell "am force-stop $PKG" | Out-Null
  A shell "pm clear $PKG" | Out-Null
  A shell "am start -n $PKG/.MainActivity" | Out-Null
  Start-Sleep -Seconds 5
  Dump 'cha-01-home.xml'
  Shot 'cha-01-home.png'
}

function DoE6 {
  Write-Host '--- e6 导入建站（同时验证 E6）---'
  Tap 924 216                    # 顶栏「接力」
  Start-Sleep -Seconds 1
  Dump 'cha-02-e6-dialog.xml'
  Tap 460 1146                   # 文本域
  TypeText 'easyssh://handoff?v=1&name=cha-lab&host=127.0.0.1&port=2222&user=test&auth=password'
  Tap 441 950                    # 解析
  Start-Sleep -Seconds 1
  Dump 'cha-03-e6-parsed.xml'
  Shot 'cha-03-e6-parsed.png'
  A shell 'uiautomator dump /sdcard/u.xml' | Out-Null
  $j = (& $ADB -s $DEV pull /sdcard/u.xml (Join-Path $OUT 'tmp.xml') | Out-Null; [xml](Get-Content (Join-Path $OUT 'tmp.xml') -Encoding UTF8))
  $btn = $j.SelectNodes('//node[@text="保存并连接"]') | Select-Object -First 1
  if ($btn) {
    if ($btn.bounds -match '\[(\d+),(\d+)\]\[(\d+),(\d+)\]') {
      Tap ([int](([int]$matches[1] + [int]$matches[3]) / 2)) ([int](([int]$matches[2] + [int]$matches[4]) / 2))
    }
  }
  Start-Sleep -Seconds 2
  Shot 'cha-04-e6-saved.png'
}

function DoE5 {
  Write-Host '--- e5 通知 + 前台服务 ---'
  A shell "dumpsys notification --noredact" | Select-String "$PKG|channel" | Select-Object -First 5
  Shot 'cha-05-before-xfer.png'
  A shell "dumpsys notification --noredact" | Out-File (Join-Path $OUT 'cha-05-notif-before.txt') -Encoding utf8
  Hid 'KEYCODE_HOME'
  Start-Sleep -Seconds 6
  A shell "dumpsys activity services $PKG" | Out-File (Join-Path $OUT 'cha-06-services.txt') -Encoding utf8
  A shell "dumpsys notification --noredact" | Out-File (Join-Path $OUT 'cha-06-notif-bg.txt') -Encoding utf8
  Shot 'cha-06-bg.png'
  Write-Host '  判据② 看 cha-06-services.txt 是否含 TransferService；cha-06-notif-bg.txt 是否仍有进度'
}

function DoE9 {
  Write-Host '--- e9 桌面快连 ---'
  A shell "cmd shortcut get-shortcuts --user 0 $PKG" | Out-File (Join-Path $OUT 'cha-07-shortcuts.txt') -Encoding utf8
  Get-Content (Join-Path $OUT 'cha-07-shortcuts.txt') -ErrorAction SilentlyContinue | Select-Object -First 20
}

function DoTeardown {
  Write-Host '--- teardown ---'
  A shell "am force-stop $PKG" | Out-Null
  Hid 'KEYCODE_HOME'
  A shell "pm clear $PKG" | Out-Null
  A reverse --remove-all | Out-Null
  A shell "pm list packages $PKG" | Out-Null
  Get-CimInstance Win32_Process -Filter "Name='python.exe'" |
    Where-Object { $_.CommandLine -match 'EasySSH.*dev-ssh-server' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  Write-Host 'teardown done（APP 保留未卸载）'
}

switch ($Stage) {
  'prep' { DoPrep }
  'e6' { DoE6 }
  'e5' { DoE5 }
  'e9' { DoE9 }
  'teardown' { DoTeardown }
  'all' { DoPrep; DoE6; DoE5; DoE9; DoTeardown }
}
