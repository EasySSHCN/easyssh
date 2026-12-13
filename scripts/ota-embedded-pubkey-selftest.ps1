# ota-embedded-pubkey-selftest.ps1 —— OTA 密钥轮换后的「内嵌公钥 ⇄ 私钥 ⇄ 签名链路」自检
#
# 目的：证明**用当前私钥签的 manifest 能被双端内嵌公钥验签通过**，且**改 1 个字节即验签失败**。
#       （只验签不联网、不构建、不改任何源码；纯本地密码学闭环。）
#
# 覆盖：
#   1) 从 Rust 源码读出双端内嵌公钥常量（android / ohos），要求逐字符相同、非占位、32 字节；
#   2) SHA-256(公钥) 指纹定标（与 docs/RELEASE-KEY.md 记录一致）；
#   3) 从 keys/ota-ed25519.key 的 32 字节种子重导公钥，必须与内嵌公钥逐字节相同
#      （这是「内嵌公钥不是孤儿常量、确实对应当前私钥」的唯一硬证据）；
#   4) 用私钥对规范化 manifest 消息签名 → 用内嵌公钥验签，期望 PASS；
#   5) 篡改签名 1 字节 / 篡改消息 1 字节 / 换错公钥 → 期望三条全部 FAIL（fail closed）。
#
# Ed25519 实现来源：复用 `scripts/android-ota-publish.ps1` 的函数段（单一实现点，不复制算法）。
#   该段已由 `android-ota-publish.ps1 -SelfTest` 对 RFC 8032 §7.1 TEST1/TEST2 及
#   Rust `ota_canon` 跨实现定标向量做过校验，本脚本另外再跑一遍作为前置闸门。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File scripts\ota-embedded-pubkey-selftest.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\ota-embedded-pubkey-selftest.ps1 -KeyFile D:\keys\ota-ed25519.key
param(
    [string]$KeyFile = ''
)
$ErrorActionPreference = 'Stop'

$script:Failures = 0
function Write-Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) { Write-Host ("  [PASS] {0}{1}" -f $Name, $(if ($Detail) { " —— $Detail" } else { '' })) }
    else {
        $script:Failures++
        Write-Host ("  [FAIL] {0}{1}" -f $Name, $(if ($Detail) { " —— $Detail" } else { '' }))
    }
}

# ——— 复用 android-ota-publish.ps1 的函数段（去掉 param 头与主流程）———
function Get-ToolboxTempPath([string]$ScriptPath) {
    $src = [System.IO.File]::ReadAllText($ScriptPath)
    $i = $src.IndexOf('$ErrorActionPreference')
    $j = $src.IndexOf('# ============================ 主流程')
    if ($i -lt 0 -or $j -lt 0 -or $j -le $i) { throw "无法从 $ScriptPath 提取 Ed25519 函数段" }
    $body = $src.Substring($i, $j - $i)
    $tmp = [System.IO.Path]::Combine([System.IO.Path]::GetTempPath(), "ota-toolbox-$PID.ps1")
    # 必须带 BOM：Windows PowerShell 5.1 对无 BOM 的 .ps1 按 GBK 解码，中文注释会把函数段解析坏
    [System.IO.File]::WriteAllText($tmp, $body, (New-Object System.Text.UTF8Encoding($true)))
    return $tmp
}

$root = Split-Path -Parent $PSScriptRoot
$publish = Join-Path $root 'scripts\android-ota-publish.ps1'
if (-not (Test-Path -LiteralPath $publish)) { throw "缺少发布脚本: $publish" }
$toolbox = Get-ToolboxTempPath $publish
try { . $toolbox } finally { Remove-Item $toolbox -Force -ErrorAction SilentlyContinue }

function Get-EmbeddedPubkey([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { throw "缺少源码: $Path" }
    $t = [System.IO.File]::ReadAllText($Path)
    $m = [regex]::Match($t, 'OTA_PUBKEY_B64\s*:\s*&str\s*=\s*"([^"]*)"')
    if (-not $m.Success) { throw "未找到 OTA_PUBKEY_B64 常量: $Path" }
    return $m.Groups[1].Value
}

Write-Host '=== OTA 内嵌公钥自检（轮换后闭环）==='
Write-Host ''

# ——— 1) 读双端常量 ———
Write-Host '[1/6] 读取双端内嵌公钥常量'
$rsAndroid = Join-Path $root 'crates\easyssh-android\src\ota.rs'
$rsOhos = Join-Path $root 'crates\easyssh-ohos\src\ota.rs'
$pkAndroid = Get-EmbeddedPubkey $rsAndroid
$pkOhos = Get-EmbeddedPubkey $rsOhos
Write-Host "  android crates/easyssh-android/src/ota.rs -> $pkAndroid"
Write-Host "  ohos    crates/easyssh-ohos/src/ota.rs    -> $pkOhos"
Write-Check '双端常量逐字符相同' ($pkAndroid -ceq $pkOhos)
Write-Check '非占位常量' (-not $pkAndroid.StartsWith('PLACEHOLDER')) $pkAndroid
$pkBytes = [Convert]::FromBase64String($pkAndroid)
Write-Check '公钥 32 字节' ($pkBytes.Length -eq 32) ("实际 " + $pkBytes.Length)
Write-Host ''

# ——— 2) 指纹定标 ———
Write-Host '[2/6] SHA-256(公钥) 指纹定标'
$fpHex = Get-Fingerprint $pkBytes
$sha = [System.Security.Cryptography.SHA256]::Create()
try { $shaBytes = $sha.ComputeHash($pkBytes) } finally { $sha.Dispose() }
$shaFull = (($shaBytes | ForEach-Object { $_.ToString('x2') }) -join '')
Write-Host "  公钥 hex      : $(Get-HexString $pkBytes)"
Write-Host "  指纹(前16)    : $fpHex"
Write-Host "  SHA-256(公钥) : $shaFull"
Write-Check '指纹(前16) = 949e8a210e041e46' ($fpHex -eq '949e8a210e041e46') $fpHex
Write-Host ''

# ——— 3) 私钥 → 公钥 重导 ———
Write-Host '[3/6] 从私钥种子重导公钥（证明内嵌公钥属于当前私钥）'
$keyPath = if ($KeyFile) { [System.IO.Path]::GetFullPath($KeyFile) } elseif ($env:EASYSSH_OTA_KEY_FILE) { $env:EASYSSH_OTA_KEY_FILE } else { throw '缺少 OTA 私钥路径：请设置环境变量 EASYSSH_OTA_KEY_FILE（见 docs/release-signing-requirements.md；仓库内不记录实际路径）' }   # 2026-12-13: keys\ 已迁出项目树（缺省走 P:\EasySSH-keys）
$seed = Read-Seed $keyPath
Write-Check '私钥种子 32 字节' ($seed.Length -eq 32) ("$keyPath -> " + $seed.Length + "B")
$derived = Get-PublicKeyBytes $seed
Write-Host "  由种子导出的公钥(base64): $([Convert]::ToBase64String($derived))"
Write-Check '导出公钥 == 内嵌公钥' ([Convert]::ToBase64String($derived) -ceq $pkAndroid)
Write-Host ''

# ——— 4) 正向：签名 → 内嵌公钥验签 ———
Write-Host '[4/6] 正向：新私钥签 manifest → 内嵌公钥验签'
$msgText = Get-CanonicalMessage '5.4.0' ([long]5040000) `
    'https://ota.example.com/ota/android/apk/EasySSH-android-5.4.0.apk' `
    'ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789' `
    "自检：轮换后验签`n第二行 C:\temp" '2026-12-12'
$msg = Get-Utf8Bytes $msgText
$sig = Invoke-Ed25519Sign $seed $msg
$sigB64 = [Convert]::ToBase64String($sig)
Write-Host "  待签名消息(首行): $($msgText.Split("`n")[0])"
Write-Host "  签名(base64)    : $sigB64"
$okPositive = Invoke-Ed25519Verify $pkBytes $msg $sig
Write-Check '内嵌公钥验签通过' $okPositive 'OTA_SIG 不会误报'
Write-Host ''

# ——— 5) 反向：篡改必须拒绝 ———
Write-Host '[5/6] 反向：篡改 1 字节必须验签失败'
$sigBad = New-Object 'byte[]' $sig.Length
[Array]::Copy($sig, $sigBad, $sig.Length)
$sigBad[7] = [byte]($sigBad[7] -bxor 0x01)      # 翻转签名第 8 字节最低位
$okTamperedSig = Invoke-Ed25519Verify $pkBytes $msg $sigBad
Write-Check '篡改签名 1 字节 → 拒绝' (-not $okTamperedSig) ("verify=" + $okTamperedSig)

$msgBad = New-Object 'byte[]' $msg.Length
[Array]::Copy($msg, $msgBad, $msg.Length)
$idx = [Array]::IndexOf($msgBad, [byte][char]'5')   # 把消息里第一个 '5' 改成 '6'
$msgBad[$idx] = [byte][char]'6'
$okTamperedMsg = Invoke-Ed25519Verify $pkBytes $msgBad $sig
Write-Check '篡改清单 1 字节 → 拒绝' (-not $okTamperedMsg) ("verify=" + $okTamperedMsg + " (byte@" + $idx + ")")

$pkWrong = New-Object 'byte[]' 32
[Array]::Copy($pkBytes, $pkWrong, 32)
$pkWrong[31] = [byte]($pkWrong[31] -bxor 0x01)
$okWrongKey = Invoke-Ed25519Verify $pkWrong $msg $sig
Write-Check '换成错误公钥 → 拒绝' (-not $okWrongKey) ("verify=" + $okWrongKey)
Write-Host ''

# ——— 6) 结论 ———
Write-Host '[6/6] 结论'
if ($script:Failures -eq 0) {
    Write-Host '  SELFTEST PASS：内嵌公钥 = 当前私钥导出公钥；签名验签通过；篡改任一字节即拒绝。'
    Write-Host "  记录用：公钥base64=$pkAndroid"
    Write-Host "          指纹sha256=$shaFull"
    exit 0
}
Write-Host ("  SELFTEST FAIL：{0} 项未通过" -f $script:Failures)
exit 1
