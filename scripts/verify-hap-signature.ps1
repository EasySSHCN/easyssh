# verify-hap-signature.ps1 — 鸿蒙 HAP 发版前置验签（2026-12-13 立）
#
# 背景：2026-12-13 发现线上 5.3.4 与本地 5.3.10 的 HAP 都是 debug profile（叶子证书 Subject 含 ",Development"
#       且 profile 带 device-ids 白名单）⇒ 普通设备装不上，而这条从 12-10 起一直没被发现。
#       根因不是"判断失误"，是**发布流程里没有"验签"这一步**。
#
# 判据（机器可读）：profile.type 必须 = release；debug 一律 STOP（不得发布）。
# 输出：HAP-SIGN-RESULT=PASS|FAIL，FAIL 时非零退出。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File scripts\verify-hap-signature.ps1 -Hap dist\release\EasySSH-harmony-5.3.10.hap
#   -AllowDebug 仅用于本地调试包自检（此时输出 PASS-DEBUG 并把 profile 打出，但仍非零退出，防止被脚本误用）

param(
    [Parameter(Mandatory = $true)][string]$Hap,
    [string]$JavaHome = 'C:\Users\ZhenAn\Java\jdk1.8.0_392',
    [string]$DevEcoSdk = 'C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\toolchains\lib',
    [switch]$AllowDebug
)

$ErrorActionPreference = 'Stop'

function Out-Fail([string]$msg) { Write-Output ("HAP-SIGN-RESULT=FAIL reason=" + $msg); exit 1 }

if (-not (Test-Path $Hap)) { Out-Fail "hap_not_found:$Hap" }
$hapPath = (Resolve-Path $Hap).Path
$java = Join-Path $JavaHome 'bin\java.exe'
if (-not (Test-Path $java)) { Out-Fail "java_not_found:$java" }
$signJar = Join-Path $DevEcoSdk 'hap-sign-tool.jar'
if (-not (Test-Path $signJar)) { Out-Fail "hap_sign_tool_not_found:$signJar" }

$work = Join-Path $env:TEMP ('hapsig-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work -Force | Out-Null
$chain = Join-Path $work 'chain.cer'
$profile = Join-Path $work 'profile.p7b'
$log = Join-Path $work 'verify.log'

try {
    # 直接用调用运算符（每个参数独立传，避免 Start-Process 对含空格路径的引号处理问题）
    # 注意：java 会把日志写 stderr，在 $ErrorActionPreference='Stop' 下会被当终止错误 → 临时降为 Continue
    $verifyArgs = @('-jar', $signJar, 'verify-app', '-inFile', $hapPath, '-outCertChain', $chain, '-outProfile', $profile)
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $text = (& $java @verifyArgs *>&1 | Out-String)
        $rc = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $verified = ($text -match 'verify:\s*Verify success')

    $type = ''
    $m = [regex]::Match([string]$text, 'profile type is:\s*(\w+)')
    if ($m.Success) { $type = $m.Groups[1].Value.ToLower() }
    $verified = ([string]$text) -match 'verify:\s*Verify success'

    Write-Output ("  hap=" + $hapPath)
    Write-Output ("  verify_exit=" + $rc + " verify_success=" + $verified + " profile_type=" + $(if ($type) { $type } else { 'unknown' }))

    # 叶子证书 Subject（debug 证书含 ",Development"）
    $leaf = ''
    if (Test-Path $chain) {
        $kt = Join-Path $JavaHome 'bin\keytool.exe'
        $old = $env:JAVA_TOOL_OPTIONS
        $env:JAVA_TOOL_OPTIONS = '-Duser.language=en -Duser.country=US'
        $prevEap2 = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'   # keytool 会往 stderr 打 "Picked up JAVA_TOOL_OPTIONS"
        try {
            $ktOut = & $kt -printcert -file $chain 2>&1
        } finally {
            $ErrorActionPreference = $prevEap2
            if ($null -eq $old) { Remove-Item Env:\JAVA_TOOL_OPTIONS -ErrorAction SilentlyContinue } else { $env:JAVA_TOOL_OPTIONS = $old }
        }
        $owners = @($ktOut | Select-String '^Owner:' | ForEach-Object { $_.Line.Trim() })
        $leaf = ($owners | Where-Object { $_ -match 'Development|Debug' } | Select-Object -First 1)
        if (-not $leaf) { $leaf = ($owners | Select-Object -Last 1) }
        Write-Output ("  leaf_owner=" + $leaf)
    } else {
        Write-Output '  leaf_owner=<cert chain 未产出>'
    }

    $isDebug = ($type -eq 'debug') -or ([string]$leaf -match ',Development')

    if (-not $verified -or $rc -ne 0) { Out-Fail "signature_verify_failed(exit=$rc)" }

    if ($isDebug) {
        if ($AllowDebug) {
            Write-Output 'HAP-SIGN-RESULT=PASS-DEBUG（仅调试包自检；debug 签名不得发布）'
            exit 2
        }
        Write-Output 'HAP-SIGN-RESULT=FAIL reason=debug_profile（普通设备装不上：device-ids 白名单）'
        exit 1
    }

    Write-Output ("HAP-SIGN-RESULT=PASS profile_type=" + $type)
    exit 0
} finally {
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
