# publish-win.ps1 —— EasySSH site publish via Windows OpenSSH (GW-CONSOLE-20261203)
# Same contract as publish-site.sh: webroot backup -> scp -> chown www:www + 644 -> smoke.
# ASCII-only source on purpose (PS5.1 reads BOM-less scripts as ANSI). Run with any PS 5.1+.
$ErrorActionPreference = 'Stop'
$key  = Join-Path $env:TEMP 'k_ezssh_win'
$site = 'B:\Users\ZhenAn\Documents\deepseek-harness\default-workspace\EasySSH\site-server\site'
$h    = 'root@la.trae.show'
$port = '4685'
$web  = '/www/wwwroot/easyssh.cn'
$stamp = Get-Date -Format 'yyyyMMddHHmm'
$sshArgs = @('-i', $key, '-p', $port, '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=10')
$files = @('admin.html', 'gw-admin-console.html', 'assets/data/site-updates.json', 'api/gateway/console.php')

foreach ($f in $files) {
  $src = Join-Path $site ($f -replace '/', '\')
  if (-not (Test-Path -LiteralPath $src)) { throw "missing source: $src" }
  $remote = "$web/$f"
  Write-Host "== $f =="
  & ssh @sshArgs $h "[ -f $remote ] && cp -a $remote $remote.bak-$stamp || true"
  if ($LASTEXITCODE -ne 0) { throw "backup ssh failed for $f" }
  & scp -q -i $key -P $port -o StrictHostKeyChecking=accept-new $src "${h}:$remote"
  if ($LASTEXITCODE -ne 0) { throw "scp failed for $f" }
  & ssh @sshArgs $h "chown www:www $remote && chmod 644 $remote && echo published: $f"
  if ($LASTEXITCODE -ne 0) { throw "perm ssh failed for $f" }
}
Write-Host "== server-side smoke =="
# python one-liner built ASCII-only; the label is U+7F51 U+5173 U+4EE3 U+4E0B U+7BA1 U+7406 U+53F0
$py = 'import json;d=json.load(open("{0}"));print("current",d["current"]);t=open("{1}",encoding="utf-8").read();a=open("{2}",encoding="utf-8").read();s="\u7f51\u5173\u4ee3\u4e0b\u7ba1\u7406\u53f0";print("console_title_ok",s in t);print("admin_link_ok",s in a)'
$py = $py -f "$web/assets/data/site-updates.json", "$web/gw-admin-console.html", "$web/admin.html"
& ssh @sshArgs $h ("php -l $web/api/gateway/console.php | tail -1; python3 -c '" + $py + "'")
Write-Host "DONE EasySSH publish-win"
