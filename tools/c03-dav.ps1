param([string]$Serial = 'PQY0221128016894', [string]$Url = 'http://127.0.0.1:8899', [string]$Pass = 'test1234',
      [ValidateSet('navsave','pull')][string]$Action = 'pull')
$Root = Split-Path -Parent $PSScriptRoot
$Adb = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $Adb)) { $Adb = 'adb' }
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function A([string[]]$a) { & $Adb -s $Serial @a }
function Dump($tag) {
    A @('shell', 'uiautomator', 'dump', '/sdcard/_z.xml') | Out-Null
    $p = Join-Path $DumpDir ('z-' + $tag + '.xml')
    A @('pull', '/sdcard/_z.xml', $p) | Out-Null
    if (Test-Path $p) { try { return [xml](Get-Content $p -Raw -Encoding UTF8) } catch { return $null } }
    return $null
}
function Texts($x) { if (-not $x) { return '' }; return (($x.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text }) -join '|') }
function TapBox($x, $text) {
    if (-not $x) { return $false }
    $c = @($x.SelectNodes("//node[contains(@text,'$text')]"))
    for ($i = $c.Count - 1; $i -ge 0; $i--) {
        $m = [regex]::Match($c[$i].bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
        if (-not $m.Success) { continue }
        $w = [int]$m.Groups[3].Value - [int]$m.Groups[1].Value
        $h = [int]$m.Groups[4].Value - [int]$m.Groups[2].Value
        if ($w -lt 20 -or $h -lt 20) { continue }
        $cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
        $cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
        A @('shell', 'input', 'tap', $cx, $cy) | Out-Null
        Say ('tap ' + $text + ' @(' + $cx + ',' + $cy + ')')
        return $true
    }
    Say ('MISS ' + $text); return $false
}

if ($Action -eq 'navsave') {
    Say '=== navsave ==='
    A @('reverse', 'tcp:8899', 'tcp:8899') | Out-Null
    A @('shell', 'input', 'tap', '1017', '2232') | Out-Null; Start-Sleep -Milliseconds 900
    $m = Dump 'me'
    if ((Texts $m) -notmatch '备份与同步') { Say 'ABORT: not on Me page'; exit 1 }
    TapBox $m '备份与同步' | Out-Null
    Start-Sleep -Milliseconds 1300
    $d = Dump 'dav'
    if ((Texts $d) -notmatch 'WebDAV') { Say 'ABORT: not on webdav'; exit 1 }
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
    Say ('inputs=' + $eds.Count + ' texts=' + (($eds | ForEach-Object { $_.t }) -join ','))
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
        Say ('filled: ' + (($f.SelectNodes('//node[@class="android.widget.EditText"]') | ForEach-Object { $_.text }) -join ' | '))
        TapBox $f '保存' | Out-Null
        Start-Sleep -Milliseconds 900
        Say ('after save: ' + (Texts (Dump 'saved')))
    }
} else {
    Say '=== pull ==='
    $d = Dump 'pre'
    if ((Texts $d) -notmatch 'WebDAV') { Say 'ABORT: not on webdav page'; exit 1 }
    if (-not (TapBox $d '从云拉取')) { Say 'ABORT: no pull button'; exit 1 }
    Start-Sleep -Milliseconds 1500
    $c = Dump 'confirm'
    if ((Texts $c) -match '确认继续') { TapBox $c '确认' | Out-Null; Start-Sleep -Seconds 4 }
    $r = Dump 'result'
    Say ('RESULT: ' + (Texts $r))
    Say ('CONFLICT=' + ((Texts $r) -match '同步冲突'))
    $dlg = $r.SelectNodes("//node[contains(@text,'同步冲突')]")
    if ($dlg.Count -gt 0) { Say ('DIALOG_TEXT: ' + (($dlg | ForEach-Object { $_.text }) -join ' ⁞ ')) }
}
Say 'done'
