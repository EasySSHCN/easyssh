# release-check.ps1 ——
# 【版本号三级递进规则(v.1.2.3,2026-11-16 用户口径更新)】
#   1) 一级版本号(major,最高级):满足 10 次二级版本号更新才进行升级(minor 满 10 → major+1)
#   2) 二级版本号(minor,中级):满足 10 次三级版本号更新才进行升级(patch 满 10 → minor+1)
#   3) 三级版本号(patch):需求池每 3 个可开发的需求则推进一次三级版本升级;
#      或用户在会话中指定专门要求发布版本升级
#      (本脚本「待开发记录 >= 3 触发发布」即规则 3 的自动体现)   (规则 3 更新:原「patch 每 10 次推动 minor」不变;patch 的触发=池每 3 个可开发需求或用户会话指定)
# 规则:池中状态=记录 的条目数 >= 3 → 触发一次发布周期:
#   - 计算下一版本号(next-version.ps1 规则:patch+1;patch 到 10 升 minor;minor 到 10 升 major)
#   - 写出发布请求标志(release-request.json),由 dsh 会话执行开发/构建/发布
#   - 邮件通知 ad@6xm.net(经 notify-email.ps1;通道未配置时进 outbox)
param(
    [string]$PoolPath = (Join-Path $PSScriptRoot '..\reqpool\requirements-pool.json'),
    [string]$FlagPath = (Join-Path $PSScriptRoot '..\reqpool\release-request.json'),
    [string]$LogPath = (Join-Path $PSScriptRoot '..\reqpool\release-check.log'),
    [string]$RepoRoot = 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH'
)
$ErrorActionPreference = 'Stop'
function Log($msg) { Add-Content -Path $LogPath -Value ("- $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $msg") -Encoding UTF8 }
try {
    $pool = Get-Content $PoolPath -Raw -Encoding UTF8 | ConvertFrom-Json
    # 需求池是唯一权威数据源:只认 requirements-pool.json 的当前 status 字段。
    # 防过期护栏:status=记录 但已带 releaseVersion 的条目属状态未同步的脏数据,一律排除并告警,
    # 避免再次把已完成条目误当待开发触发发布请求。
    $stale = @($pool.items | Where-Object { $_.status -eq '记录' -and $_.PSObject.Properties['releaseVersion'] })
    foreach ($s in $stale) { Log "告警:条目 $($s.id) 状态为「记录」但已带 releaseVersion=$($s.releaseVersion),疑为状态未同步,已排除" }
    # R-20261120-009 口径确认: 本巡检按需求池 status 字段计数,与条目影响面目录无关——
    # 影响面含 EasySSH-gateway/ 的条目只要 status ∈ {记录,待开发} 且无 releaseVersion,
    # 即同样计入待开发计数与 pendingIds,无需单独分支（网关无独立版本号,随主版本发布）。
    # 2026-12-15 LEAD 裁定 B 方案口径: 待发布计数只计 status=待开发 且无 releaseVersion;
    # 纯「记录」类条目不绑 releaseVersion、不随版发布, 故不计入触发阈值, 仅单独打印数量核对。
    $pending = @($pool.items | Where-Object {
        $_.status -eq '待开发' -and -not $_.PSObject.Properties['releaseVersion']
    })
    $recordOnly = @($pool.items | Where-Object {
        $_.status -eq '记录' -and -not $_.PSObject.Properties['releaseVersion']
    })
    Log "巡检:待开发 $($pending.Count) 条(计数口径;$(if ($pending.Count) { ($pending | ForEach-Object { $_.id }) -join ', ' } else { '无' }))"
    Log "巡检:记录 $($recordOnly.Count) 条不计数(不绑 releaseVersion,不随版发布)"

    # 已有未处理的发布请求则不重复写;已作废(voided)的历史请求归档留档,不阻塞下一次触发
    if (Test-Path $FlagPath) {
        $flag = Get-Content $FlagPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($flag.status -eq 'voided') {
            $archive = Join-Path (Split-Path $FlagPath) ("release-request-voided-{0}.json" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
            Move-Item $FlagPath $archive
            Log "历史请求已作废,归档至 $(Split-Path $archive -Leaf),继续本次巡检"
        } else { Log '已有未处理发布请求,跳过'; exit 0 }
    }

    if ($pending.Count -ge 3) {
        $cur = ([System.IO.File]::ReadAllText((Join-Path $RepoRoot 'VERSION'), [System.Text.Encoding]::UTF8)).Trim()
        $next = & (Join-Path $RepoRoot 'scripts\next-version.ps1') -Current $cur
        @{ createdAt = (Get-Date).ToString('s'); currentVersion = $cur; nextVersion = $next;
           pendingIds = @($pending | ForEach-Object { $_.id }); status = 'requested' } |
            ConvertTo-Json -Depth 5 | Set-Content $FlagPath -Encoding UTF8
        $idList = (@($pending | ForEach-Object { $_.id }) -join ', ')
        Log "达到 3 条待开发记录 → 生成发布请求 v$cur → v$next(条目: $idList)"
        & (Join-Path $RepoRoot 'scripts\notify-email.ps1') `
            -Subject "[EasySSH] 需求池触发发布周期 v$cur → v$next" `
            -Text ("需求与反馈记录池待开发记录已达 3 条,触发发布周期。`r`n当前版本: v$cur`r`n计划版本: v$next`r`n条目: " + $idList + "`r`n`r`n由 dsh 会话执行开发与发布,完成后另行通知。")
        exit 0
    }
    Log '未达 3 条,不触发发布'
} catch {
    Log "巡检异常: $($_.Exception.Message)"
    exit 1
}
