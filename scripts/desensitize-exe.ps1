param(
    [Parameter(Mandatory = $true)][string]$ExePath,
    [switch]$Check
)
# EasySSH 脱敏（v2，2026-12-14 修）：**同时处理 ASCII 与 UTF-16LE 两种编码**
# 背景：v1 只做了 latin1/ASCII 等长替换，独立审核实测 UTF-16LE 宽字符残留 4 处
#   （ZhenAn / deepseek-harness / default-workspace / B:\Users 各 1），且已上线 ⇒ 判定 FAIL。
# 规则：old → new 必须**等长**（字符数相同）⇒ ASCII 与 UTF-16LE 两种编码的字节长度都不变，PE 结构不受影响。
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $ExePath)) { throw "exe 不存在: $ExePath" }

$rules = @(
    @{ old = 'B:\dev\.cargo';     new = 'C:\buil\cargo' },
    @{ old = 'C:\Users\ZhenAn';   new = 'C:\Users\buildr' },
    @{ old = 'B:\Users\ZhenAn';   new = 'C:\Users\buildr' },
    @{ old = 'ZhenAn';            new = 'user00' },
    @{ old = 'deepseek-harness';  new = 'localfixture-000' },
    @{ old = 'default-workspace';  new = 'sandbox-project00' },
    @{ old = '.cargo';            new = '_cargo' },
    @{ old = 'B:\Users';          new = 'C:\Users' },
    @{ old = 'B:\dev';            new = 'C:\dev' }
)
foreach ($r in $rules) {
    if ($r.old.Length -ne $r.new.Length) {
        throw "规则长度不等长：'$($r.old)'($($r.old.Length)) → '$($r.new)'($($r.new.Length))"
    }
}

$needles = @('ZhenAn', 'deepseek-harness', 'default-workspace', '.cargo', 'B:\Users', 'B:\dev')

function Get-Bytes([string]$s, [string]$enc) {
    if ($enc -eq 'utf16') { return [System.Text.Encoding]::Unicode.GetBytes($s) }
    return [System.Text.Encoding]::GetEncoding('latin1').GetBytes($s)
}

function Count-Pattern([byte[]]$data, [byte[]]$pat) {
    $n = 0; $limit = $data.Length - $pat.Length
    for ($i = 0; $i -le $limit; $i++) {
        if ($data[$i] -eq $pat[0]) {
            $ok = $true
            for ($j = 1; $j -lt $pat.Length; $j++) {
                if ($data[$i + $j] -ne $pat[$j]) { $ok = $false; break }
            }
            if ($ok) { $n++; $i += $pat.Length - 1 }
        }
    }
    return $n
}

function Replace-Pattern([byte[]]$data, [byte[]]$oldB, [byte[]]$newB) {
    if ($oldB.Length -ne $newB.Length) { throw "替换字节长度不等：$($oldB.Length) vs $($newB.Length)" }
    $hits = 0; $limit = $data.Length - $oldB.Length
    for ($i = 0; $i -le $limit; $i++) {
        if ($data[$i] -eq $oldB[0]) {
            $ok = $true
            for ($j = 1; $j -lt $oldB.Length; $j++) {
                if ($data[$i + $j] -ne $oldB[$j]) { $ok = $false; break }
            }
            if ($ok) {
                [Array]::Copy($newB, 0, $data, $i, $newB.Length)
                $hits++
                $i += $oldB.Length - 1
            }
        }
    }
    return $hits
}

function Measure-LeakBytes([byte[]]$data) {
    $total = 0
    foreach ($enc in @('latin1', 'utf16')) {
        foreach ($n in $needles) {
            $total += (Count-Pattern $data (Get-Bytes $n $enc))
        }
    }
    return $total
}

function Measure-LeakPair([byte[]]$data) {
    $ascii = 0; $utf16 = 0
    foreach ($n in $needles) {
        $ascii += (Count-Pattern $data (Get-Bytes $n 'latin1'))
        $utf16 += (Count-Pattern $data (Get-Bytes $n 'utf16'))
    }
    return @{ ascii = $ascii; utf16 = $utf16 }
}

$bytes = [System.IO.File]::ReadAllBytes($ExePath)
$pair0 = Measure-LeakPair $bytes
$before = $pair0.ascii + $pair0.utf16
if ($Check) {
    # 双维度分别输出：任一维度非 0 都算脏（审核口径：不能只扫 ASCII）
    Write-Output "LEAK-ASCII=$($pair0.ascii)"
    Write-Output "LEAK-UTF16=$($pair0.utf16)"
    Write-Output "LEAK-BEFORE=$before"
    if ($before -eq 0) { Write-Output 'SCRUB-RESULT=CLEAN'; exit 0 } else { Write-Output 'SCRUB-RESULT=DIRTY'; exit 2 }
}

$hitsAscii = 0; $hitsUtf16 = 0
foreach ($r in $rules) {
    $hitsAscii += (Replace-Pattern $bytes (Get-Bytes $r.old 'latin1') (Get-Bytes $r.new 'latin1'))
    $hitsUtf16 += (Replace-Pattern $bytes (Get-Bytes $r.old 'utf16')  (Get-Bytes $r.new 'utf16'))
}
[System.IO.File]::WriteAllBytes($ExePath, $bytes)

$after = Measure-LeakBytes $bytes
$sha = (Get-FileHash -LiteralPath $ExePath -Algorithm SHA256).Hash
Write-Output "LEAK-BEFORE=$before"
Write-Output "LEAK-AFTER=$after"
Write-Output "HITS_ASCII=$hitsAscii"
Write-Output "HITS_UTF16=$hitsUtf16"
Write-Output "SIZE=$($bytes.Length)"
Write-Output "SHA256=$sha"
if ($after -ne 0) { Write-Output 'SCRUB-RESULT=FAIL'; exit 1 }
Write-Output 'SCRUB-RESULT=PASS'
