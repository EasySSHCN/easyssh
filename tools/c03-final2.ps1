param([string]$Serial = 'PQY0221128016894', [string]$Url = 'http://127.0.0.1:8899', [string]$Pass = 'test1234')
$Root = Split-Path -Parent $PSScriptRoot
$Adb = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $Adb)) { $Adb = 'adb' }
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function A([string[]]$a) { & $Adb -s $Serial @a }
function Pull($tag) {
    A @('shell', 'uiautomator', 'dump', '/sdcard/_g.xml') | Out-Null
    $p = Join-Path $DumpDir ('cg-' + $tag + '.xml')
    A @('pull', '/sdcard/_g.xml', $p) | Out-Null
    if (Test-Path $p) { try { return [xml](Get-Content $p -Raw -Encoding UTF8) } catch { return $null } }
    return $null
}
function Texts($x) { if (-not $x) { return '' }; return (($x.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text }) -join '|') }
function TapNode($x, $text, $exact = $true) {
    if (-not $x) { return $false }
    $sel = if ($exact) { "//node[@text='$text']" } else { "//node[contains(@text,'$text')]" }
    $cands = @($x.SelectNodes($sel) | Where-Object {
        $mm = [regex]::Match($_.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
        $mm.Success -and (([int]$mm.Groups[3].Value - [int]$mm.Groups[1].Value) -gt 20) -and (([int]$mm.Groups[4].Value - [int]$mm.Groups[2].Value) -gt 20)
    })
    if ($cands.Count -eq 0) { Say ('MISS ' + $text); return $false }
    $n = $cands[$cands.Count - 1]
    $m = [regex]::Match($n.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    if (-not $m.Success) { return $false }
    $cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
    $cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
    A @('shell', 'input', 'tap', $cx, $cy) | Out-Null
    Say ('tap ' + $text + " @($cx,$cy)")
    return $true
}
function SetRemote([int]$AgeSec, [string]$Name) {
    # PC 端改写云端信封：把 c03 会话的 updatedAt 设为 now-AgeSec、改名为 $Name
    $py = @"
import json, subprocess, sys, time
subprocess.run([sys.executable,'tools/esshbak-tool.py','open','tools/davroot/easyssh-backup.esshbak','$Pass','docs/it-v535b/_rt.json'],check=True)
j=json.load(open('docs/it-v535b/_rt.json',encoding='utf-8'))
now=int(time.time())
for s in j['data']['config']['sessions']:
    s['name']='$Name'
    s['updatedAt']=now-$AgeSec
j['createdAt']=now; j['device']='PC-Test'
json.dump(j,open('docs/it-v535b/_rt.json','w',encoding='utf-8'),ensure_ascii=False)
subprocess.run([sys.executable,'tools/esshbak-tool.py','seal','docs/it-v535b/_rt.json','$Pass','docs/it-v535b/_rt.esshbak'],check=True)
print('remote updatedAt=%d name=%s age=%ds' % (now-$AgeSec, '$Name', $AgeSec))
"@
    $tmp = Join-Path $Root 'tools\_setremote.py'
    [System.IO.File]::WriteAllText($tmp, $py, (New-Object System.Text.UTF8Encoding($false)))
    & python $tmp 2>&1 | ForEach-Object { Say ('  remote: ' + $_) }
    & curl.exe -s -o NUL -w "PUT -> %{http_code}`n" -X PUT --data-binary "@docs/it-v535b/_rt.esshbak" --noproxy '*' "http://127.0.0.1:8899/easyssh-backup.esshbak" 2>&1 | ForEach-Object { Say ('  ' + $_) }
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
}
function DoPull($tag) {
    $d = Pull ($tag + '-before')
    if (-not (TapNode $d '从云拉取' $false)) { return 'NO_BUTTON' }
    Start-Sleep -Milliseconds 1400
    $c = Pull ($tag + '-confirm')
    if ((Texts $c) -match '确认继续') { TapNode $c '确认' | Out-Null; Start-Sleep -Seconds 4 }
    $r = Pull ($tag + '-result')
    return (Texts $r)
}

Say '=== C-03 v2: 三轮拉取构造冲突（无需改设备本地）==='
A @('reverse', 'tcp:8899', 'tcp:8899') | Out-Null
A @('shell', 'am', 'force-stop', 'cn.easyssh.app') | Out-Null
A @('shell', 'am', 'start', '-n', 'cn.easyssh.app/.MainActivity') | Out-Null
Start-Sleep -Seconds 4
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 700
A @('shell', 'input', 'tap', '828', '2220') | Out-Null; Start-Sleep -Milliseconds 400
$x = Pull 'start'
TapNode $x '我的' $false | Out-Null
Start-Sleep -Milliseconds 900
$x = Pull 'me'
TapNode $x '备份与同步' $false | Out-Null
Start-Sleep -Milliseconds 1200
$d = Pull 'dav'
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

Say '--- pull A（导入 c03-remote，本地 mtime=远端值）---'
Say ('A: ' + (DoPull 'A'))
Say '--- 远端改成更新（T=now），pull B 让本地跟随 ---'
SetRemote 0 'c03-r2'
Say ('B: ' + (DoPull 'B'))
Say '--- 远端改成更旧（T=now-30，内容不同）→ 本地更新优 → 应登记冲突 ---'
SetRemote 30 'c03-r3'
$final = DoPull 'C'
Say ('C: ' + $final)
Say ('CONFLICT_DIALOG=' + ($final -match '同步冲突'))
Say '=== done ==='
