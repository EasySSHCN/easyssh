# android-ota-publish.ps1 —— EasySSH 安卓端 OTA 发布打包（APK + manifest.json + Ed25519 签名）
#
# 背景（YG 2026-12-10 拍板）：安卓走【自建 OTA】（安卓应用市场暂缓）；鸿蒙端已交付并在用，
# 本脚本以 scripts/harmony-ota-publish.ps1 为模板**逐行同构**：
#   - 同一套纯 PowerShell Ed25519 实现（System.Numerics.BigInteger，无 openssl/python 依赖）；
#   - 同一把发布私钥文件格式（单行 base64 32 字节种子，允许 # 注释行）与 -SelfTest / -Keygen / -DumpMessage 参数；
#   - 同样的产物布局（<OutDir>\<安装包> + manifest.json，UTF-8 无 BOM）与回读验签、上传指引。
#
# ============================ manifest 契约（安卓端，7 字段） ============================
# {
#   "version":     "5.4.0",                                              // versionName（app/build.gradle.kts）
#   "versionCode": 5040000,                                              // versionCode；升级判定唯一依据
#   "apkUrl":      "https://<域名>/ota/android/EasySSH-android-5.4.0.apk",// APK 直链（http/https）
#   "sha256":      "<64 hex 小写>",                                       // APK 摘要（端侧下载后再校验）
#   "notes":       "更新说明（可含换行，签名前转义为单行）",
#   "releaseDate": "2026-12-10",                                         // YYYY-MM-DD（仅展示）
#   "signature":   "<Ed25519 64 字节签名的 base64>"                        // 覆盖除 signature 外 6 字段
# }
#
# 规范化待签名消息 ESSH-ANDROID-OTA-MANIFEST-SIG-V1
# （唯一权威实现：crates/easyssh-android/src/ota_canon.rs::canonical_message，客户端逐字节同源）：
#   ESSH-ANDROID-OTA-MANIFEST-SIG-V1\n
#   version=<version>\n
#   versionCode=<versionCode>\n
#   apkUrl=<apkUrl>\n
#   sha256=<sha256 小写>\n
#   notes=<notes 单行转义>\n
#   releaseDate=<releaseDate>\n
# 字段顺序固定、每行以 \n 结尾（末行同样带）、UTF-8 无 BOM、无空格填充。
# notes 转义规则（ota_canon.rs::escape_single_line）：`\` → `\\`、换行 → 字面 `\n`、`\r` 丢弃；
# 这样「一行一字段」不会有歧义，也无法塞换行伪造其它字段。
#
# # 与鸿蒙脚本的差异（有意，不是同构漏项）
#   鸿蒙：协议 ESSH-OTA-MANIFEST-V1，字段名 url           （easyssh-ohos/src/ota.rs）
#   安卓：协议 ESSH-ANDROID-OTA-MANIFEST-SIG-V1，字段名 apkUrl（easyssh-android/src/ota_canon.rs）
# 两端字段集与协议常量本就独立，客户端各自内嵌独立公钥；算法/密钥文件/参数/流程完全同构。
# 若把本脚本改成签鸿蒙协议，安卓客户端会以 OTA_SIG 拒绝每一份清单（fail closed），故以 Rust 侧为准。
#
# 签名实现：纯 PowerShell Ed25519；-SelfTest 跑 RFC 8032 §7.1 TEST 1/2 向量 + 自签自验 +
# 与 Rust ota_canon 的跨实现定标向量（同一私钥/同一消息 → 逐字节相同签名）。
#
# 用法：
#   # 0) 实现自检（发布机首次部署跑一次；含跨实现定标）
#   powershell -ExecutionPolicy Bypass -File scripts\android-ota-publish.ps1 -SelfTest
#
#   # 1) 生成发布钥（一次；与鸿蒙/桌面共用同一把，已有则跳过）
#   powershell -ExecutionPolicy Bypass -File scripts\android-ota-publish.ps1 -Keygen -KeyFile D:\keys\ota-ed25519.key
#      → 把打印的「公钥(base64)」填入 crates/easyssh-android/src/ota.rs 的 OTA_PUBKEY_B64
#        （占位常量 PLACEHOLDER_… 未替换时 ota_check 一律 OTA_PUBKEY 失败，绝不跳过验签），
#        然后重出 so：powershell -ExecutionPolicy Bypass -File android\build-rust.ps1
#
#   # 2) 打包发布物（APK 路径 + 版本；其余可缺省）
#   powershell -ExecutionPolicy Bypass -File scripts\android-ota-publish.ps1 `
#       -Apk android\app\build\outputs\apk\release\app-release.apk `
#       -Version 5.4.0 -Notes "修复：终端粘贴丢字符" `
#       -BaseUrl https://<域名>/ota/android/ -OutDir dist\ota\android
#
#   # 3) 密钥来源优先级：-KeyFile > $env:EASYSSH_OTA_KEY_FILE > ~\.easyssh\ota-ed25519.key
#
# 产物：<OutDir>\<apk 文件名> + <OutDir>\manifest.json（UTF-8 无 BOM），并打印上传指引。
# 注意：安卓目录 /ota/android/ 与鸿蒙 /ota/harmony/ 分开，互不覆盖。
param(
    [string]$Apk = '',
    [string]$Version = '',
    [int]$VersionCode = 0,
    [string]$Notes = '',
    [string]$NotesFile = '',
    [string]$ReleaseDate = '',
    [string]$OutDir = '',
    [string]$KeyFile = '',
    [string]$BaseUrl = 'https://ota.example.com/ota/android/',
    [switch]$Keygen,
    [switch]$SelfTest,
    [switch]$DumpMessage
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Numerics | Out-Null

# 规范化协议常量（必须与 crates/easyssh-android/src/ota_canon.rs::OTA_SIG_PROTOCOL 逐字符一致）
$script:OtaSigProtocol = 'ESSH-ANDROID-OTA-MANIFEST-SIG-V1'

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
# notes 单行转义：与 ota_canon.rs::escape_single_line 逐字符等价
#   `\` → `\\`、LF → 字面 `\n`、CR 丢弃、其余原样
function Get-EscapedNotes([string]$Notes) {
    if ($null -eq $Notes) { return '' }
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $Notes.ToCharArray()) {
        if ($ch -eq '\') { [void]$sb.Append('\\') }
        elseif ($ch -eq "`n") { [void]$sb.Append('\n') }
        elseif ($ch -eq "`r") { }
        else { [void]$sb.Append($ch) }
    }
    return $sb.ToString()
}

function Get-CanonicalMessage([string]$Version, [long]$VersionCode, [string]$ApkUrl, [string]$Sha256, [string]$Notes, [string]$ReleaseDate) {
    # 逐字节对齐 ota_canon.rs::canonical_message（协议行 + 6 字段行，均以 \n 结尾）
    $msg = "$($script:OtaSigProtocol)`n" +
    "version=$Version`n" +
    "versionCode=$VersionCode`n" +
    "apkUrl=$ApkUrl`n" +
    "sha256=$($Sha256.ToLowerInvariant())`n" +
    "notes=$(Get-EscapedNotes $Notes)`n" +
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

# 私钥文件格式与 src-tauri/src/bin/essh-sign.rs / harmony-ota-publish.ps1 完全一致：
# 允许 # 注释行，首个非注释行是 base64(32B seed)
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
    # 与 ota_canon.rs::pubkey_fingerprint 同口径：SHA-256(公钥) 前 8 字节 hex
    $h = [System.Security.Cryptography.SHA256]::Create()
    try { $d = $h.ComputeHash($PubKey) } finally { $h.Dispose() }
    return (($d[0..7] | ForEach-Object { $_.ToString('x2') }) -join '')
}

# ============================ 自检：RFC 8032 + 跨实现定标 ============================
function Invoke-SelfTest {
    Write-Host '[1/4] RFC 8032 §7.1 TEST 1（空消息）…'
    $seed = Get-HexBytes '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60'
    $wantPk = 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'
    $wantSig = 'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b'
    $pk = Get-PublicKeyBytes $seed
    $pkHex = Get-HexString $pk
    if ($pkHex -ne $wantPk) { throw "公钥不符: got=$pkHex want=$wantPk" }
    $sig = Invoke-Ed25519Sign $seed ([byte[]]@())
    $sigHex = Get-HexString $sig
    if ($sigHex -ne $wantSig) { throw "签名不符:`n got=$sigHex`n want=$wantSig" }

    Write-Host '[2/4] RFC 8032 §7.1 TEST 2（1 字节消息）…'
    $seed2 = Get-HexBytes '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb'
    $pk2 = Get-PublicKeyBytes $seed2
    $sig2 = Invoke-Ed25519Sign $seed2 ([byte[]](0x72))
    $sig2Hex = Get-HexString $sig2
    $want2 = '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00'
    if ($sig2Hex -ne $want2) { throw "签名不符(TEST 2):`n got=$sig2Hex`n want=$want2" }

    Write-Host '[3/4] 自签自验 + 篡改拒绝 …'
    if (-not (Invoke-Ed25519Verify $pk2 ([byte[]](0x72)) $sig2)) { throw '自验失败' }
    $bad = Slice-Bytes $sig2 0 64
    $bad[5] = [byte]($bad[5] -bxor 0xFF)
    if (Invoke-Ed25519Verify $pk2 ([byte[]](0x72)) $bad) { throw '篡改签名竟然验签通过' }
    $pk3 = Get-PublicKeyBytes ([byte[]](1..32))
    if (Invoke-Ed25519Verify $pk3 ([byte[]](0x72)) $sig2) { throw '错误公钥竟然验签通过' }

    Write-Host '[4/4] 与 Rust ota_canon 跨实现定标（规范化消息 + 签名逐字节一致）…'
    # 定标向量：固定种子 + 固定清单 → Rust 侧（ota-sign / ota_canon.rs）产出的规范化消息与签名。
    # 任何一侧改了字段顺序/转义规则/协议常量，本步立刻失败，避免静默漂移。
    $vSeed = Get-HexBytes $script:VectorSeedHex
    $vMsg = Get-CanonicalMessage $script:VectorVersion ([long]$script:VectorVersionCode) `
        $script:VectorApkUrl $script:VectorSha256 $script:VectorNotes $script:VectorReleaseDate
    $vMsgHex = Get-HexString (Get-Utf8Bytes $vMsg)
    if ($vMsgHex -ne $script:VectorCanonicalHex) {
        throw ("规范化消息与 Rust ota_canon 不一致（跨端验签必失败）:`n gotHex=$vMsgHex`n wantHex=$($script:VectorCanonicalHex)`n gotText=`n$vMsg")
    }
    $vSig = [Convert]::ToBase64String((Invoke-Ed25519Sign $vSeed (Get-Utf8Bytes $vMsg)))
    if ($vSig -ne $script:VectorSigB64) {
        throw "定标签名与 Rust ed25519-dalek 不一致:`n got=$vSig`n want=$($script:VectorSigB64)"
    }
    $vPub = Get-PublicKeyBytes $vSeed
    if (-not (Invoke-Ed25519Verify $vPub (Get-Utf8Bytes $vMsg) ([Convert]::FromBase64String($vSig)))) {
        throw '定标向量自验失败'
    }
    Write-Host 'SelfTest OK：Ed25519 实现与 RFC 8032 向量一致，且与 Rust ota_canon 逐字节同构。'
}

# ——— 跨实现定标向量（由 crates/easyssh-android 的 ota_canon.rs 实际产出，勿手改） ———
# 种子 = 0x01..0x20（32 字节）；清单字段见下，notes 故意含换行与反斜杠以覆盖转义分支。
$script:VectorSeedHex = '0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20'
$script:VectorVersion = '5.4.0'
$script:VectorVersionCode = 5040000
$script:VectorApkUrl = 'https://ota.example.com/ota/android/apk/EasySSH-android-5.4.0.apk'
$script:VectorSha256 = 'ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789'
$script:VectorNotes = "修复：终端粘贴丢字符`n路径 C:\temp 反斜杠`r"
$script:VectorReleaseDate = '2026-12-10'
# 期望的规范化消息（UTF-8 hex）与签名（base64），见下方赋值（由 Rust 侧生成后填入）
$script:VectorCanonicalHex = '455353482d414e44524f49442d4f54412d4d414e49464553542d5349472d56310a76657273696f6e3d352e342e300a76657273696f6e436f64653d353034303030300a61706b55726c3d68747470733a2f2f6f74612e6578616d706c652e636f6d2f6f74612f616e64726f69642f61706b2f456173795353482d616e64726f69642d352e342e302e61706b0a7368613235363d616263646566303132333435363738396162636465663031323334353637383961626364656630313233343536373839616263646566303132333435363738390a6e6f7465733de4bfaee5a48defbc9ae7bb88e7abafe7b298e8b4b4e4b8a2e5ad97e7aca65c6ee8b7afe5be8420433a5c5c74656d7020e58f8de6969ce69da00a72656c65617365446174653d323032362d31322d31300a'
$script:VectorSigB64 = 'r9tN8qgNRPQSag5NfbnzcRlmTYQ0njlAJr8vs+OQs6VzOEIwrnX0pdvJQAJBuabbnftMJGyC7K+9bby2DMJ8BQ=='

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
        Write-Host '  1) 把公钥(base64) 填入 crates/easyssh-android/src/ota.rs 的 OTA_PUBKEY_B64（当前为占位常量，'
        Write-Host '     未替换时 ota_check 一律 OTA_PUBKEY 失败——fail closed，绝不跳过验签）'
        Write-Host '  2) 重出 so + Kotlin 绑定：powershell -ExecutionPolicy Bypass -File android\build-rust.ps1'
        Write-Host '  3) 鸿蒙端同一把钥（crates/easyssh-ohos/src/ota.rs），两端口令见各自脚本'
        exit 0
    }

    # --- 参数校验 ---
    if (-not $Apk) { throw '缺少 -Apk（APK 路径）。用法见文件头注释。' }
    $apkPath = [System.IO.Path]::GetFullPath($Apk)
    if (-not (Test-Path -LiteralPath $apkPath)) { throw "APK 不存在: $apkPath" }
    $apkItem = Get-Item -LiteralPath $apkPath
    if ($apkItem.PSIsContainer) { throw "APK 路径是目录: $apkPath" }
    if ($apkItem.Extension -ne '.apk') { Write-Warning "文件扩展名不是 .apk（$($apkItem.Extension)），继续按 APK 处理" }

    # 版本缺省从 android/app/build.gradle.kts 取，避免与打包实际版本脱节
    $gradleFile = Join-Path $root 'android\app\build.gradle.kts'
    $gradleVersion = ''
    $gradleCode = 0
    if (Test-Path -LiteralPath $gradleFile) {
        $gradleText = Get-Content -LiteralPath $gradleFile -Raw -Encoding UTF8
        $m1 = [regex]::Match($gradleText, 'versionName\s*=\s*"([^"]+)"')
        $m2 = [regex]::Match($gradleText, 'versionCode\s*=\s*(\d+)')
        if ($m1.Success) { $gradleVersion = $m1.Groups[1].Value }
        if ($m2.Success) { $gradleCode = [int]$m2.Groups[1].Value }
    }

    if (-not $Version) {
        if (-not $gradleVersion) { throw '缺少 -Version（且 android/app/build.gradle.kts 未找到 versionName）' }
        $Version = $gradleVersion
        Write-Host "版本取自 android/app/build.gradle.kts: $Version"
    }

    if ($VersionCode -le 0) {
        if ($gradleCode -gt 0 -and $gradleVersion -eq $Version) {
            $VersionCode = $gradleCode
            Write-Host "versionCode 取自 build.gradle.kts: $VersionCode"
        } else {
            # 5.4.0 → 5040000（major*1000000 + minor*10000 + patch*100）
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
    # notes 参与签名：统一 CRLF → LF，剥尾部空白（转义规则里 CR 本来也被丢弃，这里提前归一更直观）
    $Notes = ($Notes -replace "`r`n", "`n").TrimEnd()

    $sha = (Get-FileHash -LiteralPath $apkPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $size = $apkItem.Length
    $fileName = $apkItem.Name

    $base = $BaseUrl.Trim()
    if ($base -eq '') { throw '缺少 -BaseUrl（例 https://<域名>/ota/android/）' }
    if (-not $base.EndsWith('/')) { $base = "$base/" }
    if ($base -notmatch '^https?://') { throw "BaseUrl 必须是 http(s) 绝对地址: $base" }
    $apkUrl = "$base$fileName"

    if (-not $OutDir) { $OutDir = Join-Path $root 'dist\ota\android' }
    $outFull = [System.IO.Path]::GetFullPath($OutDir)
    New-Item -ItemType Directory -Force -Path $outFull | Out-Null

    # --- 签名 ---
    $seed = Read-Seed $keyPath
    $pub = Get-PublicKeyBytes $seed
    $fp = Get-Fingerprint $pub
    $msg = Get-CanonicalMessage $Version $VersionCode $apkUrl $sha $Notes $ReleaseDate
    $msgBytes = Get-Utf8Bytes $msg
    $sig = Invoke-Ed25519Sign $seed $msgBytes
    if (-not (Invoke-Ed25519Verify $pub $msgBytes $sig)) { throw '签名自验失败（Ed25519 实现异常，拒绝产出发布物）' }
    $sigB64 = [Convert]::ToBase64String($sig)

    # --- manifest（字段名与 ota_canon.rs::OtaManifest 的 camelCase 逐字段一致） ---
    $manifest = [ordered]@{
        version     = $Version
        versionCode = $VersionCode
        apkUrl      = $apkUrl
        sha256      = $sha
        notes       = $Notes
        releaseDate = $ReleaseDate
        signature   = $sigB64
    }
    $manifestPath = Join-Path $outFull 'manifest.json'
    $json = ($manifest | ConvertTo-Json -Depth 4)
    Write-Utf8NoBom $manifestPath $json

    # --- 复制 APK（源已在目标目录则跳过） ---
    $apkOut = Join-Path $outFull $fileName
    if ([System.IO.Path]::GetFullPath($apkOut) -ne $apkPath) {
        Copy-Item -LiteralPath $apkPath -Destination $apkOut -Force
    }

    # --- 回读校验（按发布物实际落盘内容重算，防写盘/编码漂移） ---
    $backText = [System.IO.File]::ReadAllText($manifestPath, [System.Text.UTF8Encoding]::new($false))
    $back = $backText | ConvertFrom-Json
    $backMsg = Get-CanonicalMessage $back.version ([long]$back.versionCode) $back.apkUrl $back.sha256 $back.notes $back.releaseDate
    $backSig = [Convert]::FromBase64String($back.signature)
    if (-not (Invoke-Ed25519Verify $pub (Get-Utf8Bytes $backMsg) $backSig)) { throw '回读 manifest 验签失败（落盘内容与签名不一致）' }
    if ($back.sha256 -ne (Get-FileHash -LiteralPath $apkOut -Algorithm SHA256).Hash.ToLowerInvariant()) {
        throw '输出 APK 摘要与 manifest 不一致（拷贝损坏）'
    }

    if ($DumpMessage) {
        Write-Host ''
        Write-Host '----- 规范化待签名消息（UTF-8 原文，供安卓 ota_canon.rs 逐字节比对） -----'
        Write-Host $msg
        Write-Host '----- end -----'
    }

    Write-Host ''
    Write-Host '================= Android OTA 发布物已生成 ================='
    Write-Host "输出目录 : $outFull"
    Write-Host "  APK        : $apkOut"
    Write-Host "  manifest   : $manifestPath"
    Write-Host "version    : $Version (versionCode $VersionCode)"
    Write-Host "releaseDate: $ReleaseDate"
    Write-Host "sha256     : $sha"
    Write-Host "size       : $size 字节 ($([Math]::Round($size / 1MB, 2)) MB)"
    Write-Host "apkUrl     : $apkUrl"
    Write-Host "signature  : $sigB64"
    Write-Host "公钥(base64): $([Convert]::ToBase64String($pub))"
    Write-Host "公钥指纹(前16): $fp"
    Write-Host ''
    Write-Host '----- manifest.json -----'
    Write-Host $json
    Write-Host ''
    Write-Host '================= 上传指引 ================='
    Write-Host '1) 目录约定（安卓与鸿蒙分开，勿混放）：'
    Write-Host "     安卓: $base   ← 本次两个文件放这里（manifest.json + APK）"
    Write-Host "     鸿蒙: $(($base -replace '/android/$', '/harmony/'))   ← 鸿蒙产物，另一目录"
    Write-Host '2) 上传（二选一）：'
    Write-Host "     scp `"$apkOut`" `"$manifestPath`" <user>@<域名>:<webroot>/ota/android/"
    Write-Host '     或经 CI/发布机 rsync 到同目录（建议 manifest.json 最后上传，避免半成品被拉取）'
    Write-Host '3) 服务端自检：'
    Write-Host "     curl -sS $apkUrl -o /dev/null -w '%{http_code} %{size_download}\n'"
    Write-Host "     curl -sS $($base)manifest.json | head -c 400"
    Write-Host '     注意：manifest 必须以 application/json、APK 以 application/octet-stream 原样返回'
    Write-Host '     （勿二次转码/压缩改写，否则端侧验签或摘要校验失败）'
    Write-Host "4) 端侧自检：我的 → 关于 → 清单地址填 $($base)manifest.json → 检查更新"
    Write-Host '     → 新版本对话框（版本/说明/大小/公钥指纹）→ 下载（SHA-256 校验）→ FileProvider 唤起系统安装器'
    Write-Host '     → 首次需在系统设置里为 EasySSH 开启「安装未知应用」'
    Write-Host "5) 内嵌公钥：确认 crates/easyssh-android/src/ota.rs 的 OTA_PUBKEY_B64 == 上面的公钥(base64)，"
    Write-Host '   否则端侧一律 OTA_PUBKEY 失败。改完必须重跑 android\build-rust.ps1 重出 so。'
    Write-Host '6) 密钥纪律：私钥仅发布机持有；旧版客户端按 versionCode 单调递增升级，禁止回退发版号。'
    Write-Host '============================================'
    exit 0
}
catch {
    Write-Host ''
    Write-Host "失败: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
