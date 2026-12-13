# pool-status-20261209-harmony.ps1 - R-20261203-001 状态推进：记录 → 已开发未发布（剩余三项 2026-12-09 收口）
# 机制同 pool-status-20261203.ps1：脚本化 JSON 修改（禁手工内联），PS5.1 兼容（cmdlet only，
# Set-Content -Encoding UTF8 写带 BOM UTF-8），写后读回复核，日志入 reqpool\pool-add.log
$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$PoolFile = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\requirements-pool.json'
$LOG      = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\pool-add.log'

$Id = 'R-20261203-001'
$pool = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
$item = $pool.items | Where-Object { $_.id -eq $Id } | Select-Object -First 1
if (-not $item) { Write-Output "ERR 未找到条目 $Id"; exit 1 }
if ($item.status -ne '记录') { Write-Output "WARN 条目当前状态为 $($item.status)（预期 记录），仍执行推进"; }

$item.status = '已开发未发布'
$now = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
$note = '剩余三项收口（2026-12-09 子代理执行+主会话审查通过）：①rawfile Web 层 i18n 完成——语言集权威口径=zh/en/ko（2026-12-04 ko 迁移对齐桌面 v5.2.5 zh-CN/zh-TW/en/ko 已提交口径，de/fr 剩余项随之废弃，裁决留档 .trail/learnings/2026-12-09-easyssh-zh-zh-tw-en-ko-dsh.md）；三层奇偶校验零缺漏（ArkTS 131×3、rawfile nterm 15×3、terminal 21×3，zh 兼作繁体回退），新增可复跑校验脚本 scripts/check-i18n-parity.ps1，3 处过期注释修正（四语言/de/fr→三语言）；②de/fr 全语言包镜像+系统级截图改判废弃（被 ko 口径取代），替代的 ko 系统级截图环境阻塞（hdc list targets [Empty] 无模拟器；词条与 en/zh 同代码路径，待环境补拍）；③加密 PPK 真机回训环境阻塞（无真机），已产出 docs/v5/加密PPK真机回训步骤.md（前置条件+用例 A-D+判定+回填模板，测试材料 harmony/test-ppk/hmtest-enc-v2/v3.ppk）。门禁 hvigorw assembleHap BUILD SUCCESSFUL（.sign 自动签名链；exit1 为 pwsh stderr 包装既有告警，非构建失败）。发布时无需再改代码；ko 截图与真机回训为发布后补证项。'
$newHist = @($item.statusHistory) + @([pscustomobject]@{ status = '已开发未发布'; at = $now; note = $note })
$item.statusHistory = $newHist

ConvertTo-Json $pool -Depth 12 | Set-Content $PoolFile -Encoding UTF8
Add-Content -Path $LOG -Value ("{0} pool-status R-20261203-001 记录->已开发未发布 (剩余三项收口:Web i18n 零缺漏/de-fr 废弃/PPK 真机回训文档交付)" -f $now) -Encoding UTF8

# 写后读回复核
$chk = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
$it2 = $chk.items | Where-Object { $_.id -eq $Id } | Select-Object -First 1
Write-Output ("{0} -> {1} | statusHistory: {2} 条" -f $it2.id, $it2.status, @($it2.statusHistory).Count)
