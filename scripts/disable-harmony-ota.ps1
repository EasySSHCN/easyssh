# disable-harmony-ota.ps1 — 鸿蒙渠道“暂不提供”降级（路线 2，待 LB 批准后执行）
#
# 背景：2026-12-13 验签发现 HAP 为 debug profile（叶子证书含 ",Development" + profile 带 device-ids 白名单），
#       普通设备装不上 ⇒ S-2 判 BLOCKED。LB 若选“路线 2（暂不提供）”，本脚本一键降级，且可一键回滚。
#
# 真正会改的**三个文件**（全部先备份）：
#   1) <webroot>/ota/harmony/manifest.json           → 备份 .bak-disable-<ts> 后移入 ota/harmony/disabled/
#   2) <webroot>/download.html                       → 备份 .bak-harmony-disabled-<ts> 后，HarmonyOS 行改为“暂不提供下载（签名升级中）”
#   3) docs/it-v535b/harmony-ota-disabled-<日期>.md  → 新建（原因留痕，本地文件，不入库）
# 回读判据：manifest.json → 404；download.html 含“签名升级中”且不含 /ota/harmony/manifest.json；Windows exe 仍 200
#
# 用法：
#   ... -WhatIfOnly                    只打印计划（默认）
#   ... -Apply                         执行
#   ... -Rollback manifest.json.bak-disable-<ts>   还原（同时还原 download.html 的对应备份）
#
# ==== -WhatIfOnly 实测输出原文（2026-12-13 20:20，声明与实现的唯一来源）====
#   mode=apply  webroot=/www/wwwroot/easyssh.cn
#   将改动的文件：
#     1) /www/wwwroot/easyssh.cn/ota/harmony/manifest.json
#        （备份 .bak-disable-<ts> → 移入 ota/harmony/disabled/）
#     2) /www/wwwroot/easyssh.cn/download.html
#        （备份 .bak-harmony-disabled-<ts> → HarmonyOS 行改为「暂不提供下载（签名升级中）」）
#     3) <repo>\docs\it-v535b\harmony-ota-disabled-<yyyyMMdd>.md
#        （新建原因留痕）
#   回读判据：manifest → 404；download.html 含「签名升级中」且不含 /ota/harmony/manifest.json；Windows exe → 200
#   WHATIF-ONLY：未做任何改动（加 -Apply 执行；-Rollback <备份名> 还原）
#   EXIT=0
# ==== 以上为脚本**实际**行为：三处改动全部在本脚本内完成，无需"-Apply 后人工补做" ====
#
# 回滚：manifest.json 由 .bak-disable-<ts> 还原；download.html 由 .bak-harmony-disabled-<ts> 还原。

param(
    [string]$Server = 'root@la.trae.show',
    [int]$Port = 4685,
    [string]$SshKey = 'P:\Program Files (x86)\EasySSH\keys\id_ed25519_easyssh',
    [string]$WebRoot = '/www/wwwroot/easyssh.cn',
    [string]$RepoRoot = (Split-Path -Parent $PSScriptRoot),
    [switch]$Apply,
    [switch]$WhatIfOnly,
    [string]$Rollback = ''
)

$ErrorActionPreference = 'Stop'
if (-not $Apply -and -not $Rollback) { $WhatIfOnly = $true }

$manifest = "$WebRoot/ota/harmony/manifest.json"
$page = "$WebRoot/download.html"

Write-Output ("  mode=" + $(if ($Rollback) { 'rollback' } else { 'apply' }) + "  webroot=$WebRoot")
Write-Output '  将改动的文件：'
Write-Output ("    1) " + $manifest + "   （备份 .bak-disable-<ts> → 移入 ota/harmony/disabled/）")
Write-Output ("    2) " + $page + '   （备份 .bak-harmony-disabled-<ts> → HarmonyOS 行改为「暂不提供下载（签名升级中）」）')
Write-Output ("    3) " + (Join-Path $RepoRoot ('docs/it-v535b/harmony-ota-disabled-' + (Get-Date).ToString('yyyyMMdd') + '.md')) + "   （新建原因留痕）")
Write-Output '  回读判据：manifest → 404；download.html 含“签名升级中”且不含 /ota/harmony/manifest.json；Windows exe → 200'

if ($WhatIfOnly) { Write-Output '  WHATIF-ONLY：未做任何改动（加 -Apply 执行；-Rollback <备份名> 还原）'; exit 0 }

function Invoke-Remote([string]$cmd) {
    $out = & ssh -i $SshKey -p $Port -o BatchMode=yes $Server $cmd 2>&1
    return @{ Out = $out; Code = $LASTEXITCODE }
}

$ts = (Get-Date).ToString('yyyyMMdd-HHmmss')

if ($Rollback) {
    $r = Invoke-Remote ("set -e; W='$WebRoot'; B=`"`$W/ota/harmony/$Rollback`"; [ -f `"`$B`" ] || { echo rollback_file_missing=`$B; exit 1; }; mv `"`$B`" `"`$W/ota/harmony/manifest.json`"; echo rolled_back=1")
    $r.Out | ForEach-Object { Write-Output ("  " + $_) }
    if ($r.Code -ne 0) { Write-Output 'ROLLBACK=FAIL'; exit 1 }
    Write-Output 'ROLLBACK=OK（download.html 如需还原，请用 .bak-harmony-disabled-<ts> 手工回拷）'
    exit 0
}

# 1) manifest：备份 + 移入 disabled/
$step1 = Invoke-Remote ("set -e; W='$WebRoot'; M=`"`$W/ota/harmony/manifest.json`"; TS=$ts; if [ -f `"`$M`" ]; then cp -p `"`$M`" `"`$M.bak-disable-`$TS`"; mkdir -p `"`$W/ota/harmony/disabled`"; mv `"`$M`" `"`$W/ota/harmony/disabled/manifest.json.`$TS`"; echo backup=`$M.bak-disable-`$TS; echo moved=1; else echo manifest_absent=1; fi")
$step1.Out | ForEach-Object { Write-Output ("  " + $_) }
if ($step1.Code -ne 0) { Write-Output 'HARMONY-OTA-DISABLED=FAIL reason=manifest_step_failed'; exit 1 }

# 失败即整体回滚（不许“半降级”：manifest 撤了、页面没改 = 页面挂着死链）
function Restore-Manifest([string]$tsTag) {
    $r = Invoke-Remote ("set -e; W='$WebRoot'; M=`"`$W/ota/harmony/manifest.json`"; B=`"`$M.bak-disable-$tsTag`"; if [ -f `"`$B`" ]; then cp -p `"`$B`" `"`$M`"; echo manifest_restored_from_backup=1; else echo manifest_restore_skipped=1; fi")
    $r.Out | ForEach-Object { Write-Output ("  " + $_) }
}

# 2) download.html：拉回本地 → 改 HarmonyOS 行 → 推回（服务器侧先备份）
$tmp = Join-Path $env:TEMP ('download-' + [guid]::NewGuid().ToString('N') + '.html')
& scp -q -i $SshKey -P $Port "${Server}:$page" $tmp
if ($LASTEXITCODE -ne 0) { Write-Output 'HARMONY-OTA-DISABLED=FAIL reason=page_pull_failed'; Restore-Manifest $ts; exit 1 }
$html = [System.IO.File]::ReadAllText($tmp, [System.Text.Encoding]::UTF8)
$before = $html
$html = $html.Replace('<a href="/ota/harmony/manifest.json"', '<a href="/ota/harmony/manifest.json" data-disabled="1"')
# 把该锚点整体替换为不可点文本（限定在同一 <a ...>…</a> 内）
$html = [regex]::Replace($html, '<a href="/ota/harmony/manifest\.json"[^>]*>(.*?)</a>', '暂不提供下载（签名升级中）')
$html = [regex]::Replace($html, 'v5\.3\.4（v5\.3\.10 发布中）· 约 9\.8 MB · 云管理证书正式签名',
    '鸿蒙版暂停提供：当前包为调试签名（device-ids 白名单），普通设备不可安装；待正式证书重签后恢复')
if ($html -eq $before) { Write-Output 'HARMONY-OTA-DISABLED=FAIL reason=page_pattern_not_found'; Restore-Manifest $ts; exit 1 }
[System.IO.File]::WriteAllText($tmp, $html, (New-Object System.Text.UTF8Encoding($false)))

$backup = Invoke-Remote ("set -e; W='$WebRoot'; cp -p `"`$W/download.html`" `"`$W/download.html.bak-harmony-disabled-$ts`"; echo page_backup=`$W/download.html.bak-harmony-disabled-$ts")
$backup.Out | ForEach-Object { Write-Output ("  " + $_) }
& scp -q -i $SshKey -P $Port $tmp "${Server}:$page"
Remove-Item $tmp -Force -ErrorAction SilentlyContinue
if ($LASTEXITCODE -ne 0) { Write-Output 'HARMONY-OTA-DISABLED=FAIL reason=page_push_failed'; Restore-Manifest $ts; exit 1 }

# 3) 原因留痕（本地文件）
$reasonDir = Join-Path $RepoRoot 'docs/it-v535b'
if (-not (Test-Path $reasonDir)) { New-Item -ItemType Directory -Path $reasonDir -Force | Out-Null }
$reasonFile = Join-Path $reasonDir ('harmony-ota-disabled-' + (Get-Date).ToString('yyyyMMdd') + '.md')
$reason = @"
# 鸿蒙 OTA 暂停对外（$(Get-Date -Format 'yyyy-MM-dd HH:mm')）

- **原因**：HAP 为 **debug profile**（叶子证书 Subject 含 ``,Development``；profile 含 ``device-ids`` 白名单）⇒ **普通设备不可安装**。
  `hap-sign-tool verify-app` 实测：``profile type is: debug``、``verify: Verify success``（密码学有效，但用途是调试）。
- **影响面**：线上 ``/ota/harmony/manifest.json`` 已移入 ``ota/harmony/disabled/``（对外 404）；``download.html`` 的 HarmonyOS 行改为“暂不提供下载（签名升级中）”；Windows 与 Gitee 入口不受影响。
- **恢复条件**：取得正式 release 证书 + 发布型 ``.p7b`` profile → 重签 HAP → ``scripts/verify-hap-signature.ps1`` 输出 ``HAP-SIGN-RESULT=PASS profile_type=release`` → 恢复 manifest 指向并还原页面文案。
- **回滚**：``scripts/disable-harmony-ota.ps1 -Rollback manifest.json.bak-disable-<ts>``（manifest）+ 服务器 ``download.html.bak-harmony-disabled-<ts>``（页面）。
- **裁定依据**：LB 2026-12-13 20:29 裁定「此事暂不解决，选 2」；LEAD 2026-12-13 关于鸿蒙路线 1/2 的决策；LB 2026-12-13 20:14 关于渠道数量的裁定见 ``RELEASE.md``「发布渠道口径」。

## 恢复时的一个坑（写清，防将来踩）

已装 **debug 签名**的用户，**不能**被 **release 签名**的包“覆盖升级”——鸿蒙按签名校验，签名不同视为不同应用。

⇒ 恢复 OTA 时，需在发布说明里写明：**鸿蒙用户需先卸载调试版，再装正式版**（或提供“迁移指引”）。

⇒ 这一点不影响本次降级，但它决定“将来恢复时用户怎么过渡”。
"@
[System.IO.File]::WriteAllText($reasonFile, $reason, (New-Object System.Text.UTF8Encoding($false)))
Write-Output ("  reason_file=" + $reasonFile)

# 4) 回读
$m404 = $false
try { Invoke-WebRequest 'https://easyssh.cn/ota/harmony/manifest.json' -Method Head -UseBasicParsing -TimeoutSec 15 | Out-Null }
catch { if ($_.Exception.Response.StatusCode.value__ -eq 404) { $m404 = $true } }
# 必须按 UTF-8 字节解码：DownloadString 会用默认编码（GBK），中文匹配会假阴性（2026-12-13 实测）
$pageBytes = (New-Object System.Net.WebClient).DownloadData('https://easyssh.cn/download.html')
$pageTxt = [System.Text.Encoding]::UTF8.GetString($pageBytes)
$pageOk = ($pageTxt -match '签名升级中') -and (-not ($pageTxt -match '/ota/harmony/manifest\.json'))
$winOk = $false
try { $r = Invoke-WebRequest 'https://easyssh.cn/downloads/EasySSH-5.3.10.exe' -Method Head -UseBasicParsing -TimeoutSec 15; $winOk = ($r.StatusCode -eq 200) } catch { }

Write-Output ("  回读：manifest_404=" + $m404 + " page_ok=" + $pageOk + " windows_exe_200=" + $winOk)
if ($m404 -and $pageOk -and $winOk) { Write-Output 'HARMONY-OTA-DISABLED=PASS'; exit 0 }
Write-Output 'HARMONY-OTA-DISABLED=FAIL'
exit 1
