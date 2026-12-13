# 鸿蒙构建前守卫：G1 硬闸（可点性 + 弹层顺序）+ G2 风险清单落盘
#
# 用法（在 EasySSH 根目录或任意位置）：
#   powershell -ExecutionPolicy Bypass -File tools\build-harmony-guarded.ps1
#   powershell -ExecutionPolicy Bypass -File tools\build-harmony-guarded.ps1 -SkipBuild   # 只跑门禁
#
# 行为：
#   1) 跑 tools/lint-harmony-clickable.py --list（Text.onClick 可点性，F-19/F-31 同源）
#      - 门禁脚本非零退出（崩溃/内部错误）→ **fail-closed 中止构建**（P1-11）；
#      - 输出里解析不到 G1/G2 计数 → **按 G1 违规处理并中止**（旧实现此时 $g1=0 会放行）；
#      - G1 违规 >0 → 打印条目并 **中止构建**（退出码 1）；
#   2) 跑 tools/lint-harmony-overlay-order.py（Stack 子节点绘制顺序，F-38 情形①）
#      - 判定：`Stack()` 内 `if (...Open) { this.*Dialog()/ *Sheet() }` 排在不透明全屏
#        兄弟节点之前 → 后绘制者抢命中，弹层整层点不到（hilog 无行、点取消不关）；
#      - 退出码 0=通过；1=G1 违规；2=解析/IO 失败 → **一律 fail-closed 中止**，
#        并且**解析不到 "G1 overlay-order 违规 N 处" 也中止**（工具崩了不许当 0 放行）；
#      - 白名单：目标 `if (` 行或上一行标 `// overlay-ok: <真机说明>`；
#   3) 把完整清单（G1 + G2 + overlay-order）刷到 docs/clickable-risk-inventory.md（G2 只报告，不阻断）；
#   4) 全部通过后执行 hvigorw assembleHap --no-daemon，并打印产物大小/时间。
#
# 说明：不修改 hvigorfile、不改动依赖；这是"包装脚本"式门禁，接入 CI 时直接调用本脚本即可。

param(
  [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$env:PYTHONIOENCODING = 'utf-8'

Write-Host '=== [1/4] 可点性静态检查（G1 硬闸 + G2 风险清单）===' -ForegroundColor Cyan
# P1-11（fail-closed）：先看退出码，再解析计数。
# 旧实现只用正则抠 "G1 硬闸违规 (\d+) 处"，lint 自身崩溃（如 GBK 控制台 UnicodeEncodeError）
# 时匹配不到 → $g1 保持 0 → 判定通过并继续 assembleHap，等于门禁在工具出错时放行。
$lintOut = & python tools\lint-harmony-clickable.py --list 2>&1 | Out-String
$lintCode = $LASTEXITCODE
Write-Host $lintOut

if ($lintCode -ne 0) {
  Write-Host ('[BLOCKED] 门禁脚本非零退出（EXIT=' + $lintCode + '，崩溃/内部错误）—— fail-closed，构建中止。') -ForegroundColor Red
  Write-Host '          排查：手动运行 python tools\lint-harmony-clickable.py --list 看完整 Traceback。' -ForegroundColor Red
  exit 1
}

# 从输出解析 G1/G2 计数；任一解析不到 → 视为门禁失效（按 G1 违规处理），不许放行。
$g1 = -1
if ($lintOut -match 'G1 硬闸违规 (\d+) 处') { $g1 = [int]$Matches[1] }
$g2 = -1
if ($lintOut -match 'G2 风险清单 (\d+) 处') { $g2 = [int]$Matches[1] }

if ($g1 -lt 0 -or $g2 -lt 0) {
  Write-Host '[BLOCKED] 门禁输出无法解析 G1/G2 计数（输出被截断、编码异常或脚本输出格式变更）——' -ForegroundColor Red
  Write-Host ('          按 G1 违规处理（fail-closed），构建中止。G1=' + $g1 + ' / G2=' + $g2) -ForegroundColor Red
  exit 1
}

Write-Host '=== [2/4] 弹层顺序静态检查（Stack 子节点绘制顺序，F-38 情形①）===' -ForegroundColor Cyan
# F-38 情形①：Stack 里 if (...Open) { this.*Dialog() } 排在不透明全屏兄弟之前 → 弹层整层点不到。
# fail-closed 口径：非零退出（1=违规 / 2=解析失败 / 其它=崩溃）一律中止；
# 且输出里解析不到 "G1 overlay-order 违规 N 处" 也中止（不许把"工具坏了"当 0 放行）。
$ovOut = & python tools\lint-harmony-overlay-order.py 2>&1 | Out-String
$ovCode = $LASTEXITCODE
Write-Host $ovOut

$ovViol = -1
if ($ovOut -match 'G1 overlay-order 违规 (\d+) 处') { $ovViol = [int]$Matches[1] }

if ($ovViol -lt 0) {
  Write-Host '[BLOCKED] 弹层顺序门禁输出无法解析 "G1 overlay-order 违规 N 处"（脚本崩溃/编码异常/格式变更）——' -ForegroundColor Red
  Write-Host ('          按违规处理（fail-closed），构建中止。EXIT=' + $ovCode) -ForegroundColor Red
  Write-Host '          排查：手动运行 python tools\lint-harmony-overlay-order.py --verbose 看完整输出。' -ForegroundColor Red
  exit 1
}

if ($ovCode -ne 0 -or $ovViol -gt 0) {
  Write-Host ''
  Write-Host ('[BLOCKED] G1 overlay-order 违规 ' + $ovViol + ' 处（EXIT=' + $ovCode + '）—— 构建中止。') -ForegroundColor Red
  Write-Host '          修复：弹层改 bindContentCover（挂入口控件，同 TerminalPage sftpSheet/paletteSheet），' -ForegroundColor Red
  Write-Host '                或把该 if 块移到 Stack 最后一个子节点并给不透明背景 + 全屏尺寸；' -ForegroundColor Red
  Write-Host '                确需保留的按规范标 // overlay-ok: <真机验证说明>。' -ForegroundColor Red
  exit 1
}
Write-Host '  通过：G1 overlay-order 违规 0 处' -ForegroundColor Green

Write-Host '=== [3/4] 刷新风险清单文档 docs/clickable-risk-inventory.md ===' -ForegroundColor Cyan
$header = @(
  '# 鸿蒙可点性风险清单（G2，不阻断编译）',
  '',
  ('> 生成时间：' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')),
  '> 生成命令：`python tools/lint-harmony-clickable.py --list`（由 tools/build-harmony-guarded.ps1 自动刷新）',
  '> 规则：G1=Text.onClick 且 bindContentCover/@Builder 内（阻断）；G2=其余 Text.onClick + 全部 Button.onClick（仅报告）',
  '',
  '## 原始输出',
  '',
  '```'
)
$footer = @(
  '```',
  '',
  '## 弹层顺序检查（G1 overlay-order，阻断）',
  '',
  '`python tools/lint-harmony-overlay-order.py`（F-38 情形①：Stack 内弹层被不透明全屏兄弟抢命中）',
  '',
  '```',
  ($ovOut.TrimEnd()),
  '```',
  '',
  ('## 本次统计：G1 违规 ' + $g1 + ' 处；G2 风险 ' + $g2 + ' 处；G1 overlay-order 违规 ' + $ovViol + ' 处'),
  '',
  '## 使用建议',
  '',
  '1. 新增控件优先 `Row{ Text(...) }.width(x).height(y).onClick(...)`，从源头避开 G2；',
  '2. 弹层内按钮经真机验证可点的，加 `// click-ok: <说明>` 让 G1 放行；',
  '3. 弹层一律用 `bindContentCover` 挂到入口控件，不要塞进 `Stack()` 子节点；确需保留的标 `// overlay-ok: <真机说明>`；',
  '4. G1 / overlay-order 未清零时本脚本会中止构建——不要绕过，先改代码或补白名单证据。'
)
$doc = ($header -join "`r`n") + "`r`n" + $lintOut + "`r`n" + ($footer -join "`r`n")
[System.IO.File]::WriteAllText((Join-Path $root 'docs\clickable-risk-inventory.md'), $doc, (New-Object System.Text.UTF8Encoding($false)))
Write-Host ('  已刷新，G1=' + $g1 + ' / G2=' + $g2 + ' / overlay-order=' + $ovViol) -ForegroundColor Green

if ($g1 -gt 0) {
  Write-Host ''
  Write-Host ('[BLOCKED] G1 硬闸违规 ' + $g1 + ' 处 —— 构建中止。修复方式：Text.onClick → Row{Text}.onClick，或真机验证后标 // click-ok') -ForegroundColor Red
  exit 1
}

if ($SkipBuild) {
  Write-Host '=== [4/4] 已跳过构建（-SkipBuild）===' -ForegroundColor Yellow
  exit 0
}

Write-Host '=== [4/4] hvigorw assembleHap ===' -ForegroundColor Cyan
$env:DEVECO_SDK_HOME = 'C:\Program Files\Huawei\DevEco Studio\sdk'
Set-Location (Join-Path $root 'harmony')
& hvigorw.bat assembleHap --no-daemon
$code = $LASTEXITCODE
if ($code -ne 0) { exit $code }

$hap = Join-Path $root 'harmony\entry\build\default\outputs\default\entry-default-signed.hap'
if (Test-Path $hap) {
  $f = Get-Item $hap
  Write-Host ('[OK] HAP ' + $f.Length + ' bytes @ ' + $f.LastWriteTime) -ForegroundColor Green
}
exit 0
