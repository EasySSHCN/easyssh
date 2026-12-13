param([string]$HostName = 'c03', [string]$HostAddr = '127.0.0.1', [string]$Port = '2222', [string]$User = 'test',
      [string]$DavUrl = 'http://127.0.0.1:8899', [string]$Pass = 'test1234')
$Root = Split-Path -Parent $PSScriptRoot
$hdc = 'C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function HCmd([string]$cmd) { & $hdc shell $cmd 2>&1 | Out-Null }
function Pull($tag) {
    & $hdc shell "uitest dumpLayout -p /data/local/tmp/$tag.json" 2>&1 | Out-Null
    $p = Join-Path $DumpDir ('hb-' + $tag + '.json')
    & $hdc file recv "/data/local/tmp/$tag.json" $p 2>&1 | Out-Null
    if (Test-Path $p) { return (Get-Content $p -Raw -Encoding UTF8) }
    return ''
}
function Inputs($json) {
    $r = @()
    if (-not $json) { return @() }
    $ms = [regex]::Matches($json, '"bounds":"\[(\d+),(\d+)\]\[(\d+),(\d+)\]"[^}]*?"type":"(TextInput|TextArea|Search)"')
    foreach ($m in $ms) {
        $r += [pscustomobject]@{ y = [int]$m.Groups[2].Value; cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2); cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2) }
    }
    return @($r | Sort-Object y)
}
function TapText($json, $text) {
    $m = [regex]::Match($json, '"bounds":"\[(\d+),(\d+)\]\[(\d+),(\d+)\]"[^}]*?"text":"' + [regex]::Escape($text) + '"')
    if (-not $m.Success) { $m = [regex]::Match($json, '"bounds":"\[(\d+),(\d+)\]\[(\d+),(\d+)\]"[^}]*?"text":"[^"]*' + [regex]::Escape($text) + '[^"]*"') }
    if (-not $m.Success) { Say ('MISS ' + $text); return $false }
    $cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
    $cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
    HCmd "uitest uiInput click $cx $cy"
    Say ('tap ' + $text + " @($cx,$cy)")
    return $true
}
function Texts($json) {
    if (-not $json) { return '' }
    return (([regex]::Matches($json, '"text":"([^"]{1,30})"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique) -join '|')
}

Say '=== C-03 harmony segment start ==='
& $hdc shell "hilog -r" 2>&1 | Out-Null
& $hdc rport tcp:8899 tcp:8899 2>&1 | Out-Null
& $hdc shell "aa force-stop cn.easyssh.app" 2>&1 | Out-Null
& $hdc shell "aa start -a EntryAbility -b cn.easyssh.app" 2>&1 | Out-Null
Start-Sleep -Seconds 5
# create host via plus
HCmd "uitest uiInput click 1163 202"
Start-Sleep -Seconds 2
$f = Pull 'form'
Say ('form inputs=' + (Inputs $f).Count + ' | ' + (Texts $f))
$inp = Inputs $f
if ($inp.Count -ge 4) {
    $vals = @($HostName, $HostAddr, $Port, $User)
    for ($i = 0; $i -lt 4; $i++) {
        $fld = $inp[$i]
        HCmd "uitest uiInput inputText $($fld.cx) $($fld.cy) '$($vals[$i])'"
        Start-Sleep -Milliseconds 400
        Say ('filled #' + ($i + 1) + ' = ' + $vals[$i])
        $f = Pull ('form' + $i)
        $inp = Inputs $f
        if ($inp.Count -lt 4) { break }
    }
    $f = Pull 'before-save'
    Say ('fields now: ' + (Texts $f))
    TapText $f '保存' | Out-Null
    Start-Sleep -Seconds 1
    $l = Pull 'list'
    Say ('list: ' + (Texts $l))
    Say ('HOST_IN_LIST=' + ($l -match [regex]::Escape($HostName)))
} else { Say 'ABORT: host form inputs < 4' }

# WebDAV push
HCmd "uitest uiInput click 1100 2410"   # Me tab (right-most)
Start-Sleep -Milliseconds 900
$me = Pull 'me'
Say ('me: ' + (Texts $me))
TapText $me '备份与同步' | Out-Null
Start-Sleep -Seconds 1
$d = Pull 'dav'
Say ('dav inputs=' + (Inputs $d).Count + ' | ' + (Texts $d))
$di = Inputs $d
if ($di.Count -ge 4) {
    HCmd "uitest uiInput inputText $($di[0].cx) $($di[0].cy) '$DavUrl'"
    Start-Sleep -Milliseconds 300
    HCmd "uitest uiInput inputText $($di[3].cx) $($di[3].cy) '$Pass'"
    Start-Sleep -Milliseconds 300
    $d = Pull 'dav-filled'
    TapText $d '保存' | Out-Null
    Start-Sleep -Milliseconds 900
    $d = Pull 'dav-saved'
    TapText $d '推送' | Out-Null
    Start-Sleep -Seconds 5
    $d = Pull 'dav-pushed'
    Say ('push result: ' + (Texts $d))
    # 覆盖确认（若出现）
    if ((Texts $d) -match '覆盖|确认') { TapText $d '确认' | Out-Null; Start-Sleep -Seconds 4; $d = Pull 'dav-pushed2'; Say ('push result2: ' + (Texts $d)) }
}
Say '=== harmony segment end ==='
