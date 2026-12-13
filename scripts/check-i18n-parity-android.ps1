# 安卓 i18n parity 校验（i18n-quad 四语版）：
# values/（zh-CN 默认）· values-zh-rTW/ · values-en/ · values-ko/ 四个 strings.xml
# key 集合必须完全一致；顺带校验 XML 可解析与占位符（%1$s / %1$d 等）一致。
$ErrorActionPreference = 'Stop'
$base = 'android\app\src\main\res'
$files = @{
  'zh-CN' = "$base\values\strings.xml"
  'zh-TW' = "$base\values-zh-rTW\strings.xml"
  'en'    = "$base\values-en\strings.xml"
  'ko'    = "$base\values-ko\strings.xml"
}

$dicts = @{}
foreach ($lang in $files.Keys) {
  $p = $files[$lang]
  if (-not (Test-Path $p)) { Write-Host "[FAIL] missing file: $p" -ForegroundColor Red; exit 1 }
  [xml]$xml = Get-Content $p -Raw -Encoding UTF8
  $map = @{}
  foreach ($s in $xml.resources.string) { $map[$s.name] = [string]$s.'#text' }
  $dicts[$lang] = $map
  "${lang}: $($map.Count) keys"
}

$fail = 0
$ref = $dicts['zh-CN']
foreach ($lang in 'zh-TW', 'en', 'ko') {
  $m = $dicts[$lang]
  $miss = $ref.Keys | Where-Object { -not $m.ContainsKey($_) }
  $extra = $m.Keys | Where-Object { -not $ref.ContainsKey($_) }
  if ($miss -or $extra) {
    $fail++
    "[FAIL] $lang key mismatch missing=[$($miss -join ', ')] extra=[$($extra -join ', ')]"
  } else {
    "[ OK ] ${lang}: full parity with zh-CN"
  }
}

# 占位符一致性（如 %1$s / %1$d 必须四语同现，防崩溃）
foreach ($k in $ref.Keys) {
  $ph = [regex]::Matches($ref[$k], '%\d+\$[sd]') | ForEach-Object { $_.Value } | Sort-Object
  if ($ph.Count -eq 0) { continue }
  foreach ($lang in 'zh-TW', 'en', 'ko') {
    $v = $dicts[$lang][$k]
    $ph2 = [regex]::Matches($v, '%\d+\$[sd]') | ForEach-Object { $_.Value } | Sort-Object
    if ((($ph -join ',') -ne ($ph2 -join ','))) {
      $fail++
      "[FAIL] $lang '$k' placeholder mismatch: zh-CN=[$($ph -join ',')] $lang=[$($ph2 -join ',')]"
    }
  }
}

if ($fail -gt 0) { Write-Host "RESULT: FAIL ($fail problem(s))" -ForegroundColor Red; exit 1 }
Write-Host 'RESULT: ALL GREEN (Android zh-CN/zh-TW/en/ko strings.xml parity + placeholders)' -ForegroundColor Green
