param([string]$Url = 'http://127.0.0.1:8899', [string]$Pass = 'test1234')
$Root = Split-Path -Parent $PSScriptRoot
$hdc = 'C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$DumpDir = Join-Path $Root 'docs\it-v535b'
function Say($m) { Write-Output ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m) }
function HC([string]$c) { & $hdc shell $c 2>&1 | Out-Null }
function Dump($tag) {
    HC "uitest dumpLayout -p /data/local/tmp/p1.json"
    $p = Join-Path $DumpDir ('p1-' + $tag + '.json')
    & $hdc file recv /data/local/tmp/p1.json $p 2>&1 | Out-Null
    if (Test-Path $p) { return (Get-Content $p -Raw -Encoding UTF8) }
    return ''
}
function Txt($j) { if (-not $j) { return '' }; return (([regex]::Matches($j, '"text":"([^"]{1,40})"') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique) -join '|') }
function ClickText($j, $t) {
    $m = [regex]::Match($j, '"bounds":"\[(\d+),(\d+)\]\[(\d+),(\d+)\]"[^}]*?"text":"' + [regex]::Escape($t) + '"')
    if (-not $m.Success) { $m = [regex]::Match($j, '"bounds":"\[(\d+),(\d+)\]\[(\d+),(\d+)\]"[^}]*?"text":"[^"]*' + [regex]::Escape($t) + '[^"]*"') }
    if (-not $m.Success) { Say ('MISS ' + $t); return $false }
    $cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
    $cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
    HC "uitest uiInput click $cx $cy"
    Say ('click ' + $t + " @($cx,$cy)")
    return $true
}
function Inputs($j) {
    $r = @()
    foreach ($m in [regex]::Matches($j, '"bounds":"\[(\d+),(\d+)\]\[(\d+),(\d+)\]"[^}]*?"type":"(TextInput|TextArea)"')) {
        $r += [pscustomobject]@{ y = [int]$m.Groups[2].Value; cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2); cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2) }
    }
    return @($r | Sort-Object y)
}

Say '=== P1 regression (harmony) ==='
& $hdc install -r (Join-Path $Root 'harmony\entry\build\default\outputs\default\entry-default-signed.hap') 2>&1 | Select-Object -Last 1
& $hdc rport tcp:8899 tcp:8899 2>&1 | Out-Null
HC "aa force-stop cn.easyssh.app"
HC "aa start -a EntryAbility -b cn.easyssh.app"
Start-Sleep -Seconds 5
$j = Dump 'launch'
Say ('launch: ' + (Txt $j))

# 我的 Tab
ClickText $j '我的' | Out-Null
Start-Sleep -Milliseconds 1000
$j = Dump 'me'
if ((Txt $j) -notmatch '备份与同步') { Say 'WARN: Me page not detected' }
ClickText $j '备份与同步' | Out-Null
Start-Sleep -Milliseconds 1200
$j = Dump 'dav'
Say ('dav: ' + (Txt $j))
$ins = Inputs $j
Say ('inputs=' + $ins.Count)
if ($ins.Count -ge 4) {
    HC "uitest uiInput inputText $($ins[0].cx) $($ins[0].cy) '$Url'"
    Start-Sleep -Milliseconds 400
    HC "uitest uiInput inputText $($ins[3].cx) $($ins[3].cy) '$Pass'"
    Start-Sleep -Milliseconds 400
    $j = Dump 'filled'
    Say ('filled: ' + (Txt $j))
    ClickText $j '保存' | Out-Null
    Start-Sleep -Milliseconds 1000
}

# 拉取（旧名回退判据）
$j = Dump 'before-pull'
ClickText $j '拉取' | Out-Null
Start-Sleep -Seconds 5
$j = Dump 'after-pull'
Say ('PULL_RESULT: ' + (Txt $j))
Say ('PULL_OK=' + ((Txt $j) -match '已合并|已拉取|合并'))
Write-Output '=== wsgidav 近期 ==='
Get-Content (Join-Path $Root 'docs\it-v535b\w10.log') -ErrorAction SilentlyContinue | Select-Object -Last 8

# 推送（新名判据）
$j = Dump 'before-push'
ClickText $j '推送' | Out-Null
Start-Sleep -Seconds 2
$j = Dump 'push-confirm'
if ((Txt $j) -match '覆盖|确认') { Say ('CONFIRM_DIALOG: ' + (Txt $j)); ClickText $j '确认' | Out-Null; Start-Sleep -Seconds 4 }
$j = Dump 'after-push'
Say ('PUSH_RESULT: ' + (Txt $j))
Write-Output '=== wsgidav 推送后 ==='
Get-Content (Join-Path $Root 'docs\it-v535b\w10.log') -ErrorAction SilentlyContinue | Select-Object -Last 6
Get-ChildItem (Join-Path $Root 'tools\davroot\*') | Select-Object Name,Length,LastWriteTime | Format-Table -AutoSize | Out-String
Say '=== done ==='
