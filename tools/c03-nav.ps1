param([string]$Serial = 'PQY0221128016894', [string]$Url = 'http://127.0.0.1:8899', [string]$Pass = 'test1234')
$Root = Split-Path -Parent $PSScriptRoot
$Adb = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $Adb)) { $Adb = 'adb' }
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function A([string[]]$a) { & $Adb -s $Serial @a }
function Dump($tag) {
    A @('shell', 'uiautomator', 'dump', '/sdcard/_k.xml') | Out-Null
    $p = Join-Path $DumpDir ('k-' + $tag + '.xml')
    A @('pull', '/sdcard/_k.xml', $p) | Out-Null
    if (Test-Path $p) { try { return [xml](Get-Content $p -Raw -Encoding UTF8) } catch { return $null } }
    return $null
}
function Texts($x) { if (-not $x) { return '' }; return (($x.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text }) -join '|') }
function Btn($x, $text, [switch]$Exact) {
    if (-not $x) { return $null }
    $sel = if ($Exact) { "//node[@text='$text']" } else { "//node[contains(@text,'$text')]" }
    $cands = @($x.SelectNodes($sel))
    for ($i = $cands.Count - 1; $i -ge 0; $i--) {
        $n = $cands[$i]
        $m = [regex]::Match($n.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
        if (-not $m.Success) { continue }
        $w = [int]$m.Groups[3].Value - [int]$m.Groups[1].Value
        $h = [int]$m.Groups[4].Value - [int]$m.Groups[2].Value
        if ($w -lt 20 -or $h -lt 20) { continue }
        return @{ cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2); cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2) }
    }
    return $null
}
function Tap($x, $text, [switch]$Exact) {
    $b = Btn $x $text -Exact:$Exact
    if (-not $b) { Say ('MISS ' + $text); return $false }
    A @('shell', 'input', 'tap', $b.cx, $b.cy) | Out-Null
    Say ('tap ' + $text + ' @(' + $b.cx + ',' + $b.cy + ')')
    return $true
}

Say '=== C-03 v3 ==='
A @('reverse', 'tcp:8899', 'tcp:8899') | Out-Null
A @('shell', 'am', 'force-stop', 'cn.easyssh.app') | Out-Null
A @('shell', 'am', 'start', '-n', 'cn.easyssh.app/.MainActivity') | Out-Null
Start-Sleep -Seconds 4
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 700
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 500
$x = Dump 'home'
Say ('home: ' + (Texts $x).Substring(0, [Math]::Min(120, (Texts $x).Length)))
if (-not (Tap $x '我的' -Exact)) { Say 'ABORT: no Me tab'; exit 1 }
Start-Sleep -Milliseconds 1000
$m = Dump 'me'
if ((Texts $m) -notmatch '备份与同步') { Say 'WARN: Me page not confirmed' }
if (-not (Tap $m '备份与同步')) { Say 'ABORT: no webdav entry'; exit 1 }
Start-Sleep -Milliseconds 1300
$d = Dump 'dav'
if ((Texts $d) -notmatch 'WebDAV') { Say 'ABORT: not on webdav page'; exit 1 }
$eds = @()
foreach ($e in $d.SelectNodes('//node[@class="android.widget.EditText"]')) {
    $mm = [regex]::Match($e.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    if (-not $mm.Success) { continue }
    $eds += [pscustomobject]@{
        y  = [int]$mm.Groups[2].Value
        cx = [int](([int]$mm.Groups[1].Value + [int]$mm.Groups[3].Value) / 2)
        cy = [int](([int]$mm.Groups[2].Value + [int]$mm.Groups[4].Value) / 2)
        t  = $e.text
    }
}
$eds = @($eds | Sort-Object y)
Say ('inputs=' + $eds.Count)
if ($eds.Count -ge 4) {
    A @('shell', 'input', 'tap', $eds[0].cx, $eds[0].cy) | Out-Null; Start-Sleep -Milliseconds 250
    A @('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END') | Out-Null
    1..40 | ForEach-Object { A @('shell', 'input', 'keyevent', 'KEYCODE_DEL') | Out-Null }
    A @('shell', 'input', 'text', $Url) | Out-Null; Start-Sleep -Milliseconds 250
    A @('shell', 'input', 'tap', $eds[3].cx, $eds[3].cy) | Out-Null; Start-Sleep -Milliseconds 250
    A @('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END') | Out-Null
    1..40 | ForEach-Object { A @('shell', 'input', 'keyevent', 'KEYCODE_DEL') | Out-Null }
    A @('shell', 'input', 'text', $Pass) | Out-Null; Start-Sleep -Milliseconds 250
    A @('shell', 'input', 'tap', '1100', '300') | Out-Null; Start-Sleep -Milliseconds 300
    $f = Dump 'filled'
    Tap $f '保存' -Exact | Out-Null
    Start-Sleep -Milliseconds 900
}
Say ('saved: ' + (Texts (Dump 'saved')))
Say 'READY_FOR_PULLS'
