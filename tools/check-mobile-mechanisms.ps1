# tools/check-mobile-mechanisms.ps1
#
# Mobile "mechanism gate" for EasySSH: i18n drift + design-token 3-way parity + bare-Text convergence.
# Spec: docs/mobile-ui-design.md 5.4 (build-time four-language key-set check) and 5.5 (no bare Text without maxLines).
#
# Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/check-mobile-mechanisms.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File tools/check-mobile-mechanisms.ps1 -Verbose
#
# Exit code: PASS=0, any gate FAIL=1. The last line is always: MECHANISM-GATE: PASS|FAIL
#
# NOTE ON ENCODING (read before editing):
#   This file is UTF-8 WITHOUT BOM on purpose. Windows PowerShell 5.1 decodes BOM-less .ps1 as ANSI
#   (GBK on zh-CN hosts), which corrupts non-ASCII string literals and breaks parsing at load time.
#   Therefore the source here is pure ASCII. All Chinese output comes from the node tools
#   (tools/gen-mobile-i18n.mjs / tools/gen-mobile-tokens.mjs); the console encoding is switched to
#   UTF-8 below so that output renders correctly on both PS 5.1 and PS 7.
#
# Bare-Text rule (5.5): every `Text(` call in android/.../ui/**/*.kt must carry maxLines on the same
# line or within the next 3 lines. EText( / TextButton( / TextField( / TextStyle( are excluded because
# `\bText\s*\(` cannot match them (`Text` is followed by an identifier char, not `(`).
# A non-zero count currently prints WARN only (legacy debt being converged); it does not fail the gate.

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
try { $PSNativeCommandUseErrorActionPreference = $false } catch { }
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
    $OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch {
    # Hosts without a console (CI) may reject encoding changes; ignore.
}

$Root = Split-Path -Parent $PSScriptRoot
Set-Location $Root

function Write-Section([string]$Title) {
    Write-Host ''
    Write-Host ("=" * 78) -ForegroundColor DarkGray
    Write-Host "== $Title" -ForegroundColor Cyan
    Write-Host ("=" * 78) -ForegroundColor DarkGray
}

function Invoke-NodeCheck {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Script,
        [Parameter(Mandatory)][string[]]$Arguments
    )
    Write-Section $Name
    $node = Get-Command node -ErrorAction SilentlyContinue
    if ($null -eq $node) {
        Write-Host "[FAIL] node not found in PATH (expected node-v24)" -ForegroundColor Red
        return [pscustomobject]@{ Name = $Name; Ok = $false; Detail = 'node missing' }
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    & node (Join-Path $Root $Script) @Arguments | Out-Host
    $code = $LASTEXITCODE
    $sw.Stop()
    if ($code -eq 0) {
        Write-Host ("[PASS] {0} ({1:N1}s)" -f $Name, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
        return [pscustomobject]@{ Name = $Name; Ok = $true; Detail = 'exit 0' }
    }
    Write-Host ("[FAIL] {0} (exit {1}, {2:N1}s)" -f $Name, $code, $sw.Elapsed.TotalSeconds) -ForegroundColor Red
    return [pscustomobject]@{ Name = $Name; Ok = $false; Detail = ("exit " + $code) }
}

function Get-BareTextViolations {
    param([Parameter(Mandatory)][string]$UiDir)
    $result = [pscustomobject]@{
        Files     = 0
        Calls     = 0
        Exempt    = 0
        Violation = @()
        PerFile   = @{}
    }
    # EText.kt is the text exit itself (5.5 "unico text exit"): its raw Text() passes maxLines
    # through a parameter, so a 3-line window cannot see it. Exempt the wrapper, keep business code strict.
    $exemptFiles = @('EText.kt')
    if (-not (Test-Path -LiteralPath $UiDir)) {
        return $result
    }
    $files = @(Get-ChildItem -LiteralPath $UiDir -Recurse -Filter *.kt -File -ErrorAction SilentlyContinue |
        Sort-Object FullName)
    $result.Files = $files.Count
    foreach ($f in $files) {
        $lines = [System.IO.File]::ReadAllLines($f.FullName)
        $rel = $f.FullName.Substring($Root.Length + 1).Replace('\', '/')
        $isExempt = $exemptFiles -contains $f.Name
        for ($i = 0; $i -lt $lines.Length; $i++) {
            $line = $lines[$i]
            $hits = [regex]::Matches($line, '\bText\s*\(')
            if ($hits.Count -eq 0) { continue }
            foreach ($m in $hits) {
                $before = ''
                if ($m.Index -gt 0) { $before = $line.Substring(0, $m.Index) }
                # Skip declarations and comments: fun Text(..., // Text(..., * Text(...
                if ($before -match '(fun|class|object|interface)\s+$') { continue }
                if ($before -match '^\s*(//|/\*|\*)') { continue }
                $result.Calls++
                if ($isExempt) { $result.Exempt++; continue }
                $tail = $line.Substring($m.Index)
                $hasMaxLines = $tail -match 'maxLines'
                if (-not $hasMaxLines) {
                    for ($k = 1; $k -le 3 -and ($i + $k) -lt $lines.Length; $k++) {
                        if ($lines[$i + $k] -match 'maxLines') { $hasMaxLines = $true; break }
                    }
                }
                if (-not $hasMaxLines) {
                    $result.Violation += ('{0}:{1}' -f $rel, ($i + 1))
                    if (-not $result.PerFile.ContainsKey($rel)) { $result.PerFile[$rel] = 0 }
                    $result.PerFile[$rel] = $result.PerFile[$rel] + 1
                }
            }
        }
    }
    return $result
}

$nodeVersion = 'n/a'
try { $nodeVersion = (& node --version 2>$null) } catch { $nodeVersion = 'n/a' }

Write-Host 'EasySSH mobile mechanism gate' -ForegroundColor White
Write-Host ("repo root : {0}" -f $Root)
Write-Host ("node      : {0}   powershell: {1}   time: {2}" -f $nodeVersion, $PSVersionTable.PSVersion, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))

$results = @()
$results += Invoke-NodeCheck -Name 'i18n drift (4-lang key sets + anchor translations)' -Script 'tools/gen-mobile-i18n.mjs' -Arguments @('--check')
$results += Invoke-NodeCheck -Name 'design tokens 3-way (spec vs harmony vs android)' -Script 'tools/gen-mobile-tokens.mjs' -Arguments @('--check')

# ---- Bare Text gate (WARN only) ------------------------------------------------
Write-Section 'bare Text gate (5.5: no Text() without maxLines in business UI)'
$uiDir = Join-Path $Root 'android/app/src/main/java/cn/easyssh/app/ui'
$scan = Get-BareTextViolations -UiDir $uiDir
Write-Host ("scanned {0} .kt files; Text( calls {1} (exempt in EText.kt: {2}); without maxLines {3}" -f $scan.Files, $scan.Calls, $scan.Exempt, $scan.Violation.Count)

if ($scan.Violation.Count -gt 0) {
    Write-Host ''
    Write-Host 'violations (file:line, max 40)' -ForegroundColor Yellow
    $scan.Violation | Select-Object -First 40 | ForEach-Object { Write-Host ("  {0}" -f $_) -ForegroundColor Yellow }
    if ($scan.Violation.Count -gt 40) {
        Write-Host ("  ... total {0} (preview limit 40)" -f $scan.Violation.Count) -ForegroundColor Yellow
    }
    Write-Host ''
    Write-Host 'per file' -ForegroundColor Yellow
    foreach ($kv in ($scan.PerFile.GetEnumerator() | Sort-Object Value -Descending)) {
        Write-Host ("  {0,-52} {1}" -f $kv.Key, $kv.Value) -ForegroundColor Yellow
    }
    Write-Host ''
    Write-Host ("[WARN] bare Text {0} - gate not blocked, converge to 0 later (5.5)" -f $scan.Violation.Count) -ForegroundColor Yellow
    $bareTextStatus = 'WARN'
} else {
    Write-Host '[PASS] no bare Text violation' -ForegroundColor Green
    $bareTextStatus = 'PASS'
}

# ---- Summary -------------------------------------------------------------------
Write-Section 'summary'
$gateOk = $true
foreach ($r in $results) {
    $status = 'PASS'
    if (-not $r.Ok) { $status = 'FAIL'; $gateOk = $false }
    $color = 'Green'
    if (-not $r.Ok) { $color = 'Red' }
    Write-Host ("  [{0}] {1} ({2})" -f $status, $r.Name, $r.Detail) -ForegroundColor $color
}
$btColor = 'Green'
if ($bareTextStatus -ne 'PASS') { $btColor = 'Yellow' }
Write-Host ("  [{0}] bare Text convergence ({1} findings, non-blocking)" -f $bareTextStatus, $scan.Violation.Count) -ForegroundColor $btColor

Write-Host ''
Write-Host 'convergence plan:' -ForegroundColor DarkGray
Write-Host '  1) new/changed UI must use EText (maxLines built in, default 1 + ellipsis);' -ForegroundColor DarkGray
Write-Host '  2) replace legacy bare Text per file; when the count reaches 0 the WARN disappears;' -ForegroundColor DarkGray
Write-Host '  3) then flip this block to blocking (Violation.Count -gt 0 => FAIL).' -ForegroundColor DarkGray

$final = 'PASS'
if (-not $gateOk) { $final = 'FAIL' }
$finalColor = 'Green'
if (-not $gateOk) { $finalColor = 'Red' }
Write-Host ''
Write-Host ("MECHANISM-GATE: {0}" -f $final) -ForegroundColor $finalColor
if ($gateOk) { exit 0 } else { exit 1 }
