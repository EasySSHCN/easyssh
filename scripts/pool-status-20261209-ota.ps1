# pool-status-20261209-ota.ps1 - R-20261209-001 状态推进：记录 → 已开发未发布（OTA 双公钥 2026-12-09 实现完成）
# 机制同 pool-status-20261203.ps1：脚本化 JSON 修改（禁手工内联），PS5.1 兼容，写后读回复核
$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$PoolFile = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\requirements-pool.json'
$LOG      = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\pool-add.log'

$Id = 'R-20261209-001'
$pool = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
$item = $pool.items | Where-Object { $_.id -eq $Id } | Select-Object -First 1
if (-not $item) { Write-Output "ERR 未找到条目 $Id"; exit 1 }
if ($item.status -ne '记录') { Write-Output "WARN 条目当前状态为 $($item.status)（预期 记录），仍执行推进"; }

$item.status = '已开发未发布'
$now = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
$note = '实现完成（2026-12-09 子代理开发+主会话审查通过）：①updater.rs 双公钥验签——新增 OTA_PUBKEY_B64_NEW 常量（当前空串=单钥兼容模式，行为与现状完全一致）、ota_pubkeys() 返回 [旧钥] 或 [旧钥,新钥]、verify_manifest_signature 改为列表逐一验签任一通过即 PASS 全败才 FAIL，S-01 缺 ed25519 字段明确 Err 路径未回退，新增可注入多钥的 verify_manifest_signature_with_any 并保留单钥变体兼容既有调用面；②新增 4 用例 dual_key_accepts_old/new（PASS）、dual_key_rejects_third_party（FAIL）、empty_new_pubkey_falls_back_to_single_key（兼容），测试钥全部临时生成未触生产密钥；③门禁 cargo test -p easyssh-core 22/22 + -p easyssh --lib 61 passed/0 failed 全绿；④换钥 runbook 成文 docs/v5/OTA签名机制.md 附录（双钥覆盖达标≥95%→update-keys.json 补 masterPrevBase64→sync.js 换新 master 重密封→观察期后 Ed25519 切新私钥重签，各步含前置/操作/验证/回滚），exe 同目录残留单钥死角随 S-01 同窗消除。OTA_PUBKEY_B64_NEW 留空待正式换钥期由发布侧填入。发布时无需再改代码。'
$newHist = @($item.statusHistory) + @([pscustomobject]@{ status = '已开发未发布'; at = $now; note = $note })
$item.statusHistory = $newHist

ConvertTo-Json $pool -Depth 12 | Set-Content $PoolFile -Encoding UTF8
Add-Content -Path $LOG -Value ("{0} pool-status R-20261209-001 记录->已开发未发布 (OTA 双公钥实现+4用例+runbook, 门禁 22/22+61 passed 全绿)" -f $now) -Encoding UTF8

$chk = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
$it2 = $chk.items | Where-Object { $_.id -eq $Id } | Select-Object -First 1
Write-Output ("{0} -> {1} | statusHistory: {2} 条" -f $it2.id, $it2.status, @($it2.statusHistory).Count)
