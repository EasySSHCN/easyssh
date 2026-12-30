# ota-cha-puremode-retest.ps1 —— CH-A 纯净模式重试方案（默认只预检/打印，不修改设备）
#
# 目的（仅在 LB 明确批准 + CH-A 审批 active 后使用）：
#   临时关闭华为“纯净模式增强防护” → 用 5.4.0 release 基线走 OTA 检查到 5.4.1 → 下载 → 系统安装器“继续安装”
#   → 核对 5.4.1/5040100 → 恢复纯净模式增强防护原状态 → 清理 APP 数据/权限 → 留证。
#
# 安全设计（2026-12-20 第 4 轮复审 P1 修复后）：
#   - 默认（不带 -Execute）只做只读预检并打印步骤，不修改设备；-Execute 需 LB 批准（-ApprovedByLB + -ApprovalRef）
#     并输入大小写敏感的二次确认短语；缺一即中止。
#   - CH-A serial 固定 PQY0221128016894，-Serial 传其它值直接失败；所有 adb 调用只用该 serial。
#   - 不硬编码任何账号/密码/凭据；只在出现密码输入框/明确账号登录文案/华为账号登录包时 STOP，不对普通菜单词误停。
#   - 所有 UI 操作先 uiautomator dump，再按“标签 + 同一垂直区域唯一控件”定位；找不到/不唯一/状态不明即 STOP，不猜路径。
#   - 每次点击前、等待循环中复查锁屏/息屏；锁屏即 STOP 并尝试恢复纯净模式（失败明确标 PUREMODE_RESTORE=FAIL 需人工恢复）。
#   - 纯净模式/未知来源开关在发出切换动作前即置 touched 标志；任何异常/finally 都恢复到“动作前记录的原状态”。
#   - 旧 dump/截图先删本地文件再拉取，dump/pull 失败即报错（绝不复用旧 XML）；执行开始清理证据目录旧 *.xml。
#   - 不改其它系统设置；不卸载 APP（基线优先 adb install -r -d；失败即停）；
#     不执行 `adb reverse --remove-all`；不删除其他人的 reverse 映射。
#
# 兼容 Windows PowerShell 5.1；本文件含中文，必须保存为 UTF-8 **带 BOM**。
#
# 用法：
#   # 1) 只读预检 + 打印步骤（安全，默认；不修改设备）
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\ota-cha-puremode-retest.ps1
#   # 2) 真正执行（需 LB 批准；脚本会再要求输入确认短语）
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools\ota-cha-puremode-retest.ps1 -Execute -ApprovedByLB -ApprovalRef "<LB批准记录>"
param(
    [string]$Serial = 'PQY0221128016894',
    [string]$AdbExe = 'adb',
    [switch]$Execute,
    [switch]$ApprovedByLB,
    [string]$ApprovalRef = '',
    [string]$EvidenceDir = '',
    [int]$WaitSec = 2
)

$ErrorActionPreference = 'Stop'
$script:FixedSerial = 'PQY0221128016894'
if ($Serial -ne $script:FixedSerial) {
    Write-Host "FAIL: -Serial 不允许覆盖 CH-A 固定 serial（要求 $($script:FixedSerial)，实际 $Serial）；不执行任何设备操作"
    exit 1
}
$script:Serial = $script:FixedSerial
$script:RepoRoot = Split-Path -Parent $PSScriptRoot
$script:Package = 'cn.easyssh.app'
$script:BaselineApk = Join-Path $script:RepoRoot 'dist\release\EasySSH-android-5.4.0.apk'
$script:ExpectedBaselineSha = '5d5ecd90243b730aed975ab2b2298bd8cf8eb4a0ebe4bc6a2d5581652a846002'
$script:ExpectedBaselineSize = [long]16532779
$script:ExpectedTargetVersion = '5.4.1'
$script:ExpectedTargetCode = '5040100'
$script:BaseVersion = '5.4.0'
$script:BaseCode = '5040000'
$script:ConfirmPhrase = 'CONFIRM-OTA-PUREMODE-RETEST'
if (-not $EvidenceDir) { $EvidenceDir = Join-Path $script:RepoRoot 'docs\it-v535b\ota-cha-puremode-retest' }
$script:EvidenceFull = [System.IO.Path]::GetFullPath($EvidenceDir)
$script:LogPath = Join-Path $script:EvidenceFull 'run.log'
$script:Executing = $false
$script:PureModeOriginal = $null      # $true=ON / $false=OFF / $null=未知
$script:PureModeTouched = $false
$script:InstallPermissionTouched = $false
$script:InstallPermOriginal = $null   # allow / deny / default
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-Log([string]$Message, [string]$Level = 'INFO') {
    $line = '[{0}] [{1}] {2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Level, $Message
    Write-Host $line
    if ($script:Executing -and (Test-Path -LiteralPath $script:EvidenceFull -PathType Container)) {
        try { [System.IO.File]::AppendAllText($script:LogPath, $line + "`n", $script:Utf8NoBom) } catch { }
    }
}

function Show-Plan {
    Write-Host ''
    Write-Host '================ CH-A 纯净模式重试：执行清单（默认仅打印，不修改设备） ================'
    Write-Host "设备 serial : $($script:Serial)（固定，不允许覆盖）"
    Write-Host "基线 APK    : $($script:BaselineApk)"
    Write-Host "目标版本    : $($script:BaseVersion)/$($script:BaseCode) → $($script:ExpectedTargetVersion)/$($script:ExpectedTargetCode)"
    Write-Host "证据目录    : $($script:EvidenceFull)"
    Write-Host ''
    Write-Host '前置条件（缺一即 ABORT）：'
    Write-Host '  1) LB 明确批准本次重试（-Execute 需 -ApprovedByLB -ApprovalRef + 二次确认短语）'
    Write-Host '  2) CH-A 通道审批 active（coord 状态/台账以 lead 批复为准）'
    Write-Host "  3) 设备 serial = $($script:Serial)，adb state=device，屏幕唤醒且未锁屏"
    Write-Host '  4) 当前前台为 EasySSH 或华为桌面（非其它项目/非设置/非锁屏）；否则 ABORT'
    Write-Host '  5) 初始 adb reverse --list 为空；不为空则 ABORT（禁止 --remove-all）'
    Write-Host '  6) 不碰其它项目/其它系统设置；不猜菜单路径；遇到账号/密码输入立即 STOP'
    Write-Host ''
    Write-Host '执行步骤（-Execute；每步先 dump 定位、每步复查锁屏）：'
    Write-Host '  [01] 记录纯净模式增强防护关闭前状态：截图+XML；若已关闭则记录后直接继续'
    Write-Host '  [02] 按 dump 定位“增强防护/纯净模式”标签同垂直区域的唯一开关并临时关闭；找不到/不唯一/需账号密码则 STOP'
    Write-Host '  [03] 记录关闭后状态：截图+XML（确认已关闭）；切换动作前即标记 touched'
    Write-Host '  [04] 确认/安装 5.4.0 release 基线（adb install -r -d，不卸载）；清数据并启动 APP'
    Write-Host '  [05] UI 文本定位：我的 → 关于 → Beta 渠道标签同垂直区域唯一开关（记录前后 checked）→ 检查更新（发现 v5.4.1）'
    Write-Host '  [06] 下载并安装（精确按钮）→ 同时识别 About 安装按钮 / 权限弹窗（去授权）/ 系统安装器前台'
    Write-Host '  [07] 系统安装器仅点可点击“继续安装/安装”按钮；仍被纯净模式拦截或无按钮/需账号则 STOP'
    Write-Host '  [08] 等待安装完成；启动 APP；dumpsys package 核对 versionName=5.4.1/versionCode=5040100'
    Write-Host '  [09] 收尾：恢复纯净模式原状态（截图+XML）→ force-stop → pm clear → HOME'
    Write-Host '  [10] 还原“安装未知应用”权限到动作前记录的原状态 → adb reverse --list 核对 → 保存证据 → 释放 CH-A'
    Write-Host ''
    Write-Host '失败处理：每步失败即停；不卸载 APP；恢复纯净模式与权限原状态并留证；logcat 落盘；清理旧 XML 防复用。'
    Write-Host '====================================================================================='
    Write-Host ''
}

# ============================ 基础 ADB ============================
function Invoke-Adb {
    param(
        [Parameter(Mandatory = $true)][string[]]$AdbArgs,
        [switch]$AllowFail
    )
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $text = (& $script:AdbExe @AdbArgs 2>&1 | Out-String)
        $rc = $LASTEXITCODE
    } catch {
        if ($AllowFail) { return [pscustomobject]@{ ExitCode = -1; Output = $_.Exception.Message } }
        throw "adb 调用失败: $($_.Exception.Message)"
    } finally {
        $ErrorActionPreference = $prev
    }
    $text = $text.Trim()
    if (-not $AllowFail -and $rc -ne 0) { throw "adb $($AdbArgs -join ' ') 失败(exit=$rc): $text" }
    return [pscustomobject]@{ ExitCode = $rc; Output = $text }
}

function Invoke-AdbShell([string]$Command, [switch]$AllowFail) {
    return Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', $Command) -AllowFail:$AllowFail
}

function Get-DevicePrecheck {
    if ($Serial -ne $script:FixedSerial) { return @{ Ok = $false; Reason = 'serial 非 CH-A 固定值' } }
    $dev = Invoke-Adb -AdbArgs @('devices', '-l') -AllowFail
    if ($dev.ExitCode -ne 0) { return @{ Ok = $false; Reason = "adb devices 失败: $($dev.Output)" } }
    $line = @($dev.Output -split "`r?`n" | Where-Object { $_ -match ("^" + [regex]::Escape($script:Serial) + "\s+") } | Select-Object -First 1)
    if ($line.Count -lt 1) { return @{ Ok = $false; Reason = "设备 $($script:Serial) 未出现在 adb devices -l" } }
    if ($line[0] -notmatch '\sdevice(\s|$)') { return @{ Ok = $false; Reason = "设备状态不是 device: $($line[0])" } }
    $st = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'get-state') -AllowFail
    if ($st.ExitCode -ne 0 -or $st.Output.Trim() -ne 'device') { return @{ Ok = $false; Reason = "get-state 非 device: $($st.Output)" } }
    return @{ Ok = $true; Reason = ''; Line = $line[0] }
}

function Get-ScreenAndFocus {
    $power = Invoke-AdbShell "dumpsys power | grep -E 'mWakefulness=|mScreenOn' | head -n 5" -AllowFail
    $win = Invoke-AdbShell "dumpsys window | grep -E 'mCurrentFocus|mFocusedApp|mDreamingLockscreen|mShowingLockscreen' | head -n 12" -AllowFail
    $focusPkg = ''
    if ($win.Output -match 'mCurrentFocus=.*?\s([A-Za-z0-9_.]+)/') { $focusPkg = $Matches[1] }
    if (-not $focusPkg -and $win.Output -match 'mFocusedApp=.*?\s([A-Za-z0-9_.]+)/') { $focusPkg = $Matches[1] }
    $awake = ($power.Output -match 'mWakefulness=Awake')
    $locked = ($win.Output -match 'mDreamingLockscreen=true|mShowingLockscreen=true') -or ($focusPkg -match 'keyguard|NotificationShade|SystemUI')
    return @{ Awake = $awake; Locked = $locked; FocusPackage = $focusPkg; PowerRaw = $power.Output; WindowRaw = $win.Output }
}

function Assert-Unlocked([string]$Context) {
    $sf = Get-ScreenAndFocus
    if (-not $sf.Awake) { throw "STOP: $Context 检测到设备息屏/未唤醒（mWakefulness 非 Awake）" }
    if ($sf.Locked) { throw "STOP: $Context 检测到锁屏/通知栏（focus=$($sf.FocusPackage)）" }
    return $sf
}

function Invoke-Preflight {
    Write-Log 'PRECHECK 开始（只读，不修改设备）'
    if ($Serial -ne $script:FixedSerial) { return @{ Ok = $false; Reason = 'serial 非 CH-A 固定值' } }
    $cmd = Get-Command $AdbExe -ErrorAction SilentlyContinue
    if ($null -eq $cmd) { return @{ Ok = $false; Reason = "找不到 adb 命令: $AdbExe" } }
    if (-not (Test-Path -LiteralPath $script:BaselineApk -PathType Leaf)) {
        return @{ Ok = $false; Reason = "基线 APK 不存在: $($script:BaselineApk)" }
    }
    $bi = Get-Item -LiteralPath $script:BaselineApk
    $bSha = (Get-FileHash -LiteralPath $script:BaselineApk -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($bi.Length -ne $script:ExpectedBaselineSize -or $bSha -ne $script:ExpectedBaselineSha) {
        return @{ Ok = $false; Reason = "基线 APK 哈希/大小不符: size=$($bi.Length) sha=$bSha" }
    }
    $dev = Get-DevicePrecheck
    if (-not $dev.Ok) { return @{ Ok = $false; Reason = $dev.Reason } }
    Write-Log "设备就绪: $($dev.Line)"
    $sf = Get-ScreenAndFocus
    if (-not $sf.Awake) { return @{ Ok = $false; Reason = '设备未唤醒/可能息屏（mWakefulness 非 Awake），ABORT' } }
    if ($sf.Locked) { return @{ Ok = $false; Reason = "设备疑似锁屏/通知栏（focus=$($sf.FocusPackage)），ABORT" } }
    $allowed = @('cn.easyssh.app', 'com.huawei.android.launcher', 'com.android.launcher3')
    if (-not $sf.FocusPackage) { return @{ Ok = $false; Reason = '无法解析当前前台包名，ABORT（不猜测设备状态）' } }
    if ($allowed -notcontains $sf.FocusPackage) {
        return @{ Ok = $false; Reason = "当前前台包=$($sf.FocusPackage) 非本项目/桌面状态，ABORT" }
    }
    Write-Log "屏幕状态: Awake=True Locked=False Focus=$($sf.FocusPackage)"
    $rev = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'reverse', '--list') -AllowFail
    if ($rev.ExitCode -ne 0) { return @{ Ok = $false; Reason = "adb reverse --list 失败: $($rev.Output)" } }
    if ($rev.Output.Trim() -ne '') {
        return @{ Ok = $false; Reason = "初始 adb reverse --list 非空（可能其他会话在用），ABORT，禁止 --remove-all: $($rev.Output)" }
    }
    Write-Log 'adb reverse --list 为空'
    $ver = Invoke-AdbShell "dumpsys package $($script:Package) | grep -E 'versionName=|versionCode=' | head -n 4" -AllowFail
    Write-Log "当前安装版本（只读）: $($ver.Output -replace "`r?`n", ' | ')"
    $ap = Get-InstallPermissionState
    Write-Log "当前安装未知应用权限（只读）: mode=$($ap.Mode) raw=$($ap.Raw -replace "`r?`n", ' | ')"
    Write-Log 'PRECHECK=PASS'
    return @{ Ok = $true; Reason = ''; Focus = $sf.FocusPackage }
}

# ============================ 权限原状态（appops） ============================
function Get-InstallPermissionState {
    $r = Invoke-AdbShell "appops get $($script:Package) REQUEST_INSTALL_PACKAGES" -AllowFail
    $raw = $r.Output
    $mode = 'default'
    if ($raw -match 'REQUEST_INSTALL_PACKAGES:\s*allow') { $mode = 'allow' }
    elseif ($raw -match 'REQUEST_INSTALL_PACKAGES:\s*deny') { $mode = 'deny' }
    elseif ($raw -match 'REQUEST_INSTALL_PACKAGES:\s*default') { $mode = 'default' }
    return @{ Mode = $mode; Raw = $raw }
}

function Set-InstallPermissionMode([string]$Mode) {
    $r = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'appops', 'set', $script:Package, 'REQUEST_INSTALL_PACKAGES', $Mode) -AllowFail
    if ($r.ExitCode -ne 0) { throw "appops set $Mode 失败(exit=$($r.ExitCode)): $($r.Output)" }
    $now = Get-InstallPermissionState
    $ok = $false
    if ($Mode -eq 'allow') { $ok = ($now.Mode -eq 'allow') }
    elseif ($Mode -eq 'deny') { $ok = ($now.Mode -eq 'deny') }
    else { $ok = ($now.Mode -ne 'allow') }
    if (-not $ok) { throw "appops 回读与目标不符: want=$Mode now=$($now.Mode) raw=$($now.Raw)" }
    return $now
}

function Restore-InstallPermissionIfNeeded {
    if (-not $script:InstallPermissionTouched) { return $true }
    try {
        $target = $script:InstallPermOriginal
        if (-not $target) { $target = 'deny' }
        $now = Set-InstallPermissionMode $target
        Save-TextEvidence '98-appops-restored.txt' ("REQUEST_INSTALL_PACKAGES restored to $target`n" + $now.Raw)
        $script:InstallPermissionTouched = $false
        Write-Log "安装未知应用权限已恢复原状态: $target"
        return $true
    } catch {
        Write-Log "INSTALL_PERM_RESTORE=FAIL: $($_.Exception.Message)" 'FAIL'
        try { Save-TextEvidence '98-appops-restore-result.txt' ("INSTALL_PERM_RESTORE=FAIL`n" + $_.Exception.Message) } catch { }
        return $false
    }
}

# ============================ 证据/UI 基础 ============================
function Save-TextEvidence([string]$Name, [string]$Text) {
    if (-not (Test-Path -LiteralPath $script:EvidenceFull -PathType Container)) { New-Item -ItemType Directory -Force -Path $script:EvidenceFull | Out-Null }
    $p = Join-Path $script:EvidenceFull $Name
    [System.IO.File]::WriteAllText($p, $Text, $script:Utf8NoBom)
    Write-Log "证据写入: $Name"
}

function Save-Screenshot([string]$Name, [switch]$AllowFail) {
    $remote = "/sdcard/ota-retest-$Name.png"
    $local = Join-Path $script:EvidenceFull "$Name.png"
    if (Test-Path -LiteralPath $local) { Remove-Item -LiteralPath $local -Force -ErrorAction SilentlyContinue }
    $r1 = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'screencap', '-p', $remote) -AllowFail
    $r2 = $null
    if ($r1.ExitCode -eq 0) { $r2 = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'pull', $remote, $local) -AllowFail }
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'rm', '-f', $remote) -AllowFail
    $ok = ($r1.ExitCode -eq 0 -and $null -ne $r2 -and $r2.ExitCode -eq 0 -and (Test-Path -LiteralPath $local -PathType Leaf) -and ((Get-Item -LiteralPath $local).Length -gt 0))
    if (-not $ok) {
        Write-Log "截图失败: $Name.png (screencap_exit=$($r1.ExitCode) pull_exit=$($(if ($r2) { $r2.ExitCode } else { 'NA' })))" 'WARN'
        if (-not $AllowFail) { throw "STOP: 截图失败（$Name）" }
        return $false
    }
    Write-Log "截图: $Name.png (size=$((Get-Item -LiteralPath $local).Length))"
    return $true
}

function Save-UiDump([string]$Name) {
    $remote = "/sdcard/ota-retest-$Name.xml"
    $local = Join-Path $script:EvidenceFull "$Name.xml"
    if (-not (Test-Path -LiteralPath $script:EvidenceFull -PathType Container)) { New-Item -ItemType Directory -Force -Path $script:EvidenceFull | Out-Null }
    if (Test-Path -LiteralPath $local) { Remove-Item -LiteralPath $local -Force -ErrorAction SilentlyContinue }
    $last = ''
    for ($try = 1; $try -le 2; $try++) {
        $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'rm', '-f', $remote) -AllowFail
        $r1 = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'uiautomator', 'dump', $remote) -AllowFail
        if ($r1.ExitCode -ne 0 -or $r1.Output -notmatch 'dumped to') {
            $last = "dump exit=$($r1.ExitCode) out=$($r1.Output)"
            Start-Sleep -Milliseconds 600
            continue
        }
        if (Test-Path -LiteralPath $local) { Remove-Item -LiteralPath $local -Force -ErrorAction SilentlyContinue }
        $r2 = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'pull', $remote, $local) -AllowFail
        $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'rm', '-f', $remote) -AllowFail
        if ($r2.ExitCode -ne 0 -or -not (Test-Path -LiteralPath $local -PathType Leaf) -or ((Get-Item -LiteralPath $local).Length -le 0)) {
            $last = "pull exit=$($r2.ExitCode) out=$($r2.Output)"
            Start-Sleep -Milliseconds 600
            continue
        }
        Write-Log "UI dump: $Name.xml (size=$((Get-Item -LiteralPath $local).Length))"
        return $local
    }
    throw "STOP: uiautomator dump/pull 失败（$Name）: $last"
}

function Get-UiDoc([string]$Name) {
    $path = Save-UiDump $Name
    [xml]$doc = [System.IO.File]::ReadAllText($path, $script:Utf8NoBom)
    return , $doc
}

function Get-UiNodes($Doc, [string]$Pattern) {
    $out = @()
    foreach ($n in @($Doc.SelectNodes('//node'))) {
        $t = [string]$n.GetAttribute('text')
        $d = [string]$n.GetAttribute('content-desc')
        $r = [string]$n.GetAttribute('resource-id')
        if (($t + ' ' + $d + ' ' + $r) -match $Pattern) { $out += $n }
    }
    return $out
}

function Get-Bounds($Node) {
    if ($null -eq $Node -or -not ($Node -is [System.Xml.XmlElement])) { return $null }
    $b = [string]$Node.GetAttribute('bounds')
    if ($b -match '^\[(\d+),(\d+)\]\[(\d+),(\d+)\]$') {
        $l = [int]$Matches[1]; $t = [int]$Matches[2]; $r = [int]$Matches[3]; $bt = [int]$Matches[4]
        if ($r -le $l -or $bt -le $t) { return $null }
        return @{ Left = $l; Top = $t; Right = $r; Bottom = $bt }
    }
    return $null
}

function Get-ClickableSelfOrAncestor($Node) {
    $cur = $Node
    for ($depth = 0; $depth -lt 8 -and $null -ne $cur; $depth++) {
        if (-not ($cur -is [System.Xml.XmlElement])) { break }
        $clk = [string]$cur.GetAttribute('clickable')
        $cls = [string]$cur.GetAttribute('class')
        if ($clk -eq 'true' -or $cls -match 'Button$') {
            if ($null -ne (Get-Bounds $cur)) { return $cur }
        }
        $cur = $cur.ParentNode
    }
    return $null
}

# 只匹配真正登录/认证界面（密码输入框、明确账号/密码/验证码文案、华为账号登录包），不对普通“密码/华为账号”菜单误停
function Assert-NoAuthPrompt($Doc, [string]$Context) {
    foreach ($n in @($Doc.SelectNodes('//node'))) {
        $cls = [string]$n.GetAttribute('class')
        $pwd = [string]$n.GetAttribute('password')
        $t = (([string]$n.GetAttribute('text')) + ' ' + ([string]$n.GetAttribute('content-desc'))).Trim()
        $rid = [string]$n.GetAttribute('resource-id')
        $pkg = [string]$n.GetAttribute('package')
        if ($cls -match 'EditText' -and ($pwd -eq 'true' -or $t -match '密码|password' -or $rid -match 'password|pwd')) {
            throw "STOP: $Context 出现密码输入框（text='$t' rid='$rid'）；按规则不尝试密码"
        }
        if ($t -match '华为账号.*登录|登录.*华为账号|华为帐号.*登录|华为账号.*密码|华为帐号.*密码|请输入密码|输入密码|帐号登录|账号登录|验证码登录|获取验证码') {
            throw "STOP: $Context 出现明确账号/密码/验证码文案（text='$t'）；按规则停止"
        }
        if ($pkg -match 'com\.huawei\.hwid|com\.huawei\.id|com\.huawei\.hms' -and $t -match '登录|密码|账号|帐号') {
            throw "STOP: $Context 出现华为账号登录页面（pkg=$pkg text='$t'）；按规则停止"
        }
    }
}

function Tap-Node($Node) {
    $target = Get-ClickableSelfOrAncestor $Node
    if ($null -eq $target) { throw 'STOP: 目标节点不是可点击控件且无可点击祖先，拒绝盲点' }
    $b = Get-Bounds $target
    if ($null -eq $b) { throw 'STOP: 点击目标 bounds 非法，拒绝盲点' }
    $null = Assert-Unlocked 'Tap-Node'
    $x = [int](($b.Left + $b.Right) / 2)
    $y = [int](($b.Top + $b.Bottom) / 2)
    Write-Log "tap ($x,$y) bounds=[$($b.Left),$($b.Top)][$($b.Right),$($b.Bottom)]"
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'input', 'tap', [string]$x, [string]$y)
    Start-Sleep -Seconds $WaitSec
}

# 只返回“文本精确匹配且自身或祖先可点击”的按钮节点，按可点击目标 bounds 去重
function Find-ClickableButtonsByText($Doc, [string]$Pattern, [string]$Package = '') {
    $out = @()
    $seen = @{}
    foreach ($n in @($Doc.SelectNodes('//node'))) {
        if ($Package -and ([string]$n.GetAttribute('package') -ne $Package)) { continue }
        $t = (([string]$n.GetAttribute('text')) + ' ' + ([string]$n.GetAttribute('content-desc'))).Trim()
        if ($t -eq '') { continue }
        if ($t -notmatch $Pattern) { continue }
        $target = Get-ClickableSelfOrAncestor $n
        if ($null -eq $target) { continue }
        $tb = [string]$target.GetAttribute('bounds')
        if (-not $seen.ContainsKey($tb)) { $seen[$tb] = $true; $out += $target }
    }
    return $out
}

function Wait-AndClickButton([string]$Pattern, [string]$Tag, [string]$Package = '', [int]$Tries = 8) {
    for ($i = 1; $i -le $Tries; $i++) {
        $null = Assert-Unlocked $Tag
        $doc = Get-UiDoc "$Tag-try$i"
        Assert-NoAuthPrompt $doc $Tag
        $btns = @(Find-ClickableButtonsByText $doc $Pattern $Package)
        if ($btns.Count -eq 1) { Tap-Node $btns[0]; return $doc }
        if ($btns.Count -gt 1) { throw "STOP: $Tag 匹配到多个可点击按钮($($btns.Count))，不盲点" }
        Start-Sleep -Seconds 1
    }
    throw "STOP: $Tag 未找到可点击按钮（精确文本 [$Pattern]）"
}

function Tap-NavigationLabel([string]$Pattern, [string]$Tag, [int]$Tries = 6) {
    for ($i = 1; $i -le $Tries; $i++) {
        $null = Assert-Unlocked $Tag
        $doc = Get-UiDoc "$Tag-try$i"
        Assert-NoAuthPrompt $doc $Tag
        $hits = @(Get-UiNodes $doc $Pattern)
        $targets = @()
        $seen = @{}
        foreach ($h in $hits) {
            $t = Get-ClickableSelfOrAncestor $h
            if ($null -eq $t) { continue }
            $tb = [string]$t.GetAttribute('bounds')
            if (-not $seen.ContainsKey($tb)) { $seen[$tb] = $true; $targets += $t }
        }
        if ($targets.Count -eq 1) { Tap-Node $targets[0]; return }
        if ($targets.Count -gt 1) { throw "STOP: $Tag 标签 [$Pattern] 命中多个可点击目标($($targets.Count))，不盲点" }
        Start-Sleep -Seconds 1
    }
    throw "STOP: $Tag 未找到可点击标签 [$Pattern]，不猜测路径"
}

# 标签绑定开关：标签节点必须唯一；在同一垂直区域（上下各 14px 容差）找 checkable/Switch/CheckBox，
# 按可点击目标 bounds 归并（同一控件的容器/子节点算一组）；必须恰好 1 组，否则 STOP。
function Find-LabeledSwitch($Doc, [string[]]$LabelPatterns, [string]$Package = '') {
    $allNodes = @($Doc.SelectNodes('//node'))
    $lastErr = ''
    foreach ($pat in $LabelPatterns) {
        try {
            $labels = @()
            foreach ($n in $allNodes) {
                if ($Package -and ([string]$n.GetAttribute('package') -ne $Package)) { continue }
                $t = ([string]$n.GetAttribute('text')).Trim()
                $d = ([string]$n.GetAttribute('content-desc')).Trim()
                if ($t -ne '' -and $t -match $pat) { $labels += $n }
                elseif ($d -ne '' -and $d -match $pat) { $labels += $n }
            }
            if ($labels.Count -ne 1) { $lastErr = "label[$pat] count=$($labels.Count)"; continue }
            $lb = Get-Bounds $labels[0]
            if ($null -eq $lb) { $lastErr = "label[$pat] bounds invalid"; continue }
            $pad = 14
            $cands = @()
            foreach ($n in $allNodes) {
                if ($Package -and ([string]$n.GetAttribute('package') -ne $Package)) { continue }
                $cls = [string]$n.GetAttribute('class')
                $chk = [string]$n.GetAttribute('checkable')
                if (-not ($chk -eq 'true' -or $cls -match 'Switch|ToggleButton|CheckBox')) { continue }
                $nb = Get-Bounds $n
                if ($null -eq $nb) { continue }
                $vOverlap = -not ($nb.Bottom -lt ($lb.Top - $pad) -or $nb.Top -gt ($lb.Bottom + $pad))
                if ($vOverlap) { $cands += $n }
            }
            if ($cands.Count -lt 1) { $lastErr = "label[$pat] no checkable/Switch/CheckBox in same vertical band"; continue }
            $groups = @{}
            foreach ($c in $cands) {
                $target = Get-ClickableSelfOrAncestor $c
                if ($null -eq $target) { $target = $c }
                $tb = [string]$target.GetAttribute('bounds')
                if (-not $groups.ContainsKey($tb)) { $groups[$tb] = @{ Tap = $target; Nodes = @($c) } }
                else { $groups[$tb].Nodes += $c }
            }
            if ($groups.Count -ne 1) { $lastErr = "label[$pat] distinct clickable controls=$($groups.Count)"; continue }
            $g = @($groups.Values)[0]
            $stateNode = $g.Nodes[0]
            foreach ($n in $g.Nodes) {
                $cls = [string]$n.GetAttribute('class')
                if ($cls -match 'CheckBox|Switch|ToggleButton') { $stateNode = $n; break }
            }
            $checkedRaw = [string]$stateNode.GetAttribute('checked')
            $state = $null
            if ($checkedRaw -eq 'true') { $state = $true }
            elseif ($checkedRaw -eq 'false') { $state = $false }
            else {
                # 容器节点无 checked 时，从同组任一节点找 checked
                foreach ($n in $g.Nodes) {
                    $cr = [string]$n.GetAttribute('checked')
                    if ($cr -eq 'true') { $state = $true; $stateNode = $n; break }
                    if ($cr -eq 'false') { $state = $false; $stateNode = $n; break }
                }
            }
            if ($null -eq $state) { $lastErr = "label[$pat] switch has no checked state"; continue }
            return [pscustomobject]@{ Label = $labels[0]; TapNode = $g.Tap; StateNode = $stateNode; State = $state; LabelPattern = $pat }
        } catch {
            $lastErr = $_.Exception.Message
        }
    }
    throw "STOP: 未唯一找到与标签绑定的开关（patterns=$($LabelPatterns -join '|')）：$lastErr"
}

# ============================ 纯净模式 ============================
function Find-PureModeUi([string]$Tag) {
    $null = Assert-Unlocked "$Tag-puremode"
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'am', 'start', '-a', 'android.settings.SETTINGS')
    Start-Sleep -Seconds $WaitSec
    $doc = Get-UiDoc "$Tag-settings"
    Assert-NoAuthPrompt $doc $Tag
    if (@(Get-UiNodes $doc '纯净模式').Count -eq 0) {
        $sys = @(Get-UiNodes $doc '系统和更新|系统与更新')
        if ($sys.Count -gt 0) {
            Tap-Node $sys[0]
            $doc = Get-UiDoc "$Tag-settings-sys"
            Assert-NoAuthPrompt $doc $Tag
        }
    }
    $hits = @(Get-UiNodes $doc '纯净模式')
    if ($hits.Count -lt 1) {
        throw 'STOP: 在设置 UI dump 中未找到“纯净模式”（不猜测菜单路径）；请人工确认实际菜单并回报'
    }
    $targets = @()
    $seen = @{}
    foreach ($h in $hits) {
        $t = Get-ClickableSelfOrAncestor $h
        if ($null -eq $t) { continue }
        $tb = [string]$t.GetAttribute('bounds')
        if (-not $seen.ContainsKey($tb)) { $seen[$tb] = $true; $targets += $t }
    }
    if ($targets.Count -ne 1) { throw "STOP: [纯净模式] 入口可点击目标不唯一（$($targets.Count)），不盲点" }
    Tap-Node $targets[0]
    $doc2 = Get-UiDoc "$Tag-puremode"
    Assert-NoAuthPrompt $doc2 $Tag
    if (@(Get-UiNodes $doc2 '纯净模式|增强防护').Count -eq 0) {
        throw 'STOP: 点击纯净模式后页面未出现“纯净模式/增强防护”文本，不猜测路径'
    }
    $sw = Find-LabeledSwitch $doc2 @('^增强防护', '^纯净模式') ''
    return [pscustomobject]@{ Doc = $doc2; Switch = $sw }
}

function Get-PureModeStateWithEvidence([string]$Tag) {
    $page = Find-PureModeUi $Tag
    Assert-NoAuthPrompt $page.Doc $Tag
    Write-Log "纯净模式增强防护状态($Tag)=$(if ($page.Switch.State) { 'ON' } else { 'OFF' }) [label=$($page.Switch.LabelPattern)]"
    return [bool]$page.Switch.State
}

function Set-PureModeState([bool]$WantOn, [string]$Tag) {
    $page = Find-PureModeUi "$Tag-before"
    $sw = $page.Switch
    if ($sw.State -eq $WantOn) { Write-Log "纯净模式已是目标状态($WantOn)，无需切换"; return $WantOn }
    # 发出切换动作前先标记 touched（确保任何异常都会尝试恢复）
    $script:PureModeTouched = $true
    Tap-Node $sw.TapNode
    Start-Sleep -Seconds 1
    $doc2 = Get-UiDoc "$Tag-aftertap"
    Assert-NoAuthPrompt $doc2 "$Tag-aftertap"
    $confirmPatterns = @('^仍要关闭$', '^关闭纯净模式$', '^关闭$', '^确定$')
    if ($WantOn) { $confirmPatterns = @('^仍要开启$', '^开启纯净模式$', '^开启$', '^确定$') }
    foreach ($cp in $confirmPatterns) {
        $btns = @(Find-ClickableButtonsByText $doc2 $cp '')
        if ($btns.Count -eq 1) { Tap-Node $btns[0]; Start-Sleep -Seconds 1; break }
        if ($btns.Count -gt 1) { throw "STOP: 纯净模式确认弹窗匹配多个按钮 [$cp]，不盲点" }
    }
    # 确认后校验：先看当前 dump，找不到纯净模式页再重新打开
    $doc3 = Get-UiDoc "$Tag-verify"
    Assert-NoAuthPrompt $doc3 "$Tag-verify"
    $sw3 = $null
    try { $sw3 = Find-LabeledSwitch $doc3 @('^增强防护', '^纯净模式') '' } catch { }
    if ($null -eq $sw3) {
        $page3 = Find-PureModeUi "$Tag-reopen"
        $sw3 = $page3.Switch
    }
    if ($sw3.State -ne $WantOn) { throw "STOP: 纯净模式状态未达到目标（want=$WantOn now=$($sw3.State)），停止；不改其它设置" }
    Write-Log "纯净模式切换成功: $(if ($WantOn) { 'ON' } else { 'OFF' })"
    return [bool]$sw3.State
}

function Restore-PureModeIfNeeded {
    if (-not ($script:PureModeTouched -and $script:PureModeOriginal -eq $true)) { return $true }
    Write-Log '恢复纯净模式增强防护到关闭前状态 ON'
    try {
        $null = Set-PureModeState $true '98-puremode-restore'
        $null = Save-Screenshot '98-puremode-restored'
        $null = Save-UiDump '98-puremode-restored'
        Save-TextEvidence '98-puremode-restore-result.txt' 'PUREMODE_RESTORE=PASS (restored ON)'
        $script:PureModeTouched = $false
        return $true
    } catch {
        Write-Log "PUREMODE_RESTORE=FAIL: $($_.Exception.Message)；需人工恢复纯净模式增强防护为 ON" 'FAIL'
        try { $null = Save-Screenshot '98-puremode-restore-fail' -AllowFail } catch { }
        try { Save-TextEvidence '98-puremode-restore-result.txt' ("PUREMODE_RESTORE=FAIL`n" + $_.Exception.Message + "`n需人工恢复纯净模式增强防护为 ON") } catch { }
        return $false
    }
}

# ============================ APP / OTA ============================
function Save-Logcat([string]$Name) {
    $r = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'logcat', '-d', '-t', '4000') -AllowFail
    Save-TextEvidence "$Name.txt" $r.Output
}

function Get-InstalledVersion {
    $r = Invoke-AdbShell "dumpsys package $($script:Package) | grep -E 'versionName=|versionCode=' | head -n 4" -AllowFail
    $vn = ''
    $vc = ''
    if ($r.Output -match 'versionName=([^\s]+)') { $vn = $Matches[1] }
    if ($r.Output -match 'versionCode=(\d+)') { $vc = $Matches[1] }
    return @{ Version = $vn; Code = $vc; Raw = $r.Output }
}

function Ensure-Baseline {
    $v = Get-InstalledVersion
    if ($v.Version -eq $script:BaseVersion -and $v.Code -eq $script:BaseCode) {
        Write-Log '设备已是 5.4.0/5040000 基线'
        return
    }
    Write-Log "安装/回退到 5.4.0 基线（adb install -r -d；不卸载 APP）当前=$($v.Version)/$($v.Code)"
    $r = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'install', '-r', '-d', $script:BaselineApk) -AllowFail
    Write-Log "install 输出: $($r.Output -replace "`r?`n", ' | ')"
    if ($r.ExitCode -ne 0 -or $r.Output -notmatch 'Success') {
        throw 'STOP: 5.4.0 基线安装失败；按规则不自动卸载 APP、不继续改设备；请人工评估并记录是否需重装基线'
    }
    $v2 = Get-InstalledVersion
    if ($v2.Version -ne $script:BaseVersion -or $v2.Code -ne $script:BaseCode) {
        throw "STOP: 安装后版本仍为 $($v2.Version)/$($v2.Code)（需 5.4.0/5040000）"
    }
    Write-Log '基线安装完成: 5.4.0/5040000'
}

function Start-App {
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'monkey', '-p', $script:Package, '-c', 'android.intent.category.LAUNCHER', '1')
    Start-Sleep -Seconds 3
}

function Set-BetaOn {
    $doc = Get-UiDoc '12-about-beta'
    Assert-NoAuthPrompt $doc '12-about-beta'
    $sw = Find-LabeledSwitch $doc @('^Beta 渠道$') $script:Package
    Write-Log "Beta 渠道 before checked=$($sw.State)"
    Save-TextEvidence '12-beta-before.txt' "Beta 渠道 checked=$($sw.State)"
    if ($sw.State -eq $true) { return }
    Tap-Node $sw.TapNode
    Start-Sleep -Seconds 1
    $doc2 = Get-UiDoc '12-about-beta-after'
    Assert-NoAuthPrompt $doc2 '12-about-beta-after'
    $sw2 = Find-LabeledSwitch $doc2 @('^Beta 渠道$') $script:Package
    Write-Log "Beta 渠道 after checked=$($sw2.State)"
    Save-TextEvidence '12-beta-after.txt' "Beta 渠道 checked=$($sw2.State)"
    if ($sw2.State -ne $true) { throw 'STOP: Beta 渠道开启后状态未变为 checked=true' }
}

function Enable-UnknownSourcesPage([string]$Tag) {
    $doc = Get-UiDoc $Tag
    Assert-NoAuthPrompt $doc $Tag
    $sw = Find-LabeledSwitch $doc @('^允许来自此来源的应用$', '^安装未知应用$') ''
    Write-Log "安装未知应用开关($Tag) before checked=$($sw.State)"
    if ($sw.State -eq $false) {
        # 发出切换动作前先标记 touched（独立于是否已有原状态记录）
        $script:InstallPermissionTouched = $true
        Tap-Node $sw.TapNode
        Start-Sleep -Seconds 1
        $doc2 = Get-UiDoc "$Tag-after"
        Assert-NoAuthPrompt $doc2 "$Tag-after"
        $sw2 = Find-LabeledSwitch $doc2 @('^允许来自此来源的应用$', '^安装未知应用$') ''
        Write-Log "安装未知应用开关($Tag) after checked=$($sw2.State)"
        if ($sw2.State -ne $true) { throw 'STOP: 安装未知应用开关未变为开启' }
    }
    $null = Save-Screenshot "$Tag-enabled"
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'input', 'keyevent', 'KEYCODE_BACK')
    Start-Sleep -Seconds 2
}

function Invoke-InstallerFlow {
    for ($round = 1; $round -le 14; $round++) {
        $null = Assert-Unlocked "installer-round$round"
        $v = Get-InstalledVersion
        if ($v.Version -eq $script:ExpectedTargetVersion -and $v.Code -eq $script:ExpectedTargetCode) {
            Save-TextEvidence '20-dumpsys-package-installed.txt' $v.Raw
            return $true
        }
        $doc = Get-UiDoc "18-installer-round$round"
        Assert-NoAuthPrompt $doc "18-installer-round$round"

        $continueBtns = @(Find-ClickableButtonsByText $doc '^(继续安装|安装)$' '')
        $blockedText = @(Get-UiNodes $doc '查找类似应用|取消安装')
        $pureText = @(Get-UiNodes $doc '纯净模式增强防护|纯净模式|增强防护')
        if ($blockedText.Count -gt 0 -and $continueBtns.Count -eq 0) {
            $null = Save-Screenshot '18-installer-puremode-blocked'
            throw 'STOP: 系统安装器仍被纯净模式/增强防护拦截（查找类似应用/取消安装，无可点击继续安装按钮）；恢复并回报'
        }

        # 系统“安装未知应用”授权页（设置包或安全中心）
        $permHits = @(Get-UiNodes $doc '允许来自此来源的应用|安装未知应用')
        if ($permHits.Count -gt 0 -and $continueBtns.Count -eq 0) {
            Enable-UnknownSourcesPage "17d-unknown-sources-r$round"
            continue
        }

        # APP 权限引导弹窗：“去授权”
        $grantBtns = @(Find-ClickableButtonsByText $doc '^去授权$' $script:Package)
        if ($grantBtns.Count -eq 1) {
            Tap-Node $grantBtns[0]
            Start-Sleep -Seconds 2
            continue
        }

        # About 页“安装”按钮回退（APP 自动拉起失败时）
        $aboutInstall = @(Find-ClickableButtonsByText $doc '^安装$' $script:Package)
        if ($aboutInstall.Count -eq 1 -and @(Get-UiNodes $doc '安装包已下载|SHA-256 校验通过|安装包已就绪').Count -gt 0) {
            Tap-Node $aboutInstall[0]
            Start-Sleep -Seconds 2
            continue
        }

        # 系统安装器按钮：精确文本 + 可点击节点（排除“安装来源…”等非按钮文本）
        if ($continueBtns.Count -gt 1) { throw "STOP: 安装器匹配到多个可点击按钮（继续安装/安装）($($continueBtns.Count))，不盲点" }
        if ($continueBtns.Count -eq 1) {
            Tap-Node $continueBtns[0]
            $null = Save-Screenshot "19-installer-round$round-clicked"
            Start-Sleep -Seconds 2
            continue
        }
        Start-Sleep -Seconds 2
    }
    throw 'STOP: 系统安装器流程超时未确认安装完成'
}

function Invoke-FinalCleanup([int]$CurrentExit) {
    $code = $CurrentExit
    # 1) 恢复纯净模式原状态（先于 APP 清理；失败会明确记录）
    $pureOk = Restore-PureModeIfNeeded
    if (-not $pureOk) { $code = 2 }
    # 2) APP 清理：force-stop → pm clear → HOME（尽力而为；不卸载）
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'am', 'force-stop', $script:Package) -AllowFail
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'pm', 'clear', $script:Package) -AllowFail
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'input', 'keyevent', 'KEYCODE_HOME') -AllowFail
    Start-Sleep -Seconds 1
    # 3) 还原“安装未知应用”权限到动作前记录的原状态
    $permOk = Restore-InstallPermissionIfNeeded
    if (-not $permOk) { if ($code -eq 0) { $code = 5 } }
    $apFinal = Get-InstallPermissionState
    Save-TextEvidence '23-appops-install-unknown-final.txt' ("mode=$($apFinal.Mode)`n" + $apFinal.Raw)
    # 4) reverse --list 必须为空（不删除/不 --remove-all）
    $revFinal = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'reverse', '--list') -AllowFail
    Save-TextEvidence '24-adb-reverse-list.txt' $revFinal.Output
    if ($revFinal.Output.Trim() -ne '') {
        Write-Log "WARN: 收尾时 adb reverse --list 非空（未删除/未 --remove-all，请人工确认）: $($revFinal.Output)" 'WARN'
        if ($code -eq 0) { $code = 4 }
    } else {
        Write-Log 'adb reverse --list 为空'
    }
    # 5) 最终版本与截图
    $vFinal = Get-InstalledVersion
    Save-TextEvidence '25-final-version.txt' $vFinal.Raw
    if ($vFinal.Version -ne $script:ExpectedTargetVersion -or $vFinal.Code -ne $script:ExpectedTargetCode) {
        Write-Log "收尾核对：设备版本=$($vFinal.Version)/$($vFinal.Code)（非目标 $($script:ExpectedTargetVersion)/$($script:ExpectedTargetCode)）" 'FAIL'
        if ($code -eq 0) { $code = 1 }
    } else {
        Write-Log "收尾核对：设备版本=$($vFinal.Version)/$($vFinal.Code)，APP 已清数据保留，不卸载"
    }
    try { $null = Save-Screenshot '25-final-home' -AllowFail } catch { }
    return $code
}

# ============================ 主流程 ============================
Show-Plan

if (-not $Execute) {
    Write-Host 'MODE=DRY-RUN（默认：只读预检 + 打印步骤；未修改设备）'
    try {
        $pf = Invoke-Preflight
        if ($pf.Ok) {
            Write-Host 'PRECHECK=PASS'
            Write-Host 'DRY-RUN 完成：未修改任何设备设置；真正执行需 LB 批准后加 -Execute -ApprovedByLB -ApprovalRef <记录>。'
            exit 0
        }
        Write-Host "PRECHECK=FAIL reason=$($pf.Reason)"
        exit 2
    } catch {
        Write-Host "PRECHECK=FAIL reason=$($_.Exception.Message)"
        exit 2
    }
}

# ---- 真正执行入口：LB 批准 + 二次确认（默认关闭） ----
$exitCode = 0
try {
    if ($Serial -ne $script:FixedSerial) { throw 'BLOCKED: -Serial 不允许覆盖 CH-A 固定 serial' }
    if (-not $ApprovedByLB) {
        throw 'BLOCKED: -Execute 必须依赖 LB 明确批准（请加 -ApprovedByLB 并填 -ApprovalRef <批准记录>）'
    }
    if (-not $ApprovalRef -or $ApprovalRef.Trim() -eq '') {
        throw 'BLOCKED: 缺少 -ApprovalRef（LB 批准记录编号/来源）'
    }
    New-Item -ItemType Directory -Force -Path $script:EvidenceFull | Out-Null
    $script:Executing = $true
    Write-Log "EXECUTE START serial=$($script:Serial) approvalRef=$ApprovalRef"
    $answer = Read-Host "二次确认：输入 $($script:ConfirmPhrase) 继续，其它输入即中止"
    if ($answer -cne $script:ConfirmPhrase) {
        Write-Log '二次确认未通过（大小写敏感）：ABORT' 'ABORT'
        exit 3
    }
    # 清理旧 dump XML，防止 pull 失败/重跑时复用旧 XML
    $oldXml = @(Get-ChildItem -LiteralPath $script:EvidenceFull -Filter '*.xml' -File -ErrorAction SilentlyContinue)
    foreach ($x in $oldXml) { Remove-Item -LiteralPath $x.FullName -Force -ErrorAction SilentlyContinue }
    Write-Log "已清理旧 dump XML: $($oldXml.Count) 个"

    $pf = Invoke-Preflight
    if (-not $pf.Ok) { throw "PRECHECK=FAIL: $($pf.Reason)" }
    $null = Assert-Unlocked 'execute-start'

    # 记录“安装未知应用”权限原状态（修改前）
    $ap0 = Get-InstallPermissionState
    $script:InstallPermOriginal = $ap0.Mode
    Save-TextEvidence '00-appops-install-unknown-original.txt' ("mode=$($ap0.Mode)`n" + $ap0.Raw)
    Write-Log "安装未知应用权限原状态: $($ap0.Mode)"

    # --- 01/02/03 纯净模式 ---
    $pureBefore = Get-PureModeStateWithEvidence '01-puremode-before'
    $null = Save-Screenshot '01-puremode-before'
    $script:PureModeOriginal = $pureBefore
    if ($pureBefore -eq $true) {
        $null = Set-PureModeState $false '02-puremode-off'
        $null = Save-Screenshot '02-puremode-off'
        $verifyOff = Get-PureModeStateWithEvidence '02b-puremode-off-verify'
        if ($verifyOff -ne $false) { throw 'STOP: 关闭后状态校验不是 OFF' }
    } else {
        Write-Log '纯净模式增强防护原本已关闭：记录后直接继续（收尾保持关闭=原状态）'
    }

    # --- 04 基线 5.4.0 ---
    $null = Assert-Unlocked 'before-baseline'
    Ensure-Baseline
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'am', 'force-stop', $script:Package) -AllowFail
    $null = Invoke-Adb -AdbArgs @('-s', $script:Serial, 'shell', 'pm', 'clear', $script:Package) -AllowFail
    Start-App
    $null = Save-Screenshot '03-app-launched'

    # --- 05 我的 → 关于 → Beta（标签绑定唯一开关）→ 检查更新 ---
    $null = Assert-Unlocked 'before-navigation'
    Tap-NavigationLabel '^我的$' '10-tab-me'
    Tap-NavigationLabel '^关于$' '11-tab-about'
    Set-BetaOn
    $null = Save-Screenshot '12-beta-on'
    $null = Wait-AndClickButton '^检查更新$' '13-check-update' $script:Package
    $foundNew = $false
    for ($i = 1; $i -le 10; $i++) {
        Start-Sleep -Seconds 1
        $null = Assert-Unlocked '14-new-version'
        $dlg = Get-UiDoc "14-new-version-try$i"
        Assert-NoAuthPrompt $dlg '14-new-version'
        if (@(Get-UiNodes $dlg '发现新版本|v5\.4\.1').Count -gt 0) { $foundNew = $true; break }
    }
    if (-not $foundNew) { throw 'STOP: 未出现“发现新版本 v5.4.1”弹窗（可能网络/清单/版本不满足），停止' }
    $null = Save-Screenshot '14-new-version-dialog'

    # --- 06 下载并安装（精确按钮）→ 三选一状态 ---
    $null = Wait-AndClickButton '^下载并安装$' '15-download' $script:Package
    $stage = ''
    for ($i = 1; $i -le 90; $i++) {
        Start-Sleep -Seconds 2
        $null = Assert-Unlocked '16-download-wait'
        $sf = Get-ScreenAndFocus
        if ($sf.FocusPackage -match 'packageinstaller|installer|permissioncontroller|com\.android\.settings') {
            $stage = 'system-ui'
            break
        }
        $doc = Get-UiDoc "16-download-wait$i"
        Assert-NoAuthPrompt $doc '16-download-wait'
        if (@(Get-UiNodes $doc '继续安装|查找类似应用|允许来自此来源的应用|安装未知应用|去授权').Count -gt 0) {
            $stage = 'ui'
            break
        }
        $aboutInstall = @(Find-ClickableButtonsByText $doc '^安装$' $script:Package)
        if ($aboutInstall.Count -eq 1 -and @(Get-UiNodes $doc '安装包已下载|SHA-256 校验通过|安装包已就绪').Count -gt 0) {
            $stage = 'about-install'
            break
        }
    }
    if (-not $stage) { throw 'STOP: 下载/校验后未出现 About 安装按钮、权限页或系统安装器（超时）；不点安装' }
    $null = Save-Screenshot '16-download-stage'

    # --- 07 系统安装器/权限页/关于页安装按钮 → 继续安装 ---
    $null = Invoke-InstallerFlow

    # --- 08 安装后启动、截图、logcat ---
    $null = Assert-Unlocked 'after-install'
    Start-App
    Start-Sleep -Seconds 2
    $focusAfter = Get-ScreenAndFocus
    Save-TextEvidence '21-focus-after-install.txt' "$($focusAfter.PowerRaw)`n$($focusAfter.WindowRaw)"
    $null = Save-Screenshot '21-app-after-install'
    Save-Logcat '22-logcat-ota'
    Write-Log 'OTA 重试步骤完成（收尾在 finally 执行）'
} catch {
    $exitCode = 1
    Write-Log "STOP/FAIL: $($_.Exception.Message)" 'FAIL'
    if ($script:Executing) {
        try { $null = Save-Screenshot '99-fail-screen' -AllowFail } catch { }
        try { Save-Logcat '99-fail-logcat' } catch { }
        try { Save-TextEvidence '99-fail-reason.txt' $_.Exception.Message } catch { }
    }
} finally {
    if ($script:Executing) {
        try { $exitCode = Invoke-FinalCleanup $exitCode } catch { Write-Log "收尾异常: $($_.Exception.Message)" 'FAIL'; if ($exitCode -eq 0) { $exitCode = 1 } }
        try { Save-Logcat '99-final-logcat' } catch { }
        if ($exitCode -eq 0) { Write-Log 'RESULT=PASS' 'RESULT' }
        else { Write-Log "RESULT=FAIL exit=$exitCode" 'RESULT' }
        Write-Log "EXECUTE END exit=$exitCode"
    }
}
exit $exitCode
