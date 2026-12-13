param([string]$Serial = 'PQY0221128016894', [string]$Url = 'http://127.0.0.1:8899', [string]$Pass = 'test1234')
$Root = Split-Path -Parent $PSScriptRoot
$Adb = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $Adb)) { $Adb = 'adb' }
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function A([string[]]$a) { & $Adb -s $Serial @a }
function Pull($tag) {
    A @('shell', 'uiautomator', 'dump', '/sdcard/_f.xml') | Out-Null
    $p = Join-Path $DumpDir ('cf-' + $tag + '.xml')
    A @('pull', '/sdcard/_f.xml', $p) | Out-Null
    if (Test-Path $p) { try { return [xml](Get-Content $p -Raw -Encoding UTF8) } catch { return $null } }
    return $null
}
function Texts($x) { if (-not $x) { return '' }; return (($x.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text }) -join '|') }
function TapNode($x, $text, $exact = $true) {
    if (-not $x) { return $false }
    $sel = if ($exact) { "//node[@text='$text']" } else { "//node[contains(@text,'$text')]" }
    $n = $x.SelectNodes($sel) | Select-Object -Last 1
    if (-not $n) { Say ('MISS ' + $text); return $false }
    $m = [regex]::Match($n.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    if (-not $m.Success) { return $false }
    $cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
    $cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
    A @('shell', 'input', 'tap', $cx, $cy) | Out-Null
    Say ('tap ' + $text + " @($cx,$cy)")
    return $true
}
function TapBottomTab($x, $name) {
    # 只在底部 Tab 区域（y>=2200 且 clickable）里找，避免命中主机卡片
    $cands = $x.SelectNodes('//node[@clickable="true"]')
    $best = $null; $bestScore = -1
    foreach ($c in $cands) {
        $m = [regex]::Match($c.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
        if (-not $m.Success) { continue }
        $y1 = [int]$m.Groups[2].Value
        if ($y1 -lt 2200) { continue }
        $cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
        $cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
        # 依据目标 Tab 的大致 x 位置打分（主机≈135 / 传输≈430 / 工具≈720 / 我的≈1017）
        $target = switch ($name) { '主机' { 135 } '传输' { 430 } '工具' { 720 } '我的' { 1017 } default { 0 } }
        $score = 1000 - [math]::Abs($cx - $target)
        if ($score -gt $bestScore) { $bestScore = $score; $best = @{ cx = $cx; cy = $cy } }
    }
    if (-not $best) { Say ('MISS bottom tab ' + $name); return $false }
    A @('shell', 'input', 'tap', $best.cx, $best.cy) | Out-Null
    Say ('tap bottom tab ' + $name + ' @(' + $best.cx + ',' + $best.cy + ')')
    return $true
}

Say '=== C-03 final: conflict dialog ==='
A @('reverse', 'tcp:8899', 'tcp:8899') | Out-Null
A @('shell', 'am', 'force-stop', 'cn.easyssh.app') | Out-Null
A @('shell', 'am', 'start', '-n', 'cn.easyssh.app/.MainActivity') | Out-Null
Start-Sleep -Seconds 4
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 700
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 400

$x = Pull 'list0'
Say ('start page: ' + (Texts $x))
TapBottomTab $x '我的' | Out-Null
Start-Sleep -Milliseconds 900
$x = Pull 'me'
if ((Texts $x) -notmatch '备份与同步') { Say 'WARN: 我的 page not detected' }
TapNode $x '备份与同步' $false | Out-Null
Start-Sleep -Milliseconds 1200
$d = Pull 'dav'
Say ('dav: ' + (Texts $d))
$eds = @()
foreach ($e in $d.SelectNodes('//node[@class="android.widget.EditText"]')) {
    $m = [regex]::Match($e.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    $eds += [pscustomobject]@{ y = [int]$m.Groups[2].Value; cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2); cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2); t = $e.text }
}
$eds = @($eds | Sort-Object y)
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
    $d = Pull 'dav-filled'
    TapNode $d '保存' | Out-Null
    Start-Sleep -Milliseconds 900
}
# pull #1 (import remote)
$d = Pull 'before-pull1'
TapNode $d '从云拉取' $false | Out-Null
Start-Sleep -Milliseconds 1500
$c = Pull 'confirm1'
if ((Texts $c) -match '确认') { TapNode $c '确认' | Out-Null; Start-Sleep -Seconds 4 }
$r1 = Pull 'after-pull1'
Say ('pull1 result: ' + (Texts $r1))
# go to hosts and rename local
A @('shell', 'input', 'keyevent', 'KEYCODE_BACK') | Out-Null
Start-Sleep -Milliseconds 700
TapBottomTab $r1 '主机' | Out-Null
Start-Sleep -Milliseconds 900
$l = Pull 'list1'
Say ('list: ' + (Texts $l))
$card = $l.SelectNodes("//node[contains(@text,'c03')]") | Select-Object -First 1
if ($card) {
    $m = [regex]::Match($card.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    $cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
    $cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
    A @('shell', 'input', 'swipe', $cx, $cy, $cx, $cy, '900') | Out-Null; Start-Sleep -Milliseconds 800
    $menu = Pull 'menu'
    TapNode $menu '编辑' | Out-Null
    Start-Sleep -Seconds 1.5
    $ed = Pull 'edit'
    $first = $ed.SelectNodes('//node[@class="android.widget.EditText"]') | Select-Object -First 1
    if ($first) {
        $mm = [regex]::Match($first.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
        A @('shell', 'input', 'tap', [int](([int]$mm.Groups[1].Value + [int]$mm.Groups[3].Value) / 2), [int](([int]$mm.Groups[2].Value + [int]$mm.Groups[4].Value) / 2)) | Out-Null
        Start-Sleep -Milliseconds 400
        A @('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END') | Out-Null
        1..20 | ForEach-Object { A @('shell', 'input', 'keyevent', 'KEYCODE_DEL') | Out-Null }
        A @('shell', 'input', 'text', 'c03-local') | Out-Null; Start-Sleep -Milliseconds 400
        A @('shell', 'input', 'keyevent', 'KEYCODE_BACK') | Out-Null; Start-Sleep -Milliseconds 500
        $ed = Pull 'edited'
        TapNode $ed '保存' | Out-Null
        Start-Sleep -Milliseconds 900
        Say ('renamed: ' + ((Texts (Pull 'after-rename'))))
    }
}
# pull #2 (conflict expected)
$me2 = Pull 'me2'
if ((Texts $me2) -notmatch '备份与同步') { TapBottomTab $me2 '我的' | Out-Null; Start-Sleep -Milliseconds 900; $me2 = Pull 'me2b' }
TapNode $me2 '备份与同步' $false | Out-Null
Start-Sleep -Milliseconds 1200
$d2 = Pull 'dav2'
TapNode $d2 '从云拉取' $false | Out-Null
Start-Sleep -Milliseconds 1500
$c2 = Pull 'confirm2'
Say ('confirm2: ' + (Texts $c2))
if ((Texts $c2) -match '确认') { TapNode $c2 '确认' | Out-Null; Start-Sleep -Seconds 4 }
$res = Pull 'result'
Say ('RESULT: ' + (Texts $res))
Say ('CONFLICT_DIALOG=' + ((Texts $res) -match '同步冲突'))
Say '=== done ==='
