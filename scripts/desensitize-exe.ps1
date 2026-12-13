param(
    [Parameter(Mandatory = $true)][string]$ExePath,
    [switch]$Check
)
# EasySSH 专用脱敏：与 Jmail 的同族脚本思路一致（等长替换，保留 PE 结构/偏移不变）
# 规则来源：2026-12-14 实测 dist/incoming-v5.3.10/EasySSH-5.3.10-portable.exe 泄露分布
#   B:\dev\.cargo\registry\src\...  ×850（panic 位置串）
#   B:\Users\ZhenAn\...            ×1
#   deepseek-harness / default-workspace 各 ×1
# 原则：old → new 必须**等长**（脚本会断言），只改字节内容不改长度，PE 段偏移/校验不受影响。
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $ExePath)) { throw "exe 不存在: $ExePath" }

$rules = @(
    @{ old = 'B:\dev\.cargo';            new = 'C:\buil\cargo' },
    @{ old = 'C:\Users\ZhenAn';          new = 'C:\Users\buildr' },
    @{ old = 'B:\Users\ZhenAn';          new = 'C:\Users\buildr' },
    @{ old = 'ZhenAn';                   new = 'user00' },
    @{ old = 'deepseek-harness';         new = 'localfixture-000' },
    @{ old = 'default-workspace';        new = 'sandbox-project00' }
)
foreach ($r in $rules) {
    if ($r.old.Length -ne $r.new.Length) {
        throw "规则长度不等长：'$($r.old)'($($r.old.Length)) → '$($r.new)'($($r.new.Length))"
    }
}

$pat = 'ZhenAn|\.cargo|deepseek-harness|default-workspace|B:\\Users|B:\\dev'
function Measure-Leak([string]$path) {
    $b = [System.IO.File]::ReadAllBytes($path)
    $s = [System.Text.Encoding]::GetEncoding('latin1').GetString($b)
    $hits = [regex]::Matches($s, $pat).Count
    return $hits
}

$before = Measure-Leak $ExePath
if ($Check) {
    Write-Output "LEAK-BEFORE=$before"
    if ($before -eq 0) { Write-Output 'SCRUB-RESULT=CLEAN'; exit 0 } else { Write-Output 'SCRUB-RESULT=DIRTY'; exit 2 }
}

$bytes = [System.IO.File]::ReadAllBytes($ExePath)
$latin = [System.Text.Encoding]::GetEncoding('latin1').GetString($bytes)
$orig  = $latin.Length
foreach ($r in $rules) { $latin = $latin.Replace($r.old, $r.new) }
if ($latin.Length -ne $orig) { throw "脱敏后长度变化：$orig → $($latin.Length)（等长替换被破坏）" }

$out = [System.Text.Encoding]::GetEncoding('latin1').GetBytes($latin)
if ($out.Length -ne $bytes.Length) { throw "字节长度变化：$($bytes.Length) → $($out.Length)" }
[System.IO.File]::WriteAllBytes($ExePath, $out)

$after = Measure-Leak $ExePath
$sha = (Get-FileHash -LiteralPath $ExePath -Algorithm SHA256).Hash
Write-Output "LEAK-BEFORE=$before"
Write-Output "LEAK-AFTER=$after"
Write-Output "SIZE=$($out.Length)"
Write-Output "SHA256=$sha"
if ($after -ne 0) { Write-Output 'SCRUB-RESULT=FAIL'; exit 1 }
Write-Output 'SCRUB-RESULT=PASS'
