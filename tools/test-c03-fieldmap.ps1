# tools/test-c03-fieldmap.ps1 - 离线单测：用当次 fixture 断言编辑页字段映射
# 依据 docs/it-v535b/fixture-c03-top.xml（2026-12-12 21:25 真机 dump）
param([string]$Fixture = 'docs\it-v535b\fixture-c03-top.xml')
$Root = Split-Path -Parent $PSScriptRoot
$path = Join-Path $Root $Fixture
if (-not (Test-Path $path)) { Write-Output 'FAIL: fixture not found'; exit 2 }

[xml]$x = Get-Content $path -Raw -Encoding UTF8
$eds = $x.SelectNodes('//node[@class="android.widget.EditText"]')
Write-Output ('EditText count = ' + $eds.Count)
$rows = @()
foreach ($e in $eds) {
    $m = [regex]::Match($e.bounds, '\[(\d+),(\d+)\]\[(\d+),(\d+)\]')
    $rows += [pscustomobject]@{
        y  = [int]$m.Groups[2].Value
        cx = [int](([int]$m.Groups[1].Value + [int]$m.Groups[3].Value) / 2)
        cy = [int](([int]$m.Groups[2].Value + [int]$m.Groups[4].Value) / 2)
        t  = $e.text
    }
}
$sorted = $rows | Sort-Object y, cx
$i = 0
foreach ($r in $sorted) { $i++; Write-Output ("  [$i] y=$($r.y) center=($($r.cx),$($r.cy)) text='$($r.t)'") }

# 断言：本页字段顺序 = 名称 / 主机地址 / 端口 / 用户名 / 备注 / 分组
$expect = @(
    @{ idx = 1; label = '名称';   init = '' },
    @{ idx = 2; label = '主机地址'; init = '' },
    @{ idx = 3; label = '端口';    init = '22' },
    @{ idx = 4; label = '用户名';  init = 'root' },
    @{ idx = 5; label = '备注';    init = '' },
    @{ idx = 6; label = '分组';    init = '' }
)
$fail = 0
if ($sorted.Count -ne 6) { Write-Output ('FAIL: expect 6 EditText, got ' + $sorted.Count); $fail++ }
foreach ($e in $expect) {
    if ($e.idx -gt $sorted.Count) { continue }
    $got = $sorted[$e.idx - 1].t
    if ($got -ne $e.init) { Write-Output ("FAIL: field[$($e.idx)] $($e.label) init expect='$($e.init)' got='$got'"); $fail++ }
    else { Write-Output ("PASS: field[$($e.idx)] $($e.label) init='$got'") }
}
# 断言：标签文本都在（防止读到别的页面）
foreach ($label in @('名称', '主机地址', '端口', '用户名', '备注', '分组')) {
    if (-not ($x.SelectNodes("//node[@text='$label']"))) { Write-Output ("FAIL: label missing: $label"); $fail++ }
}
Write-Output ('RESULT=' + $(if ($fail -eq 0) { 'PASS' } else { 'FAIL' }) + ' failures=' + $fail)
exit $(if ($fail -eq 0) { 0 } else { 1 })
