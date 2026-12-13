# perf-baseline.ps1 — EasySSH 性能基线（最小可行版，2026-12-13）
#
# 判据（LEAD 2026-12-13 裁定）：5 条关键路径、一条命令跑出数字、同机 3 次采样波动 <20% 才算"基线"。
#   1) 启动到窗口可交互 (ms)   —— **UNVERIFIED**：LB 2026-12-13 21:41 红线禁止本机运行被测 Windows 端
#   2) 首帧渲染 (ms)          —— **UNVERIFIED**：同上
#   3) SSH 连接建立 (ms)       —— 协议层基线：`ssh -o BatchMode` 建连耗时（非产品内实现，标注协议层）
#   4) 单文件传输吞吐 (MB/s)    —— 协议层基线：`scp` 64MB 上传
#   5) 1000 项目录列举 (ms)     —— 协议层基线：远端 `ls` 1000 条目目录
#
# 输出：控制台 + `docs/性能基线-<VERSION>.md`（入库）+ `docs/性能基线-<VERSION>.json`（机器可读）
# 用法：
#   powershell -ExecutionPolicy Bypass -File scripts\perf-baseline.ps1
#   ... -SshTarget root@la.trae.show -SshPort 4685 -SshKey "P:\...\id_ed25519_easyssh" -Runs 3

param(
    [int]$Runs = 3,
    [int]$Warmup = 1,
    [string]$SshTarget = 'root@la.trae.show',
    [int]$SshPort = 4685,
    [string]$SshKey = 'P:\Program Files (x86)\EasySSH\keys\id_ed25519_easyssh',
    [int]$TransferMB = 64,
    [int]$ListCount = 1000,
    [switch]$SkipSsh,
    [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
if (-not $OutDir) { $OutDir = Join-Path $repo 'docs' }
$ver = (Get-Content (Join-Path $repo 'VERSION') -ErrorAction SilentlyContinue | Select-Object -First 1)
if (-not $ver) { $ver = 'dev' }
$ver = $ver.Trim()


function Get-CpuAvg([int]$seconds = 5) {
    # 采样 N 秒的 CPU 平均占用（每 500ms 一次），测量时 CPU 必须一并记录，否则数字不可复核
    $max = [Math]::Max(1, [int]($seconds * 2))
    $sum = 0.0
    for ($i = 0; $i -lt $max; $i++) {
        $sum += (Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
        Start-Sleep -Milliseconds 500
    }
    return [math]::Round($sum / $max, 1)
}

$rows = New-Object System.Collections.ArrayList
$cpuBefore = Get-CpuAvg -seconds 3
Write-Output ("  cpu_avg_before=" + $cpuBefore + "%(3s 采样)")

function Add-Row([string]$path, [double[]]$samples, [string]$unit, [string]$criterion, [string]$verdictOverride = '', [string]$note = '') {
    if ($null -eq $samples -or @($samples).Count -eq 0) {
        [void]$rows.Add([pscustomobject]@{ path=$path; median=0; min=0; max=0; unit=$unit; spread_pct=0; criterion=$criterion; verdict=$(if($verdictOverride){$verdictOverride}else{'NO-SAMPLE'}); note=$note; samples=@() })
        return
    }
    $s = @($samples) | Sort-Object
    $median = $s[[int]($s.Count / 2)]
    $min = ($s | Measure-Object -Minimum).Minimum
    $max = ($s | Measure-Object -Maximum).Maximum
    $spread = if ($median -gt 0) { ($max - $min) / $median * 100 } else { 0 }
    $verdict = if ($verdictOverride) { $verdictOverride } elseif ($spread -le 20) { 'STABLE' } else { 'UNSTABLE' }
    [void]$rows.Add([pscustomobject]@{
        path=$path; median=[math]::Round($median,2); min=[math]::Round($min,2); max=[math]::Round($max,2)
        unit=$unit; spread_pct=[math]::Round($spread,1); criterion=$criterion; verdict=$verdict; note=$note; samples=@($samples)
    })
}

# ---------- 1 & 2：UNVERIFIED（红线） ----------
Add-Row '启动到窗口可交互' @() 'ms' '≤1000ms' 'UNVERIFIED' 'LB 2026-12-13 21:41 红线：本机禁跑被测 Windows 端，需 CH-D/真机'
Add-Row '首帧渲染' @() 'ms' '≤300ms' 'UNVERIFIED' '同上'

# ---------- 3~5：协议层基线（可选） ----------
if ($SkipSsh) {
    Add-Row 'SSH 连接建立（协议层）' @() 'ms' '需可用的 loopback/内网目标' 'NO-SAMPLE' '本次 -SkipSsh，未测'
    Add-Row "$ListCount 项目录列举（协议层）" @() 'ms' '需可用的 loopback/内网目标' 'NO-SAMPLE' '本次 -SkipSsh，未测'
    Add-Row "单文件传输吞吐（协议层）" @() 'MB/s' '需可用的 loopback/内网目标' 'NO-SAMPLE' '本次 -SkipSsh，未测'
}
if (-not $SkipSsh) {
    $sshExe = (Get-Command ssh -ErrorAction SilentlyContinue).Source
    $scpExe = (Get-Command scp -ErrorAction SilentlyContinue).Source
    $connectSamples = @(); $xferSamples = @(); $listSamples = @()

    if ($sshExe -and (Test-Path $SshKey)) {
        for ($i = 1; $i -le $Runs; $i++) {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            & $sshExe -i $SshKey -p $SshPort -o BatchMode=yes -o StrictHostKeyChecking=no $SshTarget 'true' *> $null
            if ($LASTEXITCODE -eq 0) { $connectSamples += [math]::Round($sw.Elapsed.TotalMilliseconds, 1) }
        }
        Add-Row 'SSH 连接建立（协议层）' ($connectSamples | Select-Object -Skip $Warmup) 'ms' '记录基线（<800ms 为宜）' '' '经 ssh.exe 建连，非产品内实现'

        # 1000 项目录
        & $sshExe -i $SshKey -p $SshPort -o BatchMode=yes -o StrictHostKeyChecking=no $SshTarget "mkdir -p /tmp/perf$ListCount && cd /tmp/perf$ListCount && [ `$(ls -1 | wc -l) -ge $ListCount ] || (seq 1 $ListCount | xargs -I{} touch f{})" *> $null
        for ($i = 1; $i -le $Runs; $i++) {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            & $sshExe -i $SshKey -p $SshPort -o BatchMode=yes -o StrictHostKeyChecking=no $SshTarget "ls -1 /tmp/perf$ListCount | wc -l" *> $null
            if ($LASTEXITCODE -eq 0) { $listSamples += [math]::Round($sw.Elapsed.TotalMilliseconds, 1) }
        }
        Add-Row "$ListCount 项目录列举（协议层）" ($listSamples | Select-Object -Skip $Warmup) 'ms' '记录基线（<600ms 为宜）' '' 'ssh + ls|wc，含建连开销'

        # 传输吞吐
        if ($scpExe) {
            $src = Join-Path $env:TEMP ('perf-' + [guid]::NewGuid().ToString('N') + '.bin')
            $fs = [System.IO.File]::Create($src); $buf = New-Object byte[] (4MB)
            (New-Object System.Random 42).NextBytes($buf)
            for ($k = 0; $k -lt ($TransferMB / 4); $k++) { $fs.Write($buf, 0, $buf.Length) }
            $fs.Close()
            $sizeMB = (Get-Item $src).Length / 1MB
            for ($i = 1; $i -le $Runs; $i++) {
                $sw = [System.Diagnostics.Stopwatch]::StartNew()
                & $scpExe -i $SshKey -P $SshPort -o BatchMode=yes -o StrictHostKeyChecking=no $src "${SshTarget}:/tmp/perf.bin" *> $null
                if ($LASTEXITCODE -eq 0) { $xferSamples += [math]::Round($sizeMB / $sw.Elapsed.TotalSeconds, 1) }
            }
            Remove-Item $src -Force -ErrorAction SilentlyContinue
            Add-Row "单文件传输吞吐（协议层, ${TransferMB}MB）" ($xferSamples | Select-Object -Skip $Warmup) 'MB/s' '记录基线（≥300MB/s 为目标）' '' 'scp 上传，含加解密与网络'
        }
    } else {
        Add-Row 'SSH 连接建立（协议层）' @() 'ms' '需可用的 loopback/内网目标' 'NO-SAMPLE' 'ssh.exe 或密钥缺失，未测'
        Add-Row "$ListCount 项目录列举（协议层）" @() 'ms' '需可用的 loopback/内网目标' 'NO-SAMPLE' 'ssh.exe 或密钥缺失，未测'
        Add-Row "单文件传输吞吐（协议层）" @() 'MB/s' '需可用的 loopback/内网目标' 'NO-SAMPLE' 'ssh.exe 或密钥缺失，未测'
        Write-Output '  NO-SAMPLE 协议层：找不到 ssh.exe 或密钥不存在（未测 != 通过）'
    }
}

# ---------- 汇总 ----------
$cpuAfter = Get-CpuAvg -seconds 3
Write-Output ("  cpu_avg_after=" + $cpuAfter + "%(3s 采样)")
$rows | Format-Table path, median, min, max, unit, spread_pct, verdict -AutoSize | Out-String -Width 200 | Write-Output
$unstable = @($rows | Where-Object { $_.verdict -eq 'UNSTABLE' }).Count
$unverified = @($rows | Where-Object { $_.verdict -eq 'UNVERIFIED' }).Count
$measured   = @($rows | Where-Object { $_.verdict -eq 'STABLE' -or $_.verdict -eq 'UNSTABLE' }).Count
$result     = if ($measured -eq 0) { 'NO-SAMPLE' } elseif ($unstable -eq 0) { 'PASS' } else { 'UNSTABLE:' + $unstable }
Write-Output ("PERF-BASELINE=" + $result + "  UNVERIFIED=" + $unverified + "  VERSION=" + $ver)

# JSON
$jsonPath = Join-Path $OutDir ("性能基线-$ver.json")
$payload = [pscustomobject]@{
    version = $ver; generated_at = (Get-Date).ToString('o'); runs = $Runs
    result = $result; unverified = $unverified; host = $env:COMPUTERNAME; cpu_avg_before = $cpuBefore; cpu_avg_after = $cpuAfter
    ssh_target = $(if ($SkipSsh) { '' } else { $SshTarget })
    items = @($rows | ForEach-Object {
        [pscustomobject]@{ path=$_.path; median=$_.median; min=$_.min; max=$_.max; unit=$_.unit; spread_pct=$_.spread_pct; criterion=$_.criterion; verdict=$_.verdict; note=$_.note; samples=$_.samples }
    })
}
[System.IO.File]::WriteAllText($jsonPath, ($payload | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
Write-Output ("  json=" + $jsonPath)

# Markdown
$mdPath = Join-Path $OutDir ("性能基线-$ver.md")
$md = New-Object System.Collections.ArrayList
[void]$md.Add("# EasySSH 性能基线 $ver")
[void]$md.Add('')
[void]$md.Add('> **本文件为网络参考测量，不是产品基线**：若测量目标是跨境/远端主机，数字由网络 RTT 与链路抖动支配；产品基线须在本机 loopback 或内网（CH-C）隔离测量，启动/首帧须在 CH-D。')
[void]$md.Add('')
[void]$md.Add("- 生成时间：$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))　主机：$($env:COMPUTERNAME)　采样：每路径 $Runs 次（判据：波动 <20% 记 STABLE）")
[void]$md.Add("- **测量时 CPU_avg：开始 $cpuBefore% / 结束 $cpuAfter%**（同机连跑须一并记录，否则数字不可复核）")
[void]$md.Add("- 运行：``powershell -ExecutionPolicy Bypass -File scripts\perf-baseline.ps1``（机器可读结果见 ``性能基线-$ver.json``）")
[void]$md.Add("- 红线：**本机禁止运行被测 Windows 端**（LB 2026-12-13 21:41），故「启动到窗口可交互」「首帧渲染」记 **UNVERIFIED**，须在 CH-D（Win Server 2016）或真机取证。")
[void]$md.Add('')
[void]$md.Add('| 路径 | 中位数 | Min | Max | 单位 | 波动% | 判定 | 说明 |')
[void]$md.Add('|---|---|---|---|---|---|---|---|')
foreach ($r in $rows) {
    [void]$md.Add("| $($r.path) | $($r.median) | $($r.min) | $($r.max) | $($r.unit) | $($r.spread_pct) | $($r.verdict) | $($r.note) |")
}
[void]$md.Add('')
[void]$md.Add("**结论：``PERF-BASELINE=$result``，UNVERIFIED=$unverified。**")
[void]$md.Add('')
[void]$md.Add('> 协议层三项走 ``ssh/scp``（不是产品内实现），用于固定「网络+主机」基座；产品内链路的启动/首帧/渲染需在 CH-D 取证后才能补入。')
[System.IO.File]::WriteAllText($mdPath, ($md -join "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
Write-Output ("  md=" + $mdPath)
if ($measured -eq 0) {
    Write-Output 'PERF-EXIT=2 (无任何实测样本：未测 != 通过)'
    exit 2
}
