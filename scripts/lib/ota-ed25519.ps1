# ota-ed25519.ps1 —— EasySSH OTA 共享 Ed25519 纯 PowerShell 实现（无 openssl/python 依赖）
#
# 来源：从 scripts/android-ota-publish.ps1（2026-12-19 版本）抽取的可复用常量与函数，
#       纯函数/常量，不读写文件、不读密钥、不执行发布流程。调用方 dot-source 后使用：
#         . (Join-Path $PSScriptRoot 'lib\ota-ed25519.ps1')
#       主要入口：
#         Get-PublicKeyBytes       seed(32B) -> pubkey(32B)
#         Invoke-Ed25519Sign       seed(32B), msg(bytes) -> sig(64B)
#         Invoke-Ed25519Verify     pubkey(32B), msg(bytes), sig(64B) -> bool
#         Get-Ed25519Fingerprint   pubkey(32B) -> SHA-256(pubkey) 前 8 字节 hex
#         Get-Utf8Bytes            string -> UTF-8 无 BOM 字节
#       兼容 Windows PowerShell 5.1（System.Numerics.BigInteger）。
#
# 注意：本文件含中文，必须保存为 UTF-8 **带 BOM**，否则 PowerShell 5.1 会按 ANSI 代码页解析而乱码/报错。

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Numerics | Out-Null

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

# hex -> bytes（[Convert]::FromHexString 仅 .NET 5+，此处兼容 Windows PowerShell 5.1）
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

function Get-Utf8Bytes([string]$Text) {
    return , ([System.Text.UTF8Encoding]::new($false)).GetBytes($Text)
}

function Get-Ed25519Fingerprint([byte[]]$PubKey) {
    # 与 ota_canon.rs::pubkey_fingerprint 同口径：SHA-256(公钥) 前 8 字节 hex
    $h = [System.Security.Cryptography.SHA256]::Create()
    try { $d = $h.ComputeHash($PubKey) } finally { $h.Dispose() }
    return (($d[0..7] | ForEach-Object { $_.ToString('x2') }) -join '')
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
    # p 为素数 -> a^(p-2)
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
