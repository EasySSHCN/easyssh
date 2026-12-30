# mobile-ota-verify-live.ps1 —— EasySSH 统一 mobile OTA 线上回读门禁（easymobile-ota-v1）
#
# 依据：docs/六项目手机端OTA方案-20261219.md §2/§6、docs/ota-m0-manifest-harmony-baseline-20261219.md §5。
# 作用：对已发布的线上清单做只读回读验证（不写任何文件、不修改服务端）：
#   1) GET manifest 原始字节与 GET <ManifestUrl>.sig；先按原始字节用内嵌公钥 Ed25519 验签，再解析 JSON
#   2) schema 必须 easymobile-ota-v1；platforms.android 的 appId/variants 字段基本完整；-ExpectVersion 若指定必须存在
#   3) Content-Type（manifest 必须 JSON；sig 允许 application/octet-stream 或 text/plain）
#   4) Cache-Control 必须含 no-cache（缺 must-revalidate 记 WARN，不阻断）
#   5) LegacyUrl（旧 /ota/android/manifest.json）必须 HTTP 200（仅看状态，避免中断存量客户端）
#   6) 每个“存在”的平台：appId 必须正确、variants 必须非空（variants:[] 直接 FAIL）；平台完全缺失不 FAIL，
#      但 android/harmony 至少一个存在且非空。Android/Harmony variant 字段按 schema 逐项校验
#      （Harmony 用 api>0、abi=arm64-v8a）。每个 variant：URL 必须 https；HEAD 取长度（若支持）；
#      除非 -SkipPackageDownload 则 GET 全量流式下载计算 sha256/size 与 manifest 比对。
#      包内容不落盘（边读边算），不长期留存。
# 全部通过输出 MOBILE-OTA-LIVE=PASS；否则 MOBILE-OTA-LIVE=FAIL reason=... 并 exit 1。
# 兼容 Windows PowerShell 5.1；本文件含中文，必须保存为 UTF-8 **带 BOM**。
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-verify-live.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-verify-live.ps1 -ExpectVersion 5.4.0
#   powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-verify-live.ps1 -SkipPackageDownload
param(
    [string]$ManifestUrl = 'https://easyssh.cn/ota/mobile/manifest.json',
    [string]$LegacyUrl = 'https://easyssh.cn/ota/android/manifest.json',
    [string]$ExpectVersion = '',
    [switch]$SkipPackageDownload,
    [int]$TimeoutSec = 20
)

$ErrorActionPreference = 'Stop'
$script:EmbeddedPubKeyB64 = '8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I='
$script:AppId = 'cn.easyssh.app'
$script:SchemaName = 'easymobile-ota-v1'
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Ascii = [System.Text.Encoding]::ASCII
$script:Failures = New-Object System.Collections.ArrayList
$script:CheckCount = 0

# 共享 Ed25519 实现（与 mobile-ota-publish.ps1 / 旧发布脚本同一套算法）
. (Join-Path $PSScriptRoot 'lib\ota-ed25519.ps1')

# PowerShell 5.1 默认可能未启用 TLS 1.2
try {
    if ([Enum]::IsDefined([System.Net.SecurityProtocolType], 'Tls12')) {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    }
} catch { }

# ============================ 输出辅助 ============================
function Add-Check([bool]$Ok, [string]$Name, [string]$Detail) {
    $script:CheckCount++
    if ($Ok) {
        Write-Output ("[PASS] {0}: {1}" -f $Name, $Detail)
    } else {
        Write-Output ("[FAIL] {0}: {1}" -f $Name, $Detail)
        [void]$script:Failures.Add("${Name}: $Detail")
    }
}

function Add-Note([string]$Level, [string]$Name, [string]$Detail) {
    Write-Output ("[{0}] {1}: {2}" -f $Level, $Name, $Detail)
}

# ============================ HTTP（HttpWebRequest，不落盘） ============================
function New-HttpRequest([string]$Url, [string]$Method, [int]$TimeoutSec) {
    $req = [System.Net.HttpWebRequest][System.Net.WebRequest]::Create($Url)
    $req.Method = $Method
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $req.AllowAutoRedirect = $true
    $req.UserAgent = 'EasySSH-mobile-ota-verify-live/1.0'
    return $req
}

function Get-WebFailureStatus($WebException) {
    $code = 0
    try {
        if ($WebException.Response) {
            $code = [int]$WebException.Response.StatusCode
            $WebException.Response.Close()
        }
    } catch { }
    return $code
}

# GET 小文件（manifest / .sig）到内存，返回原始字节与响应头
function Get-HttpBytes([string]$Url, [int]$TimeoutSec) {
    $req = New-HttpRequest $Url 'GET' $TimeoutSec
    $resp = $null
    try {
        try {
            $resp = [System.Net.HttpWebResponse]$req.GetResponse()
        } catch [System.Net.WebException] {
            $code = Get-WebFailureStatus $_.Exception
            if ($code -gt 0) { throw "HTTP $code ($Url)" }
            throw $_.Exception.Message
        }
        $status = [int]$resp.StatusCode
        if ($status -ne 200) { throw "HTTP $status ($Url)" }
        $ct = ''
        try { $ct = [string]$resp.ContentType } catch { }
        $cc = ''
        try { $cc = [string]$resp.Headers['Cache-Control'] } catch { }
        $stream = $resp.GetResponseStream()
        $ms = New-Object System.IO.MemoryStream
        $buf = New-Object byte[] 81920
        try {
            while (($n = $stream.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) }
        } finally {
            $stream.Dispose()
        }
        $bytes = $ms.ToArray()
        $ms.Dispose()
        return [pscustomobject]@{
            Bytes        = $bytes
            StatusCode   = $status
            ContentType  = $ct
            CacheControl = $cc
            Length       = [long]$bytes.Length
        }
    } finally {
        if ($resp) { $resp.Close() }
    }
}

# HEAD 取 Content-Length（若支持）；不读取响应体
function Get-HttpHeadLength([string]$Url, [int]$TimeoutSec) {
    $req = $null
    $resp = $null
    try {
        $req = New-HttpRequest $Url 'HEAD' $TimeoutSec
        $resp = [System.Net.HttpWebResponse]$req.GetResponse()
        $status = [int]$resp.StatusCode
        $len = $resp.ContentLength
        return [pscustomobject]@{ Ok = $true; StatusCode = $status; ContentLength = [long]$len; Error = '' }
    } catch [System.Net.WebException] {
        $code = Get-WebFailureStatus $_.Exception
        return [pscustomobject]@{ Ok = $false; StatusCode = $code; ContentLength = [long]-1; Error = $_.Exception.Message }
    } catch {
        return [pscustomobject]@{ Ok = $false; StatusCode = 0; ContentLength = [long]-1; Error = $_.Exception.Message }
    } finally {
        if ($resp) { $resp.Close() }
    }
}

# GET 全量流式下载：边读边算 SHA-256 与字节数，不落盘
function Get-HttpPackageDigest([string]$Url, [int]$TimeoutSec) {
    $req = New-HttpRequest $Url 'GET' $TimeoutSec
    $resp = $null
    try {
        try {
            $resp = [System.Net.HttpWebResponse]$req.GetResponse()
        } catch [System.Net.WebException] {
            $code = Get-WebFailureStatus $_.Exception
            if ($code -gt 0) { throw "HTTP $code ($Url)" }
            throw $_.Exception.Message
        }
        $status = [int]$resp.StatusCode
        if ($status -ne 200) { throw "HTTP $status ($Url)" }
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $total = [long]0
        $hex = ''
        try {
            $stream = $resp.GetResponseStream()
            try {
                $buf = New-Object byte[] 262144
                while (($n = $stream.Read($buf, 0, $buf.Length)) -gt 0) {
                    [void]$sha.TransformBlock($buf, 0, $n, $buf, 0)
                    $total += $n
                }
            } finally {
                $stream.Dispose()
            }
            [void]$sha.TransformFinalBlock((New-Object byte[] 0), 0, 0)
            $hashBytes = $sha.Hash
            $hex = (($hashBytes | ForEach-Object { $_.ToString('x2') }) -join '')
        } finally {
            $sha.Dispose()
        }
        return [pscustomobject]@{ Sha256 = $hex; Size = $total }
    } finally {
        if ($resp) { $resp.Close() }
    }
}

# 仅取状态码（GET 后立即关闭响应，不读 body）
function Get-HttpStatusCode([string]$Url, [int]$TimeoutSec) {
    $req = New-HttpRequest $Url 'GET' $TimeoutSec
    $resp = $null
    try {
        try {
            $resp = [System.Net.HttpWebResponse]$req.GetResponse()
            return [int]$resp.StatusCode
        } catch [System.Net.WebException] {
            $code = Get-WebFailureStatus $_.Exception
            if ($code -gt 0) { return $code }
            throw $_.Exception.Message
        }
    } finally {
        if ($resp) { $resp.Close() }
    }
}

# ============================ 字段完整性（按平台 schema） ============================
function Get-VariantProblems($V, [string]$Plat) {
    $probs = @()
    foreach ($f in @('version', 'url', 'sha256', 'abi', 'channel', 'minVersion', 'publishedAt')) {
        $p = $V.PSObject.Properties[$f]
        if ($null -eq $p -or [string]::IsNullOrWhiteSpace([string]$p.Value)) { $probs += "缺 $f" }
    }
    $pn = $V.PSObject.Properties['notes']
    if ($null -eq $pn -or [string]::IsNullOrEmpty([string]$pn.Value)) { $probs += 'notes 为空' }
    foreach ($f in @('versionCode', 'size', 'rolloutPercent')) {
        if ($null -eq $V.PSObject.Properties[$f]) { $probs += "缺 $f" }
    }
    if ($null -ne $V.PSObject.Properties['versionCode']) {
        try { if ([long]$V.versionCode -le 0) { $probs += 'versionCode<=0' } } catch { $probs += 'versionCode 非整数' }
    }
    if ($null -ne $V.PSObject.Properties['size']) {
        try { if ([long]$V.size -le 0) { $probs += 'size<=0' } } catch { $probs += 'size 非整数' }
    }
    if ($null -ne $V.PSObject.Properties['rolloutPercent']) {
        try {
            $rp = [int]$V.rolloutPercent
            if ($rp -lt 0 -or $rp -gt 100) { $probs += 'rolloutPercent 越界' }
        } catch { $probs += 'rolloutPercent 非整数' }
    }
    if ($Plat -eq 'android') {
        if ($null -eq $V.PSObject.Properties['minSdk']) {
            $probs += '缺 minSdk'
        } else {
            try { if ([int]$V.minSdk -lt 1) { $probs += 'minSdk<1' } } catch { $probs += 'minSdk 非整数' }
        }
    } elseif ($Plat -eq 'harmony') {
        if ($null -eq $V.PSObject.Properties['api']) {
            $probs += '缺 api'
        } else {
            try { if ([int]$V.api -le 0) { $probs += 'api<=0' } } catch { $probs += 'api 非整数' }
        }
        if ($null -ne $V.PSObject.Properties['abi'] -and ([string]$V.abi -ne 'arm64-v8a')) {
            $probs += "Harmony abi 必须为 arm64-v8a（实际 $($V.abi)）"
        }
    }
    if ($null -ne $V.PSObject.Properties['channel'] -and ([string]$V.channel -notin @('stable', 'beta'))) {
        $probs += "channel 非法($($V.channel))"
    }
    if ($null -ne $V.PSObject.Properties['sha256'] -and ([string]$V.sha256 -notmatch '^[0-9a-fA-F]{64}$')) {
        $probs += 'sha256 非 64 位 hex'
    }
    return $probs
}

# ============================ 主流程 ============================
try {
    if ($TimeoutSec -lt 1) { throw "-TimeoutSec 必须 >= 1（实际 $TimeoutSec）" }
    if (-not $ManifestUrl) { throw '缺少 -ManifestUrl' }
    if (-not $LegacyUrl) { throw '缺少 -LegacyUrl' }
    try { $null = [Uri]$ManifestUrl } catch { throw "ManifestUrl 非合法绝对地址: $ManifestUrl" }
    try { $null = [Uri]$LegacyUrl } catch { throw "LegacyUrl 非合法绝对地址: $LegacyUrl" }

    # --- 1) 拉取 manifest 与 .sig 原始字节 ---
    $manifestResp = $null
    try {
        $manifestResp = Get-HttpBytes $ManifestUrl $TimeoutSec
        Add-Check $true 'manifest.http' "HTTP 200 bytes=$($manifestResp.Length)"
    } catch {
        Add-Check $false 'manifest.http' $_.Exception.Message
        throw "manifest 获取失败: $($_.Exception.Message)"
    }

    # Content-Type：manifest 必须 JSON
    $mct = [string]$manifestResp.ContentType
    $mctOk = ($mct -match '^\s*(application/json|application/[a-z0-9.+-]+\+json|text/json)\b')
    Add-Check $mctOk 'manifest.content-type' "Content-Type='$mct'"

    # Cache-Control：必须含 no-cache；尽量含 must-revalidate
    $mcc = [string]$manifestResp.CacheControl
    $noCacheOk = ($mcc -match '(?i)(^|[,\s])no-cache([,\s]|$)')
    Add-Check $noCacheOk 'manifest.cache-control' "Cache-Control='$mcc'（需含 no-cache）"
    if ($noCacheOk) {
        if ($mcc -match '(?i)(^|[,\s])must-revalidate([,\s]|$)') {
            Add-Note 'PASS' 'manifest.must-revalidate' "Cache-Control='$mcc'"
        } else {
            Add-Note 'WARN' 'manifest.must-revalidate' "Cache-Control='$mcc' 缺 must-revalidate（建议 no-cache, must-revalidate）"
        }
    }

    $sigUrl = $ManifestUrl + '.sig'
    $sigResp = $null
    try {
        $sigResp = Get-HttpBytes $sigUrl $TimeoutSec
        Add-Check $true 'sig.http' "HTTP 200 bytes=$($sigResp.Length)"
    } catch {
        Add-Check $false 'sig.http' $_.Exception.Message
        throw "sig 获取失败: $($_.Exception.Message)"
    }

    $sct = [string]$sigResp.ContentType
    $sctOk = ($sct -match '^\s*(application/octet-stream|text/plain)(\s*;|$)')
    Add-Check $sctOk 'sig.content-type' "Content-Type='$sct'（允许 application/octet-stream / text/plain）"

    # --- 2) 先验签原始字节（先于 JSON 解析） ---
    $sigBytes = $null
    $sigDecodeOk = $false
    $sigDecodeErr = ''
    try {
        $sigText = $script:Ascii.GetString($sigResp.Bytes).Trim()
        if ($sigText -notmatch '^[A-Za-z0-9+/]+=*$') { throw '含非 base64 字符或非单行内容' }
        $sigBytes = [Convert]::FromBase64String($sigText)
        if ($sigBytes.Length -ne 64) { throw "解码长度 $($sigBytes.Length) != 64" }
        $sigDecodeOk = $true
    } catch {
        $sigDecodeErr = $_.Exception.Message
    }
    if (-not $sigDecodeOk) {
        Add-Check $false 'sig.base64' $sigDecodeErr
        throw "sig 格式非法: $sigDecodeErr"
    }
    Add-Check $true 'sig.base64' 'base64 解码 64 字节'

    $pubKey = [Convert]::FromBase64String($script:EmbeddedPubKeyB64)
    $sigVerifyOk = $false
    try {
        $sigVerifyOk = Invoke-Ed25519Verify $pubKey $manifestResp.Bytes $sigBytes
    } catch {
        $sigVerifyOk = $false
    }
    Add-Check $sigVerifyOk 'manifest.signature' "原始字节 Ed25519 验签（公钥指纹 $(Get-Ed25519Fingerprint $pubKey)）"
    if (-not $sigVerifyOk) { throw 'manifest 原始字节验签失败（拒绝解析 JSON）' }

    # --- 3) 验签通过后才解析 JSON ---
    $manifestText = $script:Utf8NoBom.GetString($manifestResp.Bytes)
    $manifest = $null
    try {
        $manifest = $manifestText | ConvertFrom-Json
    } catch {
        Add-Check $false 'manifest.json' $_.Exception.Message
        throw "manifest 不是合法 JSON: $($_.Exception.Message)"
    }
    Add-Check ($null -ne $manifest) 'manifest.json' '解析成功'

    $schemaOk = ($manifest.schema -eq $script:SchemaName)
    Add-Check $schemaOk 'manifest.schema' "schema=$($manifest.schema)（要求 $($script:SchemaName)）"
    if (-not $schemaOk) { throw "manifest schema 非 $($script:SchemaName)" }

    # --- P1-2：每个“存在”的平台都必须 appId 正确且 variants 非空；平台缺失不 FAIL，但至少一个平台存在且非空 ---
    $presentPlatforms = @()
    $allVariantsForVersion = @()
    foreach ($pname in @('android', 'harmony')) {
        $pf = $null
        try { $pf = $manifest.platforms.$pname } catch { }
        if ($null -eq $pf) { continue }
        Add-Check ([string]$pf.appId -eq $script:AppId) "$pname.appId" "appId=$($pf.appId)（要求 $($script:AppId)）"
        $pvars = @()
        if ($null -ne $pf.variants) { $pvars = @($pf.variants) }
        Add-Check ($pvars.Count -gt 0) "$pname.variants" "count=$($pvars.Count)"
        if ($pvars.Count -gt 0) {
            $presentPlatforms += [pscustomobject]@{ Name = $pname; Variants = $pvars }
            foreach ($pv in $pvars) { $allVariantsForVersion += $pv }
        }
    }
    $presentNames = @()
    foreach ($pe in $presentPlatforms) { $presentNames += $pe.Name }
    $pnDetail = '(无)'
    if ($presentNames.Count -gt 0) { $pnDetail = $presentNames -join ',' }
    Add-Check ($presentPlatforms.Count -gt 0) 'platforms.nonEmpty' "存在且非空的平台: $pnDetail"

    if ($ExpectVersion) {
        $hit = @($allVariantsForVersion | Where-Object { [string]$_.version -eq $ExpectVersion })
        Add-Check ($hit.Count -gt 0) 'platforms.expectVersion' "期望 $ExpectVersion，匹配 $($hit.Count) 个 variant"
    }

    # --- 4) 旧入口 LegacyUrl 必须 HTTP 200（仅状态） ---
    try {
        $legacyCode = Get-HttpStatusCode $LegacyUrl $TimeoutSec
        Add-Check ($legacyCode -eq 200) 'legacy.status' "HTTP $legacyCode ($LegacyUrl)"
    } catch {
        Add-Check $false 'legacy.status' "请求失败: $($_.Exception.Message) ($LegacyUrl)"
    }

    # --- 5) 每个存在平台的每个 variant：字段完整性 + https URL + HEAD + GET 全量校验 ---
    $headCache = @{}
    $digestCache = @{}
    foreach ($pe in $presentPlatforms) {
        $pname = $pe.Name
        $pvars = @($pe.Variants)
        for ($i = 0; $i -lt $pvars.Count; $i++) {
            $v = $pvars[$i]
            $tag = "$pname.variant[$i]($($v.abi)/$($v.channel)/$($v.version))"

            $probs = @(Get-VariantProblems $v $pname)
            Add-Check ($probs.Count -eq 0) "$tag.fields" $(if ($probs.Count -eq 0) { '字段完整' } else { $probs -join '; ' })
            if ($probs.Count -gt 0) { continue }

            $url = [string]$v.url
            $uri = $null
            $urlOk = $false
            try {
                $uri = [Uri]$url
                $urlOk = $uri.IsAbsoluteUri -and ($uri.Scheme -eq 'https')
            } catch { }
            Add-Check $urlOk "$tag.url-https" $url
            if (-not $urlOk) { continue }

            $wantSha = ([string]$v.sha256).ToLowerInvariant()
            $wantSize = [long]$v.size

            # HEAD（按 URL 缓存，同 URL 多 ABI variant 复用）
            if (-not $headCache.ContainsKey($url)) {
                $headCache[$url] = Get-HttpHeadLength $url $TimeoutSec
            }
            $head = $headCache[$url]
            if ($head.Ok -and $head.StatusCode -eq 200) {
                if ($head.ContentLength -ge 0) {
                    Add-Check ($head.ContentLength -eq $wantSize) "$tag.head-length" "HEAD=$($head.ContentLength) manifest=$wantSize"
                } else {
                    Add-Note 'WARN' "$tag.head-length" 'HEAD 未返回 Content-Length（以 GET 长度为准）'
                }
            } elseif (-not $head.Ok -and $head.StatusCode -in @(403, 405, 501)) {
                Add-Note 'WARN' "$tag.head" "服务端不支持 HEAD（HTTP $($head.StatusCode)），以 GET 长度为准"
            } else {
                Add-Check $false "$tag.head" "HEAD 失败: status=$($head.StatusCode) $($head.Error)"
            }

            if ($SkipPackageDownload) {
                Add-Note 'SKIP' "$tag.download" '已指定 -SkipPackageDownload：未 GET 全量下载，未复核 sha256/size'
                continue
            }

            # GET 全量流式下载（按 URL 缓存结果，仅首次实际下载）
            $freshDownload = $false
            if (-not $digestCache.ContainsKey($url)) {
                $freshDownload = $true
                try {
                    $digest = Get-HttpPackageDigest $url $TimeoutSec
                    $digestCache[$url] = @{ Ok = $true; Sha256 = $digest.Sha256; Size = $digest.Size; Error = '' }
                } catch {
                    $digestCache[$url] = @{ Ok = $false; Sha256 = ''; Size = [long]-1; Error = $_.Exception.Message }
                }
            }
            $dg = $digestCache[$url]
            if (-not $dg.Ok) {
                Add-Check $false "$tag.download" "GET 失败: $($dg.Error)"
                continue
            }
            if ($freshDownload) {
                Add-Check $true "$tag.download" "GET 流式下载完成 size=$($dg.Size)"
            } else {
                Add-Note 'PASS' "$tag.download" "复用同 URL 下载结果（size=$($dg.Size)）"
            }

            $shaOk = ($dg.Sha256 -eq $wantSha)
            Add-Check $shaOk "$tag.sha256" "manifest=$wantSha actual=$($dg.Sha256)"
            $sizeOk = ($dg.Size -eq $wantSize)
            Add-Check $sizeOk "$tag.size" "manifest=$wantSize actual=$($dg.Size)"
        }
    }

    # --- 6) 汇总 ---
    Write-Output ("---- Mobile OTA live verify: checks={0} failures={1} ----" -f $script:CheckCount, $script:Failures.Count)
    if ($script:Failures.Count -eq 0) {
        Write-Output 'MOBILE-OTA-LIVE=PASS'
        exit 0
    }
    $reason = (@($script:Failures | Select-Object -First 3) -join '; ')
    Write-Output "MOBILE-OTA-LIVE=FAIL reason=$reason"
    exit 1
} catch {
    Write-Output ("[FAIL] fatal: " + $_.Exception.Message)
    Write-Output ("MOBILE-OTA-LIVE=FAIL reason=" + $_.Exception.Message)
    exit 1
}
