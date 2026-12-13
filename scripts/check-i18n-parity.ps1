# i18n parity 校验（i18n-quad 四语版）：
# 1) harmony common/i18n.ets 运行时最终词典（Dict 主段 ∪ PageDict merge ∪ E5 追加）
#    的 ZH/TW/EN/KO 四段 key 集合必须完全一致；
# 2) TerminalPage.ets 的 MOBILE_TERM_DICT（zh/tw/en/ko 四段）同样校验；
# 3) rawfile Web 层词典三段（zh/en/ko）只报数量（Web 层暂无 TW 段，tw→zh 映射回退）。
$ErrorActionPreference = 'Stop'
$i18nPath = 'harmony\entry\src\main\ets\common\i18n.ets'
$src = Get-Content $i18nPath -Raw -Encoding UTF8

# Dict 主段 key
function GetBaseKeys($name) {
  $m = [regex]::Match($script:src, "const ${name}: Dict = \{(.*?)\n\};", 'Singleline')
  if (-not $m.Success) { throw "dict block $name not found in $i18nPath" }
  [regex]::Matches($m.Groups[1].Value, "'([A-Za-z][A-Za-z0-9_.]+)':") | ForEach-Object { $_.Groups[1].Value }
}
# PageDict 语言段 key（仅 zh/en/ko 段参与 merge；TW 段为全量直写不走 merge）
function GetPageKeys($page, $lang) {
  $m = [regex]::Match($script:src, "const ${page}: PageDict = \{(.*?)\n\};", 'Singleline')
  if (-not $m.Success) { throw "page dict $page not found" }
  $lm = [regex]::Match($m.Groups[1].Value, "(?s)  ${lang}: \{(.*?)\n  \},")
  if (-not $lm.Success) { throw "page dict $page has no '$lang' segment" }
  [regex]::Matches($lm.Groups[1].Value, "'([A-Za-z][A-Za-z0-9_.]+)':") | ForEach-Object { $_.Groups[1].Value }
}
# E5 追加（ZH['key'] = '…' 形式）
function GetTailKeys($name) {
  [regex]::Matches($script:src, "${name}\['([A-Za-z][A-Za-z0-9_.]+)'\] = '") | ForEach-Object { $_.Groups[1].Value }
}
# 运行时最终 key 集 = 主段 ∪ merge（同名 key 以主段为准，集合意义相同） ∪ 追加
function GetFinalKeys($seg) {
  $lang = @{ 'ZH' = 'zh'; 'TW' = ''; 'EN' = 'en'; 'KO' = 'ko' }[$seg]
  $ks = @(GetBaseKeys $seg)
  if ($lang -ne '') {
    foreach ($pg in 'PG_SFTP', 'PG_TRANSFER', 'PG_TOOLS', 'PG_ME') { $ks += GetPageKeys $pg $lang }
  }
  $ks += GetTailKeys $seg
  $ks | Sort-Object -Unique
}

$zh = GetFinalKeys 'ZH'; $tw = GetFinalKeys 'TW'; $en = GetFinalKeys 'EN'; $ko = GetFinalKeys 'KO'
"i18n.ets final ZH=$($zh.Count) TW=$($tw.Count) EN=$($en.Count) KO=$($ko.Count)"

$fail = 0
foreach ($p in @(@('TW', $tw), @('EN', $en), @('KO', $ko))) {
  $miss = $zh | Where-Object { $_ -notin $p[1] }
  if ($miss) { $fail++; "[FAIL] $($p[0]) missing vs ZH: $($miss -join ', ')" }
  else { "[ OK ] $($p[0]): full parity with ZH" }
}
foreach ($p in @(@('TW', $tw), @('EN', $en), @('KO', $ko))) {
  $extra = $p[1] | Where-Object { $_ -notin $zh }
  if ($extra) { $fail++; "[FAIL] $($p[0]) extra vs ZH: $($extra -join ', ')" }
}

# TerminalPage MOBILE_TERM_DICT 四段（Record<string, MobileTermDictTable>）
$tp = Get-Content 'harmony\entry\src\main\ets\pages\TerminalPage.ets' -Raw -Encoding UTF8
$m = [regex]::Match($tp, "export const MOBILE_TERM_DICT: Record<string, MobileTermDictTable> = \{(.*?)\n\};", 'Singleline')
if (-not $m.Success) { throw 'MOBILE_TERM_DICT block not found' }
$dictSrc = $m.Groups[1].Value
$termKeys = @{}
foreach ($lang in 'zh', 'tw', 'en', 'ko') {
  $lm = [regex]::Match($dictSrc, "'${lang}': \{(.*?)\n  \},", 'Singleline')
  if (-not $lm.Success) { $lm = [regex]::Match($dictSrc, "'${lang}': \{(.*?)\n  \}", 'Singleline') }
  if (-not $lm.Success) { $fail++; "[FAIL] MOBILE_TERM_DICT missing segment '${lang}'"; continue }
  $ks = [regex]::Matches($lm.Groups[1].Value, "'([A-Za-z][A-Za-z0-9_.]+)':") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
  $termKeys[$lang] = $ks
  "MOBILE_TERM_DICT ${lang}: $($ks.Count) keys"
}
$ref = $termKeys['zh']
foreach ($lang in 'tw', 'en', 'ko') {
  $ks = $termKeys[$lang]
  if ($null -eq $ks) { continue }
  $miss = $ref | Where-Object { $_ -notin $ks }
  $extra = $ks | Where-Object { $_ -notin $ref }
  if ($miss -or $extra) { $fail++; "[FAIL] term.${lang} mismatch missing=[$($miss -join ', ')] extra=[$($extra -join ', ')]" }
  else { "[ OK ] term.${lang}: full parity with zh" }
}

# rawfile Web 层词典（zh/en/ko 三段，tw 经 ui-lang.ets 映射回 zh）
foreach ($f in 'nterm\index.html', 'terminal\index.html') {
  $h = Get-Content "harmony\entry\src\main\resources\rawfile\$f" -Raw -Encoding UTF8
  foreach ($lang in 'en', 'zh', 'ko') {
    $m = [regex]::Match($h, "(?s)\n    ${lang}: \{(.*?)\n    \}")
    $keys = [regex]::Matches($m.Groups[1].Value, "^\s*([A-Za-z0-9_]+):", 'Multiline') | ForEach-Object { $_.Groups[1].Value }
    "web ${f} ${lang}: $($keys.Count) keys"
  }
}

if ($fail -gt 0) { Write-Host "RESULT: FAIL ($fail problem(s))" -ForegroundColor Red; exit 1 }
Write-Host 'RESULT: ALL GREEN (i18n.ets ZH/TW/EN/KO + MOBILE_TERM_DICT four-segment parity)' -ForegroundColor Green
