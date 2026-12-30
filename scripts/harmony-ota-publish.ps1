# harmony-ota-publish.ps1 —— EasySSH 鸿蒙端 OTA 发布打包（HAP + manifest.json + Ed25519 签名）
#
# 背景（YG 2026-12-10 拍板）：鸿蒙端先走【自建 OTA 兼容】（应用市场暂缓，等手续）；安卓端
# ad-ota 并行实现，两端 manifest 必须逐字段同构以便共用发布管线。
#
# ============================ manifest 契约（与安卓端完全一致） ============================
# {
#   "version":     "5.3.3",                                   // 版本名（app.json5 versionName）
#   "versionCode": 5030300,                                   // 版本号（app.json5 versionCode）
#   "url":         "https://<域名>/ota/harmony/EasySSH-5.3.3.hap",   // 指向 HAP/APK 本体
#   "sha256":      "<64 hex 小写>",                            // 安装包摘要（端侧下载后校验）
#   "notes":       "更新说明（可含换行，参与签名）",
#   "releaseDate": "2026-12-10",                              // YYYY-MM-DD
#   "signature":   "<Ed25519 64 字节签名的 base64>"            // 覆盖其余 6 个字段
# }
#
# 规范化待签名消息 ESSH-OTA-MANIFEST-V1（发布脚本 / 鸿蒙 ota.rs / 安卓 ad-ota 三端逐字节一致）：
#   ESSH-OTA-MANIFEST-V1\n
#   version=<version>\n
#   versionCode=<versionCode>\n
#   url=<url>\n
#   sha256=<sha256 小写>\n
#   notes=<notes>\n
#   releaseDate=<releaseDate>\n
# 字段顺序固定、每行以 \n 结尾（末行同样带）、UTF-8 无 BOM、无空格填充。
# 任何字段/行序变更必须递增协议常量并三端同步，否则验签一律失败。
#
# 签名实现：纯 PowerShell（System.Numerics.BigInteger）Ed25519，无 openssl/python 依赖；
# -SelfTest 跑 RFC 8032 §7.1 TEST 1 向量 + 自签自验，证明实现正确。
#
# 发布硬门禁（2026-12-19）：生成清单前强制调用 scripts\verify-hap-signature.ps1 -Hap <HapPath>，
# 仅当输出含 HAP-SIGN-RESULT=PASS profile_type=release（exit=0）才继续；debug profile/验签失败/
# 门禁脚本缺失一律终止且不产出 manifest，不提供绕过开关。
#
# 用法：
#   # 0) 实现自检（发布机首次部署跑一次）
#   powershell -ExecutionPolicy Bypass -File scripts\harmony-ota-publish.ps1 -SelfTest
#
#   # 1) 生成发布钥（一次；与安卓/桌面共用同一把）
#   powershell -ExecutionPolicy Bypass -File scripts\harmony-ota-publish.ps1 -Keygen -KeyFile D:\keys\ota-ed25519.key
#      → 把打印的「公钥(base64)」填入 crates/easyssh-ohos/src/ota.rs 的 OTA_PUBKEY_B64 并重出 so；
#        安卓 ad-ota 用同一公钥常量。
#
#   # 2) 打包发布物（HAP 路径 + 版本；其余可缺省）
#   powershell -ExecutionPolicy Bypass -File scripts\harmony-ota-publish.ps1 `
#       -Hap harmony\entry\build\default\outputs\default\entry-default-signed.hap `
#       -Version 5.3.3 -Notes "修复：网关隧道重连抖动" `
#       -BaseUrl https://ota.example.com/ota/harmony/ -OutDir dist\ota\harmony
#
#   # 3) 密钥来源优先级：-KeyFile > $env:EASYSSH_OTA_KEY_FILE > ~\.easyssh\ota-ed25519.key
#   #    私钥文件格式与桌面 essh-sign 完全相同（单行 base64 32 字节种子，允许 # 注释行），
#   #    故同一把钥可同时签桌面清单与移动端清单。
#
# 产物：<OutDir>\<hap 文件名> + <OutDir>\manifest.json（UTF-8 无 BOM），并打印上传指引。
# 注意：鸿蒙目录 /ota/harmony/ 与安卓 /ota/android/ 分开，互不覆盖。
param(
    [string]$Hap = '',
    [string]$Version = '',
    [int]$VersionCode = 0,
    [string]$Notes = '',
    [string]$NotesFile = '',
    [string]$ReleaseDate = '',
    [string]$OutDir = '',
    [string]$KeyFile = '',
    [string]$BaseUrl = 'https://ota.example.com/ota/harmony/',
    [switch]$Keygen,
    [switch]$SelfTest,
    [switch]$DumpMessage
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Numerics | Out-Null

function Get-RepoRoot {
    if ($PSScriptRoot) { return (Split-Path -Parent $PSScriptRoot) }
    return (Split-Path -Parent $MyInvocation.MyCommand.Path)
}

# ============================ 基础字节/BigInteger 工具 ============================
function Get-Sha512([byte[]]$Data) {
    $h = [System.Security.Cryptography.SHA512]::Create()
    try { return , $h.ComputeHash($Data) } finally { $h.Dispose() }
}

function Slice-Bytes([byte[]]$Src, [int]$Off, [int]$Len) {
    $out = New-Object 'byte[]' $Len
    [Array]::Copy($Src, $Off, $out, 0, $Len)
    return , $out
}

# hex → bytes（[Convert]::FromHexString 仅 .NET 5+，此处兼容 Windows PowerShell 5.1）
function Get-HexBytes([string]$Hex) {
    $hexClean = $Hex -replace '[^0-9a-fA-F]', ''
    if ($hexClean.Length % 2 -ne 0) { throw 'hex 长度必须为偶数' }
    $out = New-Object 'byte[]' ($hexClean.Length / 2)
    for ($i = 0; $i -lt $out.Length; $i++) { $out[$i] = [Convert]::ToByte($hexClean.Substring($i * 2, 2), 16) }
    return , $out
}

function Get-HexString([byte[]]$Bytes) {
    return (($Bytes | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Join-Bytes([byte[]]$A, [byte[]]$B) {
    $out = New-Object 'byte[]' ($A.Length + $B.Length)
    [Array]::Copy($A, 0, $out, 0, $A.Length)
    [Array]::Copy($B, 0, $out, $A.Length, $B.Length)
    return , $out
}

function Get-BigFromLe([byte[]]$Le) {
    # [BigInteger]::new(byte[]) 按 little-endian 两补码解释；末尾补 0 保证按无符号解释
    $unsigned = New-Object 'byte[]' ($Le.Length + 1)
    [Array]::Copy($Le, 0, $unsigned, 0, $Le.Length)
    return [System.Numerics.BigInteger]::new($unsigned)
}

function Get-LeBytes([System.Numerics.BigInteger]$V, [int]$Len = 32) {
    $raw = $V.ToByteArray()   # little-endian，尾部可能带 0x00 符号字节
    $out = New-Object 'byte[]' $Len
    $n = [Math]::Min($Len, $raw.Length)
    [Array]::Copy($raw, 0, $out, 0, $n)
    return , $out
}

# ============================ 有限域 / 曲线常量 ============================
$script:P = [System.Numerics.BigInteger]::Pow(2, 255) - 19
$script:L = [System.Numerics.BigInteger]::Pow(2, 252) + [System.Numerics.BigInteger]::Parse('27742317777372353535851937790883648493')
$script:D = $null      # d = -121665/121666 mod p
$script:BX = [System.Numerics.BigInteger]::Parse('15112221349535400772501151409588531511454012693041857206046113283949847762202')
$script:BY = [System.Numerics.BigInteger]::Parse('46316835694926478169428394003475163141307993866256225615783033603165251855960')

function Mod-P([System.Numerics.BigInteger]$V) {
    $r = $V % $script:P
    if ($r.Sign -lt 0) { $r += $script:P }
    return $r
}

function Inv-Mod([System.Numerics.BigInteger]$V) {
    # p 为素数 → a^(p-2)
    return [System.Numerics.BigInteger]::ModPow((Mod-P $V), ($script:P - 2), $script:P)
}

function Get-D {
    if ($null -eq $script:D) {
        $num = Mod-P ([System.Numerics.BigInteger]::new(-121665))
        $den = Inv-Mod ([System.Numerics.BigInteger]::new(121666))
        $script:D = Mod-P ($num * $den)
    }
    return $script:D
}

function Get-IdentityPoint { return @{ X = [System.Numerics.BigInteger]::Zero; Y = [System.Numerics.BigInteger]::One; Z = [System.Numerics.BigInteger]::One; T = [System.Numerics.BigInteger]::Zero } }

function Get-BasePoint { return @{ X = $script:BX; Y = $script:BY; Z = [System.Numerics.BigInteger]::One; T = Mod-P ($script:BX * $script:BY) } }

# 扩展坐标点加（twisted Edwards, a=-1）
function Invoke-PointAdd($P1, $P2) {
    $d2 = Mod-P ((Get-D) * 2)
    $A = Mod-P (($P1.Y - $P1.X) * ($P2.Y - $P2.X))
    $B = Mod-P (($P1.Y + $P1.X) * ($P2.Y + $P2.X))
    $C = Mod-P ($P1.T * $d2 * $P2.T)
    $Dv = Mod-P ($P1.Z * 2 * $P2.Z)
    $E = Mod-P ($B - $A)
    $F = Mod-P ($Dv - $C)
    $G = Mod-P ($Dv + $C)
    $H = Mod-P ($B + $A)
    return @{ X = (Mod-P ($E * $F)); Y = (Mod-P ($G * $H)); T = (Mod-P ($E * $H)); Z = (Mod-P ($F * $G)) }
}

# 扩展坐标点倍（dbl-2008-hwcd, a=-1）
function Invoke-PointDouble($P1) {
    $A = Mod-P ($P1.X * $P1.X)
    $B = Mod-P ($P1.Y * $P1.Y)
    $C = Mod-P (2 * $P1.Z * $P1.Z)
    $Dv = Mod-P (-1 * $A)
    $E = Mod-P ((($P1.X + $P1.Y) * ($P1.X + $P1.Y)) - $A - $B)
    $G = Mod-P ($Dv + $B)
    $F = Mod-P ($G - $C)
    $H = Mod-P ($Dv - $B)
    return @{ X = (Mod-P ($E * $F)); Y = (Mod-P ($G * $H)); T = (Mod-P ($E * $H)); Z = (Mod-P ($F * $G)) }
}

function Invoke-ScalarMult($Pt, [System.Numerics.BigInteger]$K) {
    $R = Get-IdentityPoint
    for ($i = 255; $i -ge 0; $i--) {
        $R = Invoke-PointDouble $R
        $bit = [System.Numerics.BigInteger]::op_BitwiseAnd(
            [System.Numerics.BigInteger]::op_RightShift($K, $i),
            [System.Numerics.BigInteger]::One)
        if ($bit.IsOne) { $R = Invoke-PointAdd $R $Pt }
    }
    return $R
}

function Get-EncodePoint($Pt) {
    $zi = Inv-Mod $Pt.Z
    $x = Mod-P ($Pt.X * $zi)
    $y = Mod-P ($Pt.Y * $zi)
    $bytes = Get-LeBytes $y 32
    if (($x % 2) -eq 1) { $bytes[31] = [byte]($bytes[31] -bor 0x80) }
    return , $bytes
}

# 解压点（RFC 8032 §5.1.3）
function Get-DecodePoint([byte[]]$Enc) {
    $sign = ($Enc[31] -band 0x80) -ne 0
    $yBytes = Slice-Bytes $Enc 0 32
    $yBytes[31] = [byte]($yBytes[31] -band 0x7f)
    $y = Get-BigFromLe $yBytes
    if ($y -ge $script:P) { throw 'Ed25519: 点编码 y >= p' }
    $y2 = Mod-P ($y * $y)
    $u = Mod-P ($y2 - 1)
    $v = Mod-P ((Get-D) * $y2 + 1)
    $v3 = Mod-P ($v * $v * $v)
    $v7 = Mod-P ($v3 * $v3 * $v)
    $x = Mod-P ($u * $v3 * [System.Numerics.BigInteger]::ModPow((Mod-P ($u * $v7)), (($script:P - 5) / 8), $script:P))
    $vx2 = Mod-P ($v * $x * $x)
    if ($vx2 -ne $u) {
        $sqrtM1 = [System.Numerics.BigInteger]::ModPow([System.Numerics.BigInteger]::new(2), (($script:P - 1) / 4), $script:P)
        $x = Mod-P ($x * $sqrtM1)
        $vx2 = Mod-P ($v * $x * $x)
        if ($vx2 -ne $u) { throw 'Ed25519: 点解码失败（非曲线点）' }
    }
    if ((($x % 2) -eq 1) -ne $sign) { $x = Mod-P (-1 * $x) }
    return @{ X = $x; Y = $y; Z = [System.Numerics.BigInteger]::One; T = (Mod-P ($x * $y)) }
}

# ============================ Ed25519 签名 / 验签 ============================
function Get-PublicKeyBytes([byte[]]$Seed) {
    $h = Get-Sha512 $Seed
    $aBytes = Slice-Bytes $h 0 32
    $aBytes[0] = [byte]($aBytes[0] -band 248)
    $aBytes[31] = [byte](($aBytes[31] -band 127) -bor 64)
    $a = Get-BigFromLe $aBytes
    $A = Invoke-ScalarMult (Get-BasePoint) $a
    return , (Get-EncodePoint $A)
}

function Invoke-Ed25519Sign([byte[]]$Seed, [byte[]]$Msg) {
    if ($Seed.Length -ne 32) { throw "Ed25519: 私钥种子必须 32 字节（实际 $($Seed.Length)）" }
    $h = Get-Sha512 $Seed
    $aBytes = Slice-Bytes $h 0 32
    $aBytes[0] = [byte]($aBytes[0] -band 248)
    $aBytes[31] = [byte](($aBytes[31] -band 127) -bor 64)
    $a = Get-BigFromLe $aBytes
    $prefix = Slice-Bytes $h 32 32

    $Aenc = Get-PublicKeyBytes $Seed
    $r = (Get-BigFromLe (Get-Sha512 (Join-Bytes $prefix $Msg))) % $script:L
    $Renc = Get-EncodePoint (Invoke-ScalarMult (Get-BasePoint) $r)
    $k = (Get-BigFromLe (Get-Sha512 (Join-Bytes $Renc (Join-Bytes $Aenc $Msg)))) % $script:L
    $S = ($r + $k * $a) % $script:L
    return , (Join-Bytes $Renc (Get-LeBytes $S 32))
}

function Invoke-Ed25519Verify([byte[]]$PubKey, [byte[]]$Msg, [byte[]]$Sig) {
    if ($PubKey.Length -ne 32) { throw 'Ed25519: 公钥必须 32 字节' }
    if ($Sig.Length -ne 64) { throw 'Ed25519: 签名必须 64 字节' }
    try {
        $Rbytes = Slice-Bytes $Sig 0 32
        $A = Get-DecodePoint $PubKey
        $R = Get-DecodePoint $Rbytes
        $S = Get-BigFromLe (Slice-Bytes $Sig 32 32)
        if ($S -ge $script:L) { return $false }
        $k = (Get-BigFromLe (Get-Sha512 (Join-Bytes $Rbytes (Join-Bytes $PubKey $Msg)))) % $script:L
        $left = Get-EncodePoint (Invoke-ScalarMult (Get-BasePoint) $S)
        $right = Get-EncodePoint (Invoke-PointAdd $R (Invoke-ScalarMult $A $k))
        return ([Convert]::ToBase64String($left) -eq [Convert]::ToBase64String($right))
    } catch {
        return $false
    }
}

# ============================ 清单 / 规范化消息 ============================
function Get-CanonicalMessage([string]$Version, [long]$VersionCode, [string]$Url, [string]$Sha256, [string]$Notes, [string]$ReleaseDate) {
    $msg = "ESSH-OTA-MANIFEST-V1`n" +
    "version=$Version`n" +
    "versionCode=$VersionCode`n" +
    "url=$Url`n" +
    "sha256=$($Sha256.ToLowerInvariant())`n" +
    "notes=$Notes`n" +
    "releaseDate=$ReleaseDate`n"
    return $msg
}

function Get-Utf8Bytes([string]$Text) {
    return , ([System.Text.UTF8Encoding]::new($false)).GetBytes($Text)
}

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}

# ============================ 密钥文件 ============================
function Resolve-KeyPath([string]$Explicit) {
    if ($Explicit) { return [System.IO.Path]::GetFullPath($Explicit) }
    if ($env:EASYSSH_OTA_KEY_FILE) { return [System.IO.Path]::GetFullPath($env:EASYSSH_OTA_KEY_FILE) }
    # 2026-12-13: keys\ 已迁出项目树；私钥路径必须由 EASYSSH_OTA_KEY_FILE 提供（仓库内不记录实际路径）
    if ($env:EASYSSH_OTA_KEY_FILE) { return [System.IO.Path]::GetFullPath($env:EASYSSH_OTA_KEY_FILE) }
    throw '缺少 OTA 私钥路径：请设置 EASYSSH_OTA_KEY_FILE（见 docs/release-signing-requirements.md）'
}

# 私钥文件格式与 src-tauri/src/bin/essh-sign.rs 完全一致：允许 # 注释行，首个非注释行是 base64(32B seed)
function Read-Seed([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { throw "私钥文件不存在: $Path（先跑 -Keygen 生成，或用 -KeyFile / EASYSSH_OTA_KEY_FILE 指定）" }
    $lines = Get-Content -LiteralPath $Path -Encoding UTF8
    foreach ($l in $lines) {
        $t = $l.Trim()
        if ($t -eq '' -or $t.StartsWith('#')) { continue }
        $seed = [Convert]::FromBase64String($t)
        if ($seed.Length -ne 32) { throw "私钥种子长度非法($($seed.Length) != 32): $Path" }
        return , $seed
    }
    throw "私钥文件为空: $Path"
}

function Get-Fingerprint([byte[]]$PubKey) {
    # 与 ota.rs::pubkey_fingerprint / essh-sign 同口径：SHA-256(公钥) 前 8 字节 hex
    $h = [System.Security.Cryptography.SHA256]::Create()
    try { $d = $h.ComputeHash($PubKey) } finally { $h.Dispose() }
    return (($d[0..7] | ForEach-Object { $_.ToString('x2') }) -join '')
}

# ============================ HAP release 硬门禁 ============================
# 子进程调用 verify-hap-signature.ps1（该脚本用 exit 1/2/0，必须在子进程里跑，不能 dot-source）。
# 调用运算符 + 数组参数；stderr 合并捕获；以退出码 + 精确 PASS 标记双判据；不传 -AllowDebug（无绕过）。
function Invoke-HapReleaseGate([string]$HapFullPath) {
    $gateScript = Join-Path $PSScriptRoot 'verify-hap-signature.ps1'
    if (-not (Test-Path -LiteralPath $gateScript -PathType Leaf)) {
        throw 'HAP 发布门禁失败：缺少 scripts/verify-hap-signature.ps1（无绕过开关）'
    }
    $gateArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $gateScript, '-Hap', $HapFullPath)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'   # verify 脚本/子进程 stderr 不得触发终止错误
    try {
        $text = (& powershell.exe @gateArgs 2>&1 | Out-String)
        $rc = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
    }
    $hasPass = ([string]$text) -match 'HAP-SIGN-RESULT=PASS profile_type=release'
    if ($rc -ne 0 -or -not $hasPass) {
        $tail = ((($text -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -Last 8) -join ' | ')
        throw "HAP 发布门禁未通过（需 HAP-SIGN-RESULT=PASS profile_type=release；exit=$rc）: $tail"
    }
    Write-Host 'HAP 发布门禁通过: HAP-SIGN-RESULT=PASS profile_type=release'
}

# ============================ 自检（RFC 8032 §7.1 TEST 1） ============================
function Invoke-SelfTest {
    Write-Host '[1/3] RFC 8032 §7.1 TEST 1（空消息）…'
    $seed = Get-HexBytes '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60'
    $wantPk = 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'
    $wantSig = 'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b'
    $pk = Get-PublicKeyBytes $seed
    $pkHex = Get-HexString $pk
    if ($pkHex -ne $wantPk) { throw "公钥不符: got=$pkHex want=$wantPk" }
    $sig = Invoke-Ed25519Sign $seed ([byte[]]@())
    $sigHex = Get-HexString $sig
    if ($sigHex -ne $wantSig) { throw "签名不符:`n got=$sigHex`n want=$wantSig" }

    Write-Host '[2/3] RFC 8032 §7.1 TEST 2（1 字节消息）…'
    $seed2 = Get-HexBytes '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb'
    $pk2 = Get-PublicKeyBytes $seed2
    $sig2 = Invoke-Ed25519Sign $seed2 ([byte[]](0x72))
    $sig2Hex = Get-HexString $sig2
    $want2 = '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00'
    if ($sig2Hex -ne $want2) { throw "签名不符(TEST 2):`n got=$sig2Hex`n want=$want2" }

    Write-Host '[3/3] 自签自验 + 篡改拒绝 …'
    if (-not (Invoke-Ed25519Verify $pk2 ([byte[]](0x72)) $sig2)) { throw '自验失败' }
    $bad = Slice-Bytes $sig2 0 64
    $bad[5] = [byte]($bad[5] -bxor 0xFF)
    if (Invoke-Ed25519Verify $pk2 ([byte[]](0x72)) $bad) { throw '篡改签名竟然验签通过' }
    $pk3 = Get-PublicKeyBytes ([byte[]](1..32))
    if (Invoke-Ed25519Verify $pk3 ([byte[]](0x72)) $sig2) { throw '错误公钥竟然验签通过' }
    Write-Host 'SelfTest OK：Ed25519 实现与 RFC 8032 向量逐字节一致。'
}

# ============================ 主流程 ============================
try {
    if ($SelfTest) { Invoke-SelfTest; exit 0 }

    $root = Get-RepoRoot
    $keyPath = Resolve-KeyPath $KeyFile

    if ($Keygen) {
        if (Test-Path -LiteralPath $keyPath) { throw "私钥文件已存在，拒绝覆盖: $keyPath" }
        $seed = New-Object 'byte[]' 32
        $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        try { $rng.GetBytes($seed) } finally { $rng.Dispose() }
        $pub = Get-PublicKeyBytes $seed
        $fp = Get-Fingerprint $pub
        $pubB64 = [Convert]::ToBase64String($pub)
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $keyPath) | Out-Null
        $body = "# EasySSH OTA 发布机 Ed25519 私钥（仅发布机持有，勿入库/勿进源码包）`n" +
        "# 公钥指纹(前16): $fp`n" +
        "# 客户端内嵌公钥(base64): $pubB64`n" +
        "$([Convert]::ToBase64String($seed))`n"
        Write-Utf8NoBom $keyPath $body
        Write-Host "私钥已写入: $keyPath"
        Write-Host "公钥(base64): $pubB64"
        Write-Host "公钥(hex): $(Get-HexString $pub)"
        Write-Host "公钥指纹(前16): $fp"
        Write-Host ''
        Write-Host '后续动作：'
        Write-Host '  1) 把公钥(base64) 填入 crates/easyssh-ohos/src/ota.rs 的 OTA_PUBKEY_B64（占位常量）'
        Write-Host '  2) 安卓 ad-ota 内嵌同一把公钥（两端清单可互相验签）'
        Write-Host '  3) 重出 so：powershell -File scripts\build-ohos-bridge.ps1 -Arch both -Install'
        exit 0
    }

    # --- 参数校验 ---
    if (-not $Hap) { throw '缺少 -Hap（HAP 路径）。用法见文件头注释。' }
    $hapPath = [System.IO.Path]::GetFullPath($Hap)
    if (-not (Test-Path -LiteralPath $hapPath)) { throw "HAP 不存在: $hapPath" }
    $hapItem = Get-Item -LiteralPath $hapPath
    if ($hapItem.PSIsContainer) { throw "HAP 路径是目录: $hapPath" }
    if ($hapItem.Extension -ne '.hap') { Write-Warning "文件扩展名不是 .hap（$($hapItem.Extension)），继续按 HAP 处理" }

    # --- 发布硬门禁：HAP 必须为 release profile 签名；debug/验签失败/脚本缺失一律终止且不产出清单 ---
    Invoke-HapReleaseGate $hapPath

    # 版本缺省从 harmony/AppScope/app.json5 取，避免与打包实际版本脱节
    $appJson = Join-Path $root 'harmony\AppScope\app.json5'
    $appVersion = ''
    $appCode = 0
    if (Test-Path -LiteralPath $appJson) {
        $appText = Get-Content -LiteralPath $appJson -Raw -Encoding UTF8
        $m1 = [regex]::Match($appText, '"versionName"\s*:\s*"([^"]+)"')
        $m2 = [regex]::Match($appText, '"versionCode"\s*:\s*(\d+)')
        if ($m1.Success) { $appVersion = $m1.Groups[1].Value }
        if ($m2.Success) { $appCode = [int]$m2.Groups[1].Value }
    }

    if (-not $Version) {
        if (-not $appVersion) { throw '缺少 -Version（且 harmony/AppScope/app.json5 未找到 versionName）' }
        $Version = $appVersion
        Write-Host "版本取自 harmony/AppScope/app.json5: $Version"
    }

    if ($VersionCode -le 0) {
        if ($appCode -gt 0 -and $appVersion -eq $Version) {
            $VersionCode = $appCode
            Write-Host "versionCode 取自 app.json5: $VersionCode"
        } else {
            # 5.3.3 → 5030300（major*1000000 + minor*10000 + patch*100）
            $parts = @($Version -split '[.\-+]' | ForEach-Object { ($_ -replace '[^0-9].*$', '') })
            $maj = if ($parts.Count -gt 0 -and $parts[0]) { [int]$parts[0] } else { 0 }
            $min = if ($parts.Count -gt 1 -and $parts[1]) { [int]$parts[1] } else { 0 }
            $pat = if ($parts.Count -gt 2 -and $parts[2]) { [int]$parts[2] } else { 0 }
            $VersionCode = $maj * 1000000 + $min * 10000 + $pat * 100
            Write-Host "versionCode 由版本号推导: $VersionCode"
        }
    }

    if (-not $ReleaseDate) { $ReleaseDate = (Get-Date).ToString('yyyy-MM-dd') }
    if ($ReleaseDate -notmatch '^\d{4}-\d{2}-\d{2}$') { throw "ReleaseDate 必须 YYYY-MM-DD: $ReleaseDate" }
    if ($NotesFile) {
        if (-not (Test-Path -LiteralPath $NotesFile)) { throw "NotesFile 不存在: $NotesFile" }
        $Notes = (Get-Content -LiteralPath $NotesFile -Raw -Encoding UTF8)
    }
    # notes 参与签名：统一 CRLF → LF，剥尾部空白，避免 Windows 换行漂移导致三端不一致
    $Notes = ($Notes -replace "`r`n", "`n").TrimEnd()

    $sha = (Get-FileHash -LiteralPath $hapPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $size = $hapItem.Length
    $fileName = $hapItem.Name

    $base = $BaseUrl.Trim()
    if ($base -eq '') { throw '缺少 -BaseUrl（例 https://<域名>/ota/harmony/）' }
    if (-not $base.EndsWith('/')) { $base = "$base/" }
    if ($base -notmatch '^https?://') { throw "BaseUrl 必须是 http(s) 绝对地址: $base" }
    $url = "$base$fileName"

    if (-not $OutDir) { $OutDir = Join-Path $root 'dist\ota\harmony' }
    $outFull = [System.IO.Path]::GetFullPath($OutDir)
    New-Item -ItemType Directory -Force -Path $outFull | Out-Null

    # --- 签名 ---
    $seed = Read-Seed $keyPath
    $pub = Get-PublicKeyBytes $seed
    $fp = Get-Fingerprint $pub
    $msg = Get-CanonicalMessage $Version $VersionCode $url $sha $Notes $ReleaseDate
    $msgBytes = Get-Utf8Bytes $msg
    $sig = Invoke-Ed25519Sign $seed $msgBytes
    if (-not (Invoke-Ed25519Verify $pub $msgBytes $sig)) { throw '签名自验失败（Ed25519 实现异常，拒绝产出发布物）' }
    $sigB64 = [Convert]::ToBase64String($sig)

    # --- manifest（字段与安卓端逐字段同构） ---
    $manifest = [ordered]@{
        version     = $Version
        versionCode = $VersionCode
        url         = $url
        sha256      = $sha
        notes       = $Notes
        releaseDate = $ReleaseDate
        signature   = $sigB64
    }
    $manifestPath = Join-Path $outFull 'manifest.json'
    $json = ($manifest | ConvertTo-Json -Depth 4)
    Write-Utf8NoBom $manifestPath $json

    # --- 复制 HAP（源已在目标目录则跳过） ---
    $hapOut = Join-Path $outFull $fileName
    if ([System.IO.Path]::GetFullPath($hapOut) -ne $hapPath) {
        Copy-Item -LiteralPath $hapPath -Destination $hapOut -Force
    }

    # --- 回读校验（按发布物实际落盘内容重算，防写盘/编码漂移） ---
    $backText = [System.IO.File]::ReadAllText($manifestPath, [System.Text.UTF8Encoding]::new($false))
    $back = $backText | ConvertFrom-Json
    $backMsg = Get-CanonicalMessage $back.version ([long]$back.versionCode) $back.url $back.sha256 $back.notes $back.releaseDate
    $backSig = [Convert]::FromBase64String($back.signature)
    if (-not (Invoke-Ed25519Verify $pub (Get-Utf8Bytes $backMsg) $backSig)) { throw '回读 manifest 验签失败（落盘内容与签名不一致）' }
    if ($back.sha256 -ne (Get-FileHash -LiteralPath $hapOut -Algorithm SHA256).Hash.ToLowerInvariant()) {
        throw '输出 HAP 摘要与 manifest 不一致（拷贝损坏）'
    }

    if ($DumpMessage) {
        Write-Host ''
        Write-Host '----- 规范化待签名消息（UTF-8 原文，供安卓端逐字节比对） -----'
        Write-Host $msg
        Write-Host '----- end -----'
    }

    Write-Host ''
    Write-Host '================= HarmonyOS OTA 发布物已生成 ================='
    Write-Host "输出目录 : $outFull"
    Write-Host "  HAP        : $hapOut"
    Write-Host "  manifest   : $manifestPath"
    Write-Host "version    : $Version (versionCode $VersionCode)"
    Write-Host "releaseDate: $ReleaseDate"
    Write-Host "sha256     : $sha"
    Write-Host "size       : $size 字节 ($([Math]::Round($size / 1MB, 2)) MB)"
    Write-Host "url        : $url"
    Write-Host "signature  : $sigB64"
    Write-Host "公钥(base64): $([Convert]::ToBase64String($pub))"
    Write-Host "公钥指纹(前16): $fp"
    Write-Host ''
    Write-Host '----- manifest.json -----'
    Write-Host $json
    Write-Host ''
    Write-Host '================= 上传指引 ================='
    Write-Host "1) 目录约定（鸿蒙与安卓分开，勿混放）："
    Write-Host "     鸿蒙: $base   ← 本次两个文件放这里"
    Write-Host "     安卓: $(($base -replace '/harmony/$', '/android/'))   ← ad-ota 产物，另一目录"
    Write-Host "2) 上传（二选一）："
    Write-Host "     scp `"$hapOut`" `"$manifestPath`" <user>@<域名>:<webroot>/ota/harmony/"
    Write-Host "     或经 CI/发布机 rsync 到同目录（建议 manifest.json 最后上传，避免半成品被拉取）"
    Write-Host "3) 服务端自检："
    Write-Host "     curl -sS $url -o /dev/null -w '%{http_code} %{size_download}\n'"
    Write-Host "     curl -sS $($base)manifest.json | head -c 400"
    Write-Host "     注意：manifest 与 HAP 必须以 application/json、application/octet-stream 原样返回（勿二次转码/压缩改写）"
    Write-Host "4) 端侧自检：我的 → OTA 服务（manifest URL 填 $($base)manifest.json）→ 检查更新"
    Write-Host "     → 弹出新版本对话框（版本/说明/大小）→ 下载（SHA256 校验）→ 安装指引（hdc install 命令可复制）"
    Write-Host "5) 内嵌公钥：确认 crates/easyssh-ohos/src/ota.rs 的 OTA_PUBKEY_B64 == 上面的公钥(base64)，"
    Write-Host "   否则端侧验签失败（OTA_VERIFY）。发布钥与安卓 ad-ota 共用同一把。"
    Write-Host '================================================'
    exit 0
}
catch {
    Write-Host ''
    Write-Host "失败: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
