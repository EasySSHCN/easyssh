# tools/ch-a-e5.ps1 - EasySSH E5 closeout: connect -> SFTP download -> notification/service/two timestamps
# English-only output on purpose (PS 5.1 + GBK console). Evidence -> docs/it-v535b/e5-final-<stamp>.log
# Usage: powershell -ExecutionPolicy Bypass -File tools\ch-a-e5.ps1 -WindowEnd 14:07

param(
    [string]$Device = '192.168.200.161:5555',
    [string]$Pkg = 'cn.easyssh.app',
    [string]$HostName = 'e5fin',
    [string]$HostAddr = '127.0.0.1',
    [string]$Port = '2222',
    [string]$User = 'test',
    [string]$Pass = 'test123',
    [string]$RemoteFile = 'big100.bin',
    [string]$WindowEnd = ''
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$Adb = 'C:\Users\ZhenAn\AppData\Local\Temp\ptools\platform-tools\adb.exe'
if (-not (Test-Path $Adb)) { $Adb = 'adb' }
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$LogDir = Join-Path $Root 'docs\it-v535b'
New-Item -ItemType Directory -Force $LogDir | Out-Null
$Log = Join-Path $LogDir ("e5-final-" + $Stamp + ".log")
$DumpDir = Join-Path $LogDir ("e5-final-" + $Stamp)
New-Item -ItemType Directory -Force $DumpDir | Out-Null

function Say([string]$m) {
    $line = ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss.fff'), $m)
    Write-Output $line
    Add-Content -LiteralPath $Log -Value $line -Encoding UTF8
}
function A([string[]]$a) { & $Adb -s $Device @a }
function AOut([string[]]$a) { (& $Adb -s $Device @a) -join "`n" }
function Dump([string]$tag) {
    $p = Join-Path $DumpDir ($tag + '.xml')
    A @('shell', 'uiautomator', 'dump', '/sdcard/_e5.xml') | Out-Null
    A @('pull', '/sdcard/_e5.xml', $p) | Out-Null
    if (-not (Test-Path $p)) { return $null }
    try { return [xml](Get-Content -LiteralPath $p -Raw -Encoding UTF8) } catch { return $null }
}
function NodeBounds($xml, [string]$text, [string]$cls = '') {
    if (-not $xml) { return $null }
    $sel = if ($cls) { "//node[@text='$text'][@class='$cls']" } else { "//node[@text='$text']" }
    $n = $xml.SelectNodes($sel) | Select-Object -First 1
    if (-not $n) { return $null }
    $m = [regex]::Match($n.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    if (-not $m.Success) { return $null }
    return @{ cx = ([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2; cy = ([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2; raw = $n.bounds }
}
function TapNode($xml, [string]$text, [string]$cls = '') {
    $b = NodeBounds $xml $text $cls
    if (-not $b) { Say ("MISS tap node: " + $text); return $false }
    A @('shell', 'input', 'tap', $b.cx, $b.cy) | Out-Null
    Say ("tap '" + $text + "' at (" + $b.cx + "," + $b.cy + ") [" + $b.raw + "]")
    return $true
}
function Foreground() { (AOut @('shell', "dumpsys window | grep mCurrentFocus")) }
function Assert-Fg([string]$why) {
    $fg = Foreground
    Say ("FG(" + $why + "): " + ($fg.Trim()))
    if ($fg -notmatch [regex]::Escape($Pkg)) { throw ("foreground mismatch at " + $why + " -> " + $fg.Trim()) }
}
function Dismiss-Perm() {
    for ($i = 1; $i -le 3; $i++) {
        if ((Foreground) -match 'permissioncontroller') {
            A @('shell', 'input', 'tap', '828', '2220') | Out-Null
            Say ("dismiss permission dialog attempt " + $i)
            Start-Sleep -Milliseconds 800
        } else { break }
    }
}
function ScrollForm() {
    A @('shell', 'input', 'tap', '1100', '300') | Out-Null
    Start-Sleep -Milliseconds 400
    A @('shell', 'input', 'swipe', '1120', '900', '1120', '300', '400') | Out-Null
    Start-Sleep -Milliseconds 500
    A @('shell', 'input', 'swipe', '1120', '900', '1120', '300', '400') | Out-Null
    Start-Sleep -Milliseconds 500
    Say 'scroll-form (right margin 1120 y900->300 x2)'
}
function SetFieldByLabel([string]$label, [string]$value, [string]$tag) {
    $x = Dump $tag
    if (-not $x) { Say ("dump failed: " + $tag); return $false }
    $lb = NodeBounds $x $label
    if (-not $lb) { Say ("label not found: " + $label); return $false }
    $eds = $x.SelectNodes('//node[@class="android.widget.EditText"]')
    $best = $null; $bestDy = 1e9
    foreach ($e in $eds) {
        $m = [regex]::Match($e.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
        if (-not $m.Success) { continue }
        $ey = ([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2
        $dy = [math]::Abs($ey - $lb.cy)
        if ($dy -lt $bestDy) { $bestDy = $dy; $best = @{ cx = ([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2; cy = $ey } }
    }
    if (-not $best) { Say ("no EditText near " + $label); return $false }
    A @('shell', 'input', 'tap', $best.cx, $best.cy) | Out-Null
    Start-Sleep -Milliseconds 300
    A @('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END') | Out-Null
    1..40 | ForEach-Object { A @('shell', 'input', 'keyevent', 'KEYCODE_DEL') | Out-Null }
    A @('shell', 'input', 'text', $value) | Out-Null
    Start-Sleep -Milliseconds 300
    Say ("set '" + $label + "' = " + $value + " at (" + $best.cx + "," + $best.cy + ")")
    return $true
}
function PasswordDotCount() {
    $x = Dump 'pwd-check'
    if (-not $x) { return -1 }
    $n = $x.SelectNodes('//node[@password="true"]') | Select-Object -First 1
    if (-not $n) { return -1 }
    return $n.text.Length
}

function EnsureReverse() {
    $lst = AOut @('reverse', '--list')
    if ($lst -notmatch 'tcp:2222') {
        A @('reverse', 'tcp:2222', 'tcp:2222') | Out-Null
        Start-Sleep -Milliseconds 400
        Say ('reverse re-established: ' + (AOut @('reverse', '--list')))
    }
    return ($lst -match 'tcp:2222') -or ((AOut @('reverse', '--list')) -match 'tcp:2222')
}
function Poll-Notification([int]$seconds = 12, [int]$intervalMs = 300) {
    # returns @{ found=$bool; rec=$string; at=[datetime]; samples=$n }
    $end = (Get-Date).AddSeconds($seconds)
    $n = 0
    while ((Get-Date) -lt $end) {
        $n++
        $out = AOut @('shell', 'dumpsys', 'notification', '--noredact')
        if ($null -eq $out) { Start-Sleep -Milliseconds $intervalMs; continue }
        $hit = (($out -split "`n") | Where-Object { $_ -match [regex]::Escape($Pkg) } | Select-Object -First 1)
        if ($hit) { return @{ found = $true; rec = $hit.Trim(); at = (Get-Date); samples = $n } }
        Start-Sleep -Milliseconds $intervalMs
    }
    return @{ found = $false; rec = 'UNKNOWN(empty-or-no-entries)'; at = (Get-Date); samples = $n }
}
function Poll-Service([int]$seconds = 12, [int]$intervalMs = 400) {
    $end = (Get-Date).AddSeconds($seconds)
    $n = 0
    while ((Get-Date) -lt $end) {
        $n++
        $out = AOut @('shell', 'dumpsys', 'activity', 'services', $Pkg)
        if ($out -and ($out -match 'TransferService')) { return @{ found = $true; at = (Get-Date); samples = $n } }
        Start-Sleep -Milliseconds $intervalMs
    }
    return @{ found = $false; at = (Get-Date); samples = $n }
}
function Wait-NotificationGone([int]$seconds = 30, [int]$intervalMs = 200) {
    $end = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $end) {
        $out = AOut @('shell', 'dumpsys', 'notification', '--noredact')
        if ($out -and -not (($out -split "`n") | Where-Object { $_ -match [regex]::Escape($Pkg) })) { return (Get-Date) }
        Start-Sleep -Milliseconds $intervalMs
    }
    return $null
}

# ---------------- run ----------------
Say ("=== E5 closeout start (windowEnd=" + $WindowEnd + ") ===")
Say ("device=" + $Device + " pkg=" + $Pkg)

Start-Process -FilePath 'python' -ArgumentList 'tools\dev-ssh-server-any.py','2222' -WorkingDirectory $Root -WindowStyle Hidden
A @('reverse', 'tcp:2222', 'tcp:2222') | Out-Null
Say ('reverse: ' + (AOut @('reverse', '--list')))

A @('shell', 'am', 'force-stop', $Pkg) | Out-Null
A @('logcat', '-c') | Out-Null
A @('shell', 'am', 'start', '-n', ($Pkg + '/.MainActivity')) | Out-Null
Start-Sleep -Seconds 4
Dismiss-Perm
Assert-Fg 'after-launch'

# 主机 tab
A @('shell', 'input', 'tap', '144', '2350') | Out-Null
Start-Sleep -Milliseconds 900
$x = Dump 'list'
Say ('list page: ' + ((($x.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text } | Select-Object -First 8) -join ' | ')))

# 若已有同名卡，长按删除（保证用新 secret 重建）
if ($x -and ($x.SelectNodes("//node[@text='$HostName']")).Count -gt 0) {
    $b = NodeBounds $x $HostName
    A @('shell', 'input', 'swipe', $b.cx, $b.cy, $b.cx, $b.cy, '800') | Out-Null
    Start-Sleep -Milliseconds 800
    $mx = Dump 'menu'
    if (TapNode $mx '删除') {
        Start-Sleep -Milliseconds 800
        $cx = Dump 'confirm'
        # confirm dialog: tap right-most 删除/确定
        $cand = $cx.SelectNodes("//node[@text='删除' or @text='确定']")
        if ($cand.Count -gt 0) { $last = $cand[$cand.Count - 1]; $m = [regex]::Match($last.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]'); A @('shell','input','tap', (([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2), (([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)) | Out-Null }
        Start-Sleep -Milliseconds 900
        Say 'old host card deleted'
    }
}

# 新建
A @('shell', 'input', 'tap', '1068', '216') | Out-Null
Start-Sleep -Seconds 2
Assert-Fg 'new-form'
SetFieldByLabel '名称' $HostName 'f-name' | Out-Null
SetFieldByLabel '主机地址' $HostAddr 'f-host' | Out-Null
SetFieldByLabel '端口' $Port 'f-port' | Out-Null
SetFieldByLabel '用户名' $User 'f-user' | Out-Null

# 口令：滚到认证区，逐字符输入并回读掩码位数
$pwdOk = $false
for ($try = 1; $try -le 3 -and -not $pwdOk; $try++) {
    ScrollForm
    $x = Dump ('auth-' + $try)
    $pw = $x.SelectNodes('//node[@password="true"]') | Select-Object -First 1
    if (-not $pw) { Say ('password field not visible (try ' + $try + ')'); continue }
    $m = [regex]::Match($pw.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    $cx = ([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2
    $cy = ([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2
    A @('shell', 'input', 'tap', $cx, $cy) | Out-Null
    Start-Sleep -Milliseconds 300
    A @('shell', 'input', 'keyevent', 'KEYCODE_MOVE_END') | Out-Null
    1..20 | ForEach-Object { A @('shell', 'input', 'keyevent', 'KEYCODE_DEL') | Out-Null }
    foreach ($ch in $Pass.ToCharArray()) { A @('shell', 'input', 'text', [string]$ch) | Out-Null; Start-Sleep -Milliseconds 60 }
    Start-Sleep -Milliseconds 400
    $dots = PasswordDotCount
    Say ('password dots = ' + $dots + ' (expect ' + $Pass.Length + ') try=' + $try)
    if ($dots -eq $Pass.Length) { $pwdOk = $true }
}
if (-not $pwdOk) { Say 'PASSWORD-NOT-SET -> keep UNVERIFIED'; }

# 保存并连接
$x = Dump 'before-save'
if (TapNode $x '保存并连接') {
    Start-Sleep -Seconds 6
} else {
    Say 'save button missing'
}
$lc = AOut @('logcat', '-d')
$lc | Set-Content -LiteralPath (Join-Path $DumpDir 'logcat-connect.txt') -Encoding UTF8
($lc -split "`n" | Select-String -Pattern 'connectPipeline|established|sftp' | Select-Object -Last 8) | ForEach-Object { Say ('LOG ' + $_.Line.Trim()) }
$established = (($lc -split "`n") | Select-String -Pattern 'established').Count -gt 0
Say ('ESTABLISHED=' + $established)

if ($established) {
    # 传输 tab -> 下载 big100.bin
    EnsureReverse | Out-Null
    A @('shell', 'input', 'tap', '432', '2350') | Out-Null
    Start-Sleep -Seconds 2
    $t = Dump 'transfer'
    Say ('transfer page: ' + ((($t.SelectNodes('//node[@text!=""]') | ForEach-Object { $_.text } | Select-Object -First 12) -join ' | ')))

    # 尝试进入该主机的 SFTP / 文件列表
    $opened = $false
    foreach ($label in @($HostName, 'SFTP', '文件', '浏览')) {
        if ($t -and (TapNode $t $label)) { Start-Sleep -Seconds 2; $t = Dump ('transfer-' + $label); $opened = $true; break }
    }
    if (-not $opened) { Say 'SFTP entry not found in transfer page' }

    # 找远端文件 big100.bin 并点下载
    $fileName = [System.IO.Path]::GetFileName($RemoteFile)
    $dl = $false
    for ($i = 1; $i -le 3 -and -not $dl; $i++) {
        if (-not $t) { $t = Dump ('sftp-' + $i) }
        if ($t -and $t.OuterXml -match [regex]::Escape($fileName)) {
            Say ('remote file visible: ' + $fileName)
            $nodeFile = $t.SelectNodes("//node[contains(@text,'" + $fileName + "')]") | Select-Object -First 1
            $m = [regex]::Match($nodeFile.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
            $fx = ([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2
            $fy = ([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2
            A @('shell', 'input', 'tap', $fx, $fy) | Out-Null
            Start-Sleep -Milliseconds 800
            $t = Dump ('sftp-sel-' + $i)
            foreach ($btn in @('下载', 'Download', '拉取', '传输')) { if ($t -and (TapNode $t $btn)) { $dl = $true; break } }
            if (-not $dl) {
                # 长按文件行弹菜单再找下载
                A @('shell', 'input', 'swipe', $fx, $fy, $fx, $fy, '800') | Out-Null
                Start-Sleep -Milliseconds 800
                $t = Dump ('sftp-menu-' + $i)
                foreach ($btn in @('下载', 'Download')) { if ($t -and (TapNode $t $btn)) { $dl = $true; break } }
            }
        } else {
            A @('shell', 'input', 'swipe', '600', '1600', '600', '900', '400') | Out-Null
            Start-Sleep -Milliseconds 600
            $t = Dump ('sftp-scroll-' + $i)
        }
    }
    Say ('DOWNLOAD-TRIGGERED=' + $dl)

    if ($dl) {
        $svc = Poll-Service 12 400
        Say ('SERVICE TransferService found=' + $svc.found + ' at ' + $svc.at.ToString('HH:mm:ss.fff') + ' samples=' + $svc.samples)
        $ntf = Poll-Notification 12 300
        Say ('NOTIF found=' + $ntf.found + ' at ' + $ntf.at.ToString('HH:mm:ss.fff') + ' samples=' + $ntf.samples)
        Say ('NOTIF rec: ' + $ntf.rec)
        $gone = Wait-NotificationGone 40 200
        if ($gone) { Say ('NOTIF gone at ' + $gone.ToString('HH:mm:ss.fff')) } else { Say 'NOTIF gone: not observed within 40s (UNKNOWN)' }
        # 完成时刻：服务消失即视为完成（无更精确信号时）
        $svcEnd = $null
        $end = (Get-Date).AddSeconds(40)
        while ((Get-Date) -lt $end) {
            $o = AOut @('shell', 'dumpsys', 'activity', 'services', $Pkg)
            if ($o -and $o -notmatch 'TransferService') { $svcEnd = Get-Date; break }
            Start-Sleep -Milliseconds 300
        }
        if ($svcEnd) { Say ('SERVICE gone at ' + $svcEnd.ToString('HH:mm:ss.fff')) } else { Say 'SERVICE gone: not observed (UNKNOWN)' }
        if ($svcEnd -and $gone) {
            $delta = [math]::Abs(($gone - $svcEnd).TotalSeconds)
            Say ('DELTA service-stop vs notif-gone = ' + [math]::Round($delta, 2) + 's (need <=3s)')
        }
    }
} else {
    Say 'skip transfer (no established session)'
}

# 收尾
A @('shell', 'am', 'force-stop', $Pkg) | Out-Null
A @('shell', 'input', 'keyevent', 'KEYCODE_HOME') | Out-Null
A @('shell', 'pm', 'clear', $Pkg) | Out-Null
A @('reverse', '--remove', 'tcp:2222') | Out-Null
Say ('reverse after: ' + (AOut @('reverse', '--list')))
Say ('packages: ' + (AOut @('shell', 'pm list packages ' + $Pkg)))
Say '=== E5 closeout end ==='
