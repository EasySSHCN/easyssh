param([int]$OffsetY = -180)
$Root = Split-Path -Parent $PSScriptRoot
$hdc = 'C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function Pull($tag) {
    & $hdc shell "uitest dumpLayout -p /data/local/tmp/$tag.json" 2>&1 | Out-Null
    $p = Join-Path $DumpDir ($tag + '.json')
    & $hdc file recv "/data/local/tmp/$tag.json" $p 2>&1 | Out-Null
    if (Test-Path $p) { return (Get-Content $p -Raw -Encoding UTF8) } else { return '' }
}
function Center($json, $text) {
    $m = [regex]::Match($json, '"bounds":"\[(\d+),(\d+)\]\[(\d+),(\d+)\]"[^}]*?"text":"' + [regex]::Escape($text) + '"')
    if (-not $m.Success) { return $null }
    return @{ cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2); cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2) }
}
function Texts($json) { return ((('"' + 'text":"([^"]{1,30})"') | ForEach-Object { [regex]::Matches($json, $_) } | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique) -join ' | ') }

# 1) open dialog reliably
$json = ''
for ($i = 1; $i -le 5; $i++) {
    & $hdc shell "uitest uiInput click 1023 201" 2>&1 | Out-Null
    Start-Sleep -Milliseconds 1300
    $json = Pull ('run-' + $i)
    if ($json -match 'clipboard|剪贴板|粘贴解析') { Say ('dialog open attempt=' + $i); break }
    Say ('open attempt ' + $i + ' failed')
}
if ($json -notmatch '粘贴解析') { Say 'ABORT: dialog not open'; exit 1 }

# 2) inject URI by long-pressing the title
$t = Center $json '扫码接力'
if (-not $t) { $t = @{ cx = 568; cy = 1595 } }
Say ('title center=(' + $t.cx + ',' + $t.cy + ')')
& $hdc shell "uitest uiInput longPress $($t.cx) $($t.cy)" 2>&1 | Out-Null
Start-Sleep -Milliseconds 1100
$json2 = Pull 'run-inject'
$inj = ($json2 -match 'easyssh://handoff')
Say ('INJECTED=' + $inj)
if (-not $inj) { Say 'ABORT: uri not injected'; exit 1 }

# 3) parse with Y offset
$p = Center $json2 '粘贴解析'
if (-not $p) { Say 'ABORT: parse button not in dump'; exit 1 }
$py = $p.cy + $OffsetY
Say ('parse dump y=' + $p.cy + ' -> click y=' + $py + ' offset=' + $OffsetY)
& $hdc shell "uitest uiInput click $($p.cx) $py" 2>&1 | Out-Null
Start-Sleep -Milliseconds 900
$json3 = Pull 'run-parsed'
Say ('after parse: open=' + ($json3 -match '粘贴解析') + ' parsed=' + ($json3 -match '已解析') + ' err=' + ($json3 -match '✘'))
Say ('texts: ' + (Texts $json3))

# 4) save and edit (same offset)
if ($json3 -match '粘贴解析') {
    $s = Center $json3 '保存并编辑'
    if ($s) {
        $sy = $s.cy + $OffsetY
        Say ('save dump y=' + $s.cy + ' -> click y=' + $sy)
        & $hdc shell "uitest uiInput click $($s.cx) $sy" 2>&1 | Out-Null
        Start-Sleep -Seconds 2
        $json4 = Pull 'run-saved'
        Say ('after save: ' + (Texts $json4))
        Say ('HOST_IN_LIST=' + ($json4 -match 'e6dbg'))
    } else { Say 'save button not found' }
}
Say 'done'
