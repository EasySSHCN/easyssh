param([string]$HostName = 'c03', [string]$DavUrl = 'http://127.0.0.1:8899', [string]$Pass = 'test1234')
$Root = Split-Path -Parent $PSScriptRoot
$Adb = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $Adb)) { $Adb = 'adb' }
$Dev = '192.168.200.161:5555'
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function A([string[]]$a) { & $Adb -s $Dev @a }
function AOut([string[]]$a) { (& $Adb -s $Dev @a) -join "`n" }
function Pull($tag) {
    A @('shell', 'uiautomator', 'dump', '/sdcard/_c03.xml') | Out-Null
    $p = Join-Path $DumpDir ('c03a-' + $tag + '.xml')
    A @('pull', '/sdcard/_c03.xml', $p) | Out-Null
    if (Test-Path $p) { try { return [xml](Get-Content $p -Raw -Encoding UTF8) } catch { return $null } }
    return $null
}
function Center($xml, $text) {
    if (-not $xml) { return $null }
    $n = $xml.SelectNodes("//node[@text='$text']") | Select-Object -First 1
    if (-not $n) { return $null }
    $m = [regex]::Match($n.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    if (-not $m.Success) { return $null }
    return @{ cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2); cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2) }
}
function Tap($pt, $what) { if (-not $pt) { Say ('MISS ' + $what); return $false }; A @('shell', 'input', 'tap', $pt.cx, $pt.cy) | Out-Null; Say ('tap ' + $what + ' @(' + $pt.cx + ',' + $pt.cy + ')'); return $true }

Say '=== C-03 segment1 (android) start ==='
A @('reverse', 'tcp:8899', 'tcp:8899') | Out-Null
Say ('reverse: ' + ((AOut @('reverse', '--list')) -replace "`n", ' | '))
A @('shell', 'am', 'force-stop', 'cn.easyssh.app') | Out-Null
A @('shell', 'am', 'start', '-n', 'cn.easyssh.app/.MainActivity') | Out-Null
Start-Sleep -Seconds 4
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 700
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 500
Say ('FG: ' + (AOut @('shell', "dumpsys window | grep mCurrentFocus")).Trim())

# go to Me tab (clickable container)
A @('shell', 'input', 'tap', '1017', '2232') | Out-Null; Start-Sleep -Milliseconds 900
$x = Pull 'me'
if ($x) {
    $txt = ($x.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text }) -join '|'
    Say ('me page: ' + $txt)
}
# open WebDAV backup page
$dav = Center $x '备份与同步（WebDAV）'
if (-not $dav) { $dav = $null; foreach ($n in $x.SelectNodes('//node[contains(@text,"备份与同步")]')) { $m=[regex]::Match($n.bounds,'\[(\d+),(\d+)\]\[(\d+),(\d+)\]'); if ($m.Success) { $dav = @{ cx=[int](([int]$m.Groups[1].Value+[int]$m.Groups[3].Value)/2); cy=[int](([int]$m.Groups[2].Value+[int]$m.Groups[4].Value)/2) }; break } } }
if ($dav) { Tap $dav '备份与同步'; Start-Sleep -Seconds 1 } else { Say 'ABORT: webdav entry not found' }

$y = Pull 'dav'
if ($y) {
    $eds = $y.SelectNodes('//node[@class="android.widget.EditText"]')
    Say ('webdav inputs=' + $eds.Count)
    if ($eds.Count -ge 1) { $b = $eds[0].bounds; $m=[regex]::Match($b,'\[(\d+),(\d+)\]\[(\d+),(\d+)\]'); $cx=[int](([int]$m.Groups[1].Value+[int]$m.Groups[3].Value)/2); $cy=[int](([int]$m.Groups[2].Value+[int]$m.Groups[4].Value)/2); A @('shell','input','tap',$cx,$cy) | Out-Null; Start-Sleep -Milliseconds 300; A @('shell','input','keyevent','KEYCODE_MOVE_END') | Out-Null; 1..40 | ForEach-Object { A @('shell','input','keyevent','KEYCODE_DEL') | Out-Null }; A @('shell','input','text',$DavUrl) | Out-Null; Say 'filled url' }
    if ($eds.Count -ge 4) { $b = $eds[3].bounds; $m=[regex]::Match($b,'\[(\d+),(\d+)\]\[(\d+),(\d+)\]'); $cx=[int](([int]$m.Groups[1].Value+[int]$m.Groups[3].Value)/2); $cy=[int](([int]$m.Groups[2].Value+[int]$m.Groups[4].Value)/2); A @('shell','input','tap',$cx,$cy) | Out-Null; Start-Sleep -Milliseconds 300; A @('shell','input','keyevent','KEYCODE_MOVE_END') | Out-Null; 1..40 | ForEach-Object { A @('shell','input','keyevent','KEYCODE_DEL') | Out-Null }; A @('shell','input','text',$Pass) | Out-Null; Say 'filled pass' }
    Start-Sleep -Milliseconds 400
    $y2 = Pull 'dav-filled'
    Tap (Center $y2 '保存') 'dav-save' | Out-Null; Start-Sleep -Milliseconds 800
    $y3 = Pull 'dav-saved'
    Tap (Center $y3 '推送') 'dav-push' | Out-Null; Start-Sleep -Seconds 4
}
# create host c03 (only save)
A @('shell', 'input', 'tap', '135', '2232') | Out-Null; Start-Sleep -Milliseconds 800
A @('shell', 'input', 'tap', '1068', '216') | Out-Null; Start-Sleep -Seconds 2
foreach ($f in @(@{ y = 492; v = $HostName }, @{ y = 744; v = '127.0.0.1' }, @{ y = 996; v = '2222'; x = 327; del = 2 }, @{ y = 996; v = 'test'; x = 825; del = 6 })) {
    $tx = if ($f.x) { $f.x } else { 576 }
    A @('shell', 'input', 'tap', $tx, $f.y) | Out-Null; Start-Sleep -Milliseconds 250
    if ($f.del) { A @('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END') | Out-Null; 1..$f.del | ForEach-Object { A @('shell', 'input', 'keyevent', 'KEYCODE_DEL') | Out-Null } }
    A @('shell', 'input', 'text', $f.v) | Out-Null; Start-Sleep -Milliseconds 250
}
A @('shell', 'input', 'tap', '1100', '300') | Out-Null; Start-Sleep -Milliseconds 400
$z = Pull 'form'
Tap (Center $z '保存') 'form-save' | Out-Null; Start-Sleep -Seconds 1
$z2 = Pull 'after-save'
Say ('list after save: ' + (($z2.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text }) -join '|'))

# push again from Me tab
A @('shell', 'input', 'tap', '1017', '2232') | Out-Null; Start-Sleep -Milliseconds 800
$m2 = Pull 'me2'
foreach ($n in $m2.SelectNodes('//node[contains(@text,"备份与同步")]')) { $m=[regex]::Match($n.bounds,'\[(\d+),(\d+)\]\[(\d+),(\d+)\]'); if ($m.Success) { A @('shell','input','tap',[int](([int]$m.Groups[1].Value+[int]$m.Groups[3].Value)/2),[int](([int]$m.Groups[2].Value+[int]$m.Groups[4].Value)/2)) | Out-Null; break } }
Start-Sleep -Seconds 1
$p2 = Pull 'dav-push2'
Tap (Center $p2 '推送') 'dav-push2' | Out-Null
Start-Sleep -Seconds 5
Say '=== segment1 end ==='
