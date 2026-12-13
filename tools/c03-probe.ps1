param([string]$DavUrl = 'http://127.0.0.1:8899', [string]$Pass = 'test1234')
$Root = Split-Path -Parent $PSScriptRoot
$Adb = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $Adb)) { $Adb = 'adb' }
$Dev = '192.168.200.161:5555'
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function A([string[]]$a) { & $Adb -s $Dev @a }
function AOut([string[]]$a) { (& $Adb -s $Dev @a) -join "`n" }
function Pull($tag) {
    A @('shell', 'uiautomator', 'dump', '/sdcard/_c03d.xml') | Out-Null
    $p = Join-Path $DumpDir ('c03d-' + $tag + '.xml')
    A @('pull', '/sdcard/_c03d.xml', $p) | Out-Null
    if (Test-Path $p) { try { return [xml](Get-Content $p -Raw -Encoding UTF8) } catch { return $null } }
    return $null
}
function Texts($xml) { if (-not $xml) { return '' }; return (($xml.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text }) -join ' | ') }
function TapText($xml, $text) {
    if (-not $xml) { return $false }
    $n = $xml.SelectNodes("//node[contains(@text,'$text')]") | Select-Object -First 1
    if (-not $n) { Say ('MISS ' + $text); return $false }
    $m = [regex]::Match($n.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    $cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
    $cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
    A @('shell', 'input', 'tap', $cx, $cy) | Out-Null
    Say ('tap ' + $text + ' @(' + $cx + ',' + $cy + ')')
    return $true
}

Say '=== C-03 probe: why push not sent ==='
A @('reverse', 'tcp:8899', 'tcp:8899') | Out-Null
A @('logcat', '-c') | Out-Null
A @('shell', 'am', 'force-stop', 'cn.easyssh.app') | Out-Null
A @('shell', 'am', 'start', '-n', 'cn.easyssh.app/.MainActivity') | Out-Null
Start-Sleep -Seconds 4
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 600
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 400

# go to Me then WebDAV page
A @('shell', 'input', 'tap', '1017', '2232') | Out-Null; Start-Sleep -Milliseconds 900
$me = Pull 'me'
Say ('me: ' + (Texts $me))
if (-not (TapText $me '备份与同步')) { Say 'ABORT: no webdav entry'; exit 1 }
Start-Sleep -Seconds 1
$d = Pull 'dav'
Say ('dav page: ' + (Texts $d))
$eds = @()
foreach ($e in $d.SelectNodes('//node[@class="android.widget.EditText"]')) {
    $m = [regex]::Match($e.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    $eds += [pscustomobject]@{ y = [int]$m.Groups[2].Value; cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2); cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2); t = $e.text }
}
$eds = @($eds | Sort-Object y)
Say ('edittexts=' + $eds.Count)
$i = 0; foreach ($e in $eds) { $i++; Say ("  [$i] y=$($e.y) center=($($e.cx),$($e.cy)) text='$($e.t)'") }
# field1 = url, field4 = passphrase (per fixture: 地址/账号/密码/口令)
if ($eds.Count -ge 1) {
    A @('shell', 'input', 'tap', $eds[0].cx, $eds[0].cy) | Out-Null; Start-Sleep -Milliseconds 300
    A @('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END') | Out-Null
    1..40 | ForEach-Object { A @('shell', 'input', 'keyevent', 'KEYCODE_DEL') | Out-Null }
    A @('shell', 'input', 'text', $DavUrl) | Out-Null; Start-Sleep -Milliseconds 300
    Say 'url typed'
}
if ($eds.Count -ge 4) {
    A @('shell', 'input', 'tap', $eds[3].cx, $eds[3].cy) | Out-Null; Start-Sleep -Milliseconds 300
    A @('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END') | Out-Null
    1..40 | ForEach-Object { A @('shell', 'input', 'keyevent', 'KEYCODE_DEL') | Out-Null }
    A @('shell', 'input', 'text', $Pass) | Out-Null; Start-Sleep -Milliseconds 300
    Say 'pass typed'
}
A @('shell', 'input', 'tap', '1100', '300') | Out-Null; Start-Sleep -Milliseconds 300
$d2 = Pull 'dav-filled'
Say ('after fill: ' + (($d2.SelectNodes('//node[@class="android.widget.EditText"]') | ForEach-Object { $_.text }) -join ' | '))

TapText $d2 '保存' | Out-Null
Start-Sleep -Milliseconds 900
$d3 = Pull 'dav-saved'
Say ('after save: ' + (Texts $d3))
# press push and immediately capture message
foreach ($label in @('推送到云', '推送')) { if (TapText $d3 $label) { break } }
Start-Sleep -Milliseconds 1200
$d4 = Pull 'dav-push-now'
Say ('PUSH-RESULT-PAGE: ' + (Texts $d4))
Start-Sleep -Seconds 3
$d5 = Pull 'dav-push-later'
Say ('PUSH-RESULT-LATER: ' + (Texts $d5))
Write-Output '=== app logcat webdav ==='
AOut @('logcat', '-d') | Select-String -Pattern 'webdav|WEBDAV|备份' | Select-Object -Last 8 | ForEach-Object { Say ('LOG ' + $_.Line.Trim().Substring(0,[Math]::Min(180,$_.Line.Trim().Length))) }
Say '=== probe end ==='
