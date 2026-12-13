# EasySSH · CH-B 下一窗口执行脚本（鸿蒙五项）
#
# 用法：批下来后直接跑   .\tools\ch-b-next-window.ps1 -Stage prep|e6|upload|webdav|teardown
# 说明：
#  - 所有坐标来自 2026-12-11 实测 dump，布局若变先 `-Stage probe` 重新取点；
#  - 鸿蒙输入必须 IME-safe：输入 → keyEvent Back → 重新 dump 取新坐标 → 再输入；
#  - 红线：hdc rport 只连 127.0.0.1，禁止 192.168.200.25。

param(
  [ValidateSet('prep', 'probe', 'e6', 'upload', 'webdav', 'teardown')]
  [string]$Stage = 'prep',
  [string]$Serial = '192.168.200.218:40479'
)

$ErrorActionPreference = 'Stop'
$HDC = 'C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\hdc.exe'
$ROOT = 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH'
$OUT = Join-Path $ROOT 'docs\it-v535b'
New-Item -ItemType Directory -Force $OUT | Out-Null

function H([string[]]$args) { & $HDC @args }
function Shot([string]$name) {
  H shell 'snapshot_display -f /data/local/tmp/x.jpeg' | Out-Null
  H file recv /data/local/tmp/x.jpeg (Join-Path $OUT $name) | Out-Null
}
function Dump([string]$name) {
  H shell 'uitest dumpLayout -p /data/local/tmp/x.json' | Out-Null
  H file recv /data/local/tmp/x.json (Join-Path $OUT $name) | Out-Null
}
function Tap([int]$x, [int]$y) { H shell "uitest uiInput click $x $y" | Out-Null; Start-Sleep -Milliseconds 600 }
function TypeText([string]$t) { H shell "uitest uiInput text $t" | Out-Null }
function Back() { H shell 'uitest uiInput keyEvent Back' | Out-Null; Start-Sleep -Milliseconds 600 }

switch ($Stage) {

  'prep' {
    # 起测试服（PC 侧）+ 装包 + 反向端口
    Start-Process -FilePath 'python' -ArgumentList 'tools\dev-ssh-server-any.py', '2222' -WorkingDirectory $ROOT -WindowStyle Hidden
    Start-Process -FilePath 'python' -ArgumentList 'tools\wsgidav-server.py' -WorkingDirectory $ROOT -WindowStyle Hidden
    H rport tcp:2222 tcp:2222 | Out-Null
    H rport tcp:8899 tcp:8899 | Out-Null
    H install -r (Join-Path $ROOT 'harmony\entry\build\default\outputs\default\entry-default-signed.hap')
    H shell 'aa force-stop cn.easyssh.app' | Out-Null
    Start-Sleep -Milliseconds 400
    # 冷启到主界面（不直连终端，便于进「我的」）
    H shell 'aa start -a EntryAbility -b cn.easyssh.app' | Out-Null
    Start-Sleep -Seconds 4
    Dump 'w0-home.json'
    Shot 'w0-home.jpeg'
    Write-Host 'prep done: 服务已起、HAP 已装、主界面已就绪'
  }

  'probe' {
    Dump 'w-probe.json'
    $j = Get-Content (Join-Path $OUT 'w-probe.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    function Walk($n) {
      if ($n.attributes -and ($n.attributes.text -or $n.attributes.type -eq 'TextInput')) {
        Write-Output ("{0} '{1}' {2}" -f $n.attributes.type, $n.attributes.text, $n.attributes.bounds)
      }
      if ($n.children) { foreach ($c in $n.children) { Walk $c } }
    }
    Walk $j
  }

  'e6' {
    # E6 扫码接力（鸿蒙）：主机页 ⛶ → 输入 handoff URI → 解析 → 保存并连接
    Tap 1023 201           # ⛶
    Start-Sleep -Seconds 1
    Dump 'w-e6-dialog.json'
    # 文本域（此前实测 [50,1840][1209,2113]）
    Tap 630 1976
    TypeText 'easyssh://handoff?v=1&name=relayHm&host=127.0.0.1&port=2222&user=test&auth=password'
    Back                    # 收键盘
    Dump 'w-e6-filled.json'
    # 解析按钮（此前实测 [816,1724][985,1774]）
    Tap 900 1749
    Start-Sleep -Seconds 1
    Shot 'w-e6-parsed.jpeg'
    Dump 'w-e6-parsed.json'
    # 保存并连接（此前实测 [794,2182][1006,2232]）
    Tap 900 2207
    Start-Sleep -Seconds 2
    Shot 'w-e6-saved.jpeg'
    Dump 'w-e6-saved.json'
    Write-Host 'e6 done: 看 w-e6-parsed.jpeg / w-e6-saved.jpeg 判定'
  }

  'upload' {
    # C-01⑤ 上传：📁 → 列目录 → 下载 big.bin 到本地 → 本地上传回去 → 核对远端 524288B
    H shell 'aa force-stop cn.easyssh.app' | Out-Null
    Start-Sleep -Milliseconds 300
    H shell 'aa start -a EntryAbility -b cn.easyssh.app --ps term 1 --ps termAuto 1 --ps termHost 127.0.0.1 --ps termPort 2222 --ps termUser test --ps termPass test123 --ps termAuth password' | Out-Null
    Start-Sleep -Seconds 6
    Tap 1072 191           # 📁
    Start-Sleep -Seconds 1
    Tap 1119 263           # 列目录
    Start-Sleep -Seconds 2
    Tap 1138 380           # big.bin 的「下载」（524288B 行）
    Start-Sleep -Seconds 3
    Shot 'w-up-1.jpeg'
    Write-Host 'upload: 已下载 big.bin 到本地；下一轮点「本地上传」并核对远端字节数'
  }

  'webdav' {
    # C-03：我的 → 备份与同步（人工点更稳；此段只到页面并截图）
    Tap 1103 2470          # 我的
    Start-Sleep -Milliseconds 800
    Shot 'w-webdav-1.jpeg'
    Write-Host 'webdav: 已进「我的」，请按清单填 http://127.0.0.1:8899 后推送/改主机名/拉取'
  }

  'teardown' {
    H shell 'aa force-stop cn.easyssh.app' | Out-Null
    H shell 'uitest uiInput keyEvent Home' | Out-Null
    H shell 'bm clean -n cn.easyssh.app -c' | Out-Null
    H shell 'bm clean -n cn.easyssh.app -d' | Out-Null
    H shell 'ps -ef | grep easyssh' | Out-Null
    H fport rm tcp:2222 tcp:2222 | Out-Null
    H fport rm tcp:8899 tcp:8899 | Out-Null
    H fport ls | Out-Null
    Get-CimInstance Win32_Process -Filter "Name='python.exe'" |
      Where-Object { $_.CommandLine -match 'dev-ssh-server|wsgidav' } |
      ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Write-Host 'teardown done: APP 保留、fport 已清、测试服已停'
  }
}
