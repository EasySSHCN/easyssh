param([string]$HostName = 'c03', [string]$HostAddr = '127.0.0.1', [string]$Port = '2222', [string]$User = 'test')
$Root = Split-Path -Parent $PSScriptRoot
$Adb = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $Adb)) { $Adb = 'adb' }
$Dev = '192.168.200.161:5555'
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function A([string[]]$a) { & $Adb -s $Dev @a }
function Pull($tag) {
    A @('shell', 'uiautomator', 'dump', '/sdcard/_h.xml') | Out-Null
    $p = Join-Path $DumpDir ('host-' + $tag + '.xml')
    A @('pull', '/sdcard/_h.xml', $p) | Out-Null
    if (Test-Path $p) { try { return [xml](Get-Content $p -Raw -Encoding UTF8) } catch { return $null } }
    return $null
}
function PageText($xml) { if (-not $xml) { return '' }; return (($xml.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text }) -join '|') }
function FieldList($xml) {
    $r = @()
    if (-not $xml) { return @() }
    foreach ($e in $xml.SelectNodes('//node[@class="android.widget.EditText"]')) {
        $m = [regex]::Match($e.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
        if (-not $m.Success) { continue }
        $r += [pscustomobject]@{ y = [int]$m.Groups[2].Value; cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2); cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2); t = $e.text }
    }
    return @($r | Sort-Object y)
}
function TapNode($xml, $text) {
    if (-not $xml) { return $false }
    $n = $xml.SelectNodes("//node[@text='$text']") | Select-Object -First 1
    if (-not $n) { $n = $xml.SelectNodes("//node[contains(@text,'$text')]") | Select-Object -First 1 }
    if (-not $n) { Say ('MISS ' + $text); return $false }
    $m = [regex]::Match($n.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    $cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
    $cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
    A @('shell', 'input', 'tap', $cx, $cy) | Out-Null
    Say ('tap ' + $text + ' @(' + $cx + ',' + $cy + ')')
    return $true
}
function ScrollTop() {
    # 右侧留白起手，避免 Compose 把拖动当光标手势（AGENTS 滚动表单规则）
    A @('shell', 'input', 'swipe', '1120', '400', '1120', '1600', '400') | Out-Null
    Start-Sleep -Milliseconds 350
    A @('shell', 'input', 'swipe', '1120', '400', '1120', '1600', '400') | Out-Null
    Start-Sleep -Milliseconds 350
}
function FillByIndex($idx, $value, $label) {
    for ($try = 1; $try -le 3; $try++) {
        ScrollTop
        $x = Pull ('fill-' + $label + '-' + $try)
        $list = FieldList $x
        if ($list.Count -lt $idx) { Say ('ABORT ' + $label + ': fields=' + $list.Count); return $false }
        $f = $list[$idx - 1]
        A @('shell', 'input', 'tap', $f.cx, $f.cy) | Out-Null; Start-Sleep -Milliseconds 400
        A @('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END') | Out-Null
        1..15 | ForEach-Object { A @('shell', 'input', 'keyevent', 'KEYCODE_DEL') | Out-Null }
        A @('shell', 'input', 'text', $value) | Out-Null; Start-Sleep -Milliseconds 300
        A @('shell', 'input', 'keyevent', 'KEYCODE_BACK') | Out-Null; Start-Sleep -Milliseconds 600
        $x2 = Pull ('verify-' + $label + '-' + $try)
        $list2 = FieldList $x2
        $got = ''
        if ($list2.Count -ge $idx) { $got = $list2[$idx - 1].t }
        Say ('[' + $label + '] try' + $try + ' want=' + $value + ' got=' + $got)
        if ($got -eq $value) { return $true }
    }
    return $false
}

Say '=== host create v2 start ==='
A @('shell', 'am', 'force-stop', 'cn.easyssh.app') | Out-Null
A @('shell', 'am', 'start', '-n', 'cn.easyssh.app/.MainActivity') | Out-Null
Start-Sleep -Seconds 4
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 600
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 400
# host tab
A @('shell', 'input', 'tap', '135', '2232') | Out-Null; Start-Sleep -Milliseconds 900
$l = Pull 'list'
Say ('list page ok=' + ((PageText $l) -match '全部'))
A @('shell', 'input', 'tap', '1068', '216') | Out-Null; Start-Sleep -Seconds 2
$f0 = Pull 'form'
$pt = PageText $f0
Say ('form ok=' + ($pt -match '主机地址'))
if ($pt -notmatch '主机地址') { Say 'ABORT: not on host edit page'; exit 1 }
FillByIndex 1 $HostName 'name' | Out-Null
FillByIndex 2 $HostAddr 'host' | Out-Null
FillByIndex 3 $Port 'port' | Out-Null
FillByIndex 4 $User 'user' | Out-Null
$x = Pull 'before-save'
Say ('fields now: ' + ((FieldList $x | ForEach-Object { $_.t }) -join ','))
TapNode $x '保存' | Out-Null
Start-Sleep -Milliseconds 1200
$after = Pull 'after-save'
Say ('after save: ' + (PageText $after))
Say 'done'
