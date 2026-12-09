# pool-status-20261203.ps1 - R-20261203-002 状态推进：待开发 → 已开发未发布（S-01+S-02 实现完成）
# 机制同 pool-update.ps1：脚本化 JSON 修改（禁手工内联），PS5.1 兼容（cmdlet only，
# Set-Content -Encoding UTF8 写带 BOM UTF-8），写后读回复核，日志入 reqpool\pool-add.log
$ScriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$PoolFile = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\requirements-pool.json'
$LOG      = Join-Path (Split-Path -Parent $ScriptRoot) 'reqpool\pool-add.log'

$Id = 'R-20261203-002'
$pool = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
$item = $pool.items | Where-Object { $_.id -eq $Id } | Select-Object -First 1
if (-not $item) { Write-Output "ERR 未找到条目 $Id"; exit 1 }
if ($item.status -ne '待开发') { Write-Output "WARN 条目当前状态为 $($item.status)（预期 待开发），仍执行推进"; }

$item.status = '已开发未发布'
$now = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
$note = 'S-01+S-02 实现完成并验证：S-01 updater.rs verify_manifest_signature 统一为 Result 路径，缺 ed25519 字段=明确 Err（文案含 v4 对称信封老通道已退役+easyssh.cn/download.html 手动下载指引），v4 回落分支代码级移除，sigLegacy 全链删除，update-keys.json 退役归档 secrets-vault（build.rs 改 EASYSSH_UPDATE_UPDATE_KEYS env/vault 探径注入）；S-02 config.key 升级 dpapi:<base64> 文本格式（CryptProtectData 当前用户域+熵绑定），三代读兼容（dpapi: 文本/ESSHDPAPI1 旧二进制/32B 裸 key 透明迁移+滚动备份 bak.1~5），Windows 新生成绝不落裸 key（DPAPI 失败即报错），解密失败明确指引 .esshbak 便携包，DEK/明文缓冲 zeroize 收口。验证：cargo test -p easyssh-core 22/22 绿（复跑 exit=0）+ cargo test -p easyssh --lib 57 passed/0 failed，新增用例 dpapi_text_roundtrip/bare_key_auto_migrates_with_rolling_backup/unprotect_failure_reports_portable_backup_hint/verify_rejects_missing_signature_with_manual_download_hint 等全过；顺带修复 spa 测试 flaky（vendored fwknop srand 毫秒同种子）。'
$newHist = @($item.statusHistory) + @([pscustomobject]@{ status = '已开发未发布'; at = $now; note = $note })
$item.statusHistory = $newHist

ConvertTo-Json $pool -Depth 12 | Set-Content $PoolFile -Encoding UTF8
Add-Content -Path $LOG -Value ("{0} pool-status R-20261203-002 待开发->已开发未发布 (S-01+S-02 实现+测试全绿)" -f $now) -Encoding UTF8

# 写后读回复核
$chk = Get-Content $PoolFile -Raw -Encoding UTF8 | ConvertFrom-Json
$it2 = $chk.items | Where-Object { $_.id -eq $Id } | Select-Object -First 1
Write-Output ("{0} -> {1} | statusHistory: {2} 条" -f $it2.id, $it2.status, @($it2.statusHistory).Count)
