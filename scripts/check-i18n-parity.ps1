$src = Get-Content 'harmony\entry\src\main\ets\common\i18n.ets' -Raw
function GetKeys($name) {
  $m = [regex]::Match($src, "const ${name}: Dict = \{(.*?)\n\};", 'Singleline')
  [regex]::Matches($m.Groups[1].Value, "'([A-Za-z][A-Za-z0-9_.]+)':") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
}
$zh = GetKeys 'ZH'; $en = GetKeys 'EN'; $ko = GetKeys 'KO'
"ZH=$($zh.Count) EN=$($en.Count) KO=$($ko.Count)"
foreach ($p in @(@('EN',$en), @('KO',$ko))) {
  $miss = $zh | Where-Object { $_ -notin $p[1] }
  if ($miss) { "$($p[0]) missing vs ZH: $($miss -join ', ')" } else { "$($p[0]): full parity with ZH" }
}
$extra = $en | Where-Object { $_ -notin $zh }
if ($extra) { "EN extra: $($extra -join ', ')" }
# web dicts
foreach ($f in 'nterm\index.html','terminal\index.html') {
  $h = Get-Content "harmony\entry\src\main\resources\rawfile\$f" -Raw
  foreach ($lang in 'en','zh','ko') {
    $m = [regex]::Match($h, "(?s)\n    ${lang}: \{(.*?)\n    \}")
    $keys = [regex]::Matches($m.Groups[1].Value, "^\s*([A-Za-z0-9_]+):", 'Multiline') | ForEach-Object { $_.Groups[1].Value }
    "web $f ${lang}: $($keys.Count) keys"
  }
}
