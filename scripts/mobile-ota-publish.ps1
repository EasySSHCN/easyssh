# mobile-ota-publish.ps1 —— EasySSH 统一 mobile OTA 清单发布脚本（easymobile-ota-v1）
#
# 依据：docs/六项目手机端OTA方案-20261219.md §2/§6、docs/ota-m0-manifest-harmony-baseline-20261219.md §5。
# 产物：
#   <OutDir>/<platform>/<唯一包文件名>  安装包副本（Android 同一 APK 可复用于多个 ABI variant）
#   唯一包文件名（P1-1，避免 stable/beta 或重发覆盖）：
#     Android: EasySSH-android-<Version>-<Channel>-<versionCode>-<sha256前8>.apk
#     Harmony: EasySSH-harmony-<Version>-<Channel>-<versionCode>-<sha256前8>.hap
#   <OutDir>/manifest.json              UTF-8 无 BOM；字段顺序固定；签名覆盖此文件的原始字节
#   <OutDir>/manifest.json.sig          Ed25519 签名（64B）的标准 base64 单行 + LF（ASCII，无 BOM）
# manifest 根：schema=easymobile-ota-v1 / generatedAt / platforms{...}
#   platforms 只包含“有非空 variants”的平台对象（P0）：android 和/或 harmony；禁止输出 variants:[]；
#   最终清单至少有一个平台有非空 variants。
# variant 字段（Android）：version,versionCode,url,sha256,size,abi,minSdk,channel,minVersion,notes,
#                          publishedAt,rolloutPercent
# variant 字段（Harmony）：同上，但用 api 替代 minSdk；abi 固定 arm64-v8a。
# 本脚本只生成文件并打印“下一步”上传顺序（先传包 → .sig → manifest → 回读）；不执行任何上传/SSH/curl。
# 不打印私钥内容；-KeyFile 仅传路径，缺省回落 $env:EASYSSH_OTA_KEY_FILE。
#
# 兼容 Windows PowerShell 5.1；本文件含中文，必须保存为 UTF-8 **带 BOM**。
#
# 用法示例：
#   powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 -SelfTest
#   powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 `
#       -Platform android -ApkPath android\app\build\outputs\apk\release\app-release.apk `
#       -NotesFile docs\it-v535b\notes-5.4.0.txt -MinVersion 5.3.10 -RolloutPercent 100
#   powershell -ExecutionPolicy Bypass -File scripts\mobile-ota-publish.ps1 -Platform harmony `
#       -NotesFile <notes> -MinVersion 5.3.10 [-MergeExisting]
#       （未提供 -HapPath 时本次不新增 harmony variant；若合并后没有任何非空平台则失败）
#
# 参数：
#   -Platform android|harmony（默认 android）
#   -ApkPath  Android 必填；-HapPath Harmony 可选（提供时必须通过 verify-hap-signature.ps1 的 release 校验，
#             且 HAP 内 pack.info/module.json 的 bundleName/versionName/versionCode 必须与参数及 app.json5 一致）
#   -Version / -VersionCode   缺省从 android/app/build.gradle.kts 或 harmony/AppScope/app.json5 读取
#   -Abis 逗号分隔（默认 arm64-v8a,armeabi-v7a）；-MinSdk 默认 26；-Api Harmony API（缺省读 build-profile）
#   -Channel stable|beta（默认 stable）；-MinVersion 必填（正则 ^\d+\.\d+\.\d+$，不再有 0.0.0 默认值）；
#   -RolloutPercent 0..100（默认 100）
#   -Notes / -NotesFile 二选一且非空；-PublishedAt 缺省当前 UTC（ISO8601 ...Z）
#   -BaseUrl 缺省 https://easyssh.cn/ota/mobile/<platform>/（必须以 / 结尾；仅 https，-AllowHttp 仅供本地自测）
#   -OutDir 缺省 dist/ota/mobile；-KeyFile 可空（回落 EASYSSH_OTA_KEY_FILE）
#   -MergeExisting 把本次 variant 合并进已有 manifest（按 platform+abi+channel[+minSdk/api] 替换）
#   -AllowUnverifiedOldUrl 明确允许“保留的旧 URL 在本地 OutDir 缺少包”继续：
#       默认旧 URL 本地缺失即 FAIL；加此开关后继续，但输出 PASS_WITH_UNVERIFIED_OLD 并列出未本地复核旧 URL
#   -SelfTest 离线自检（不读私钥、不写发布物）；-SkipApkCheck 仅本地调试（默认 false）
param(
    [ValidateSet('android', 'harmony')][string]$Platform = 'android',
    [string]$ApkPath = '',
    [string]$HapPath = '',
    [string]$Version = '',
    [long]$VersionCode = 0,
    [string]$Abis = 'arm64-v8a,armeabi-v7a',
    [int]$MinSdk = 26,
    [int]$Api = 0,
    [ValidateSet('stable', 'beta')][string]$Channel = 'stable',
    [string]$MinVersion = '',
    [int]$RolloutPercent = 100,
    [string]$Notes = '',
    [string]$NotesFile = '',
    [string]$PublishedAt = '',
    [string]$BaseUrl = '',
    [string]$OutDir = '',
    [string]$KeyFile = '',
    [switch]$MergeExisting,
    [switch]$SelfTest,
    [switch]$SkipApkCheck,
    [switch]$AllowHttp,
    [switch]$AllowUnverifiedOldUrl
)

$ErrorActionPreference = 'Stop'
$script:SchemaName = 'easymobile-ota-v1'
$script:AppId = 'cn.easyssh.app'
$script:EmbeddedPubKeyB64 = '8/wz+Gs1jBw2VHDwgCrseON1hr/cbNNXvSzqBfybz8I='
$script:ExpectedCertSha256 = '6616979daf2c67758c64b4cdb597f0754a895b702dda474d4fe58a8a5886c475'
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Ascii = [System.Text.Encoding]::ASCII

# 共享 Ed25519 实现（与旧发布脚本同一套纯 PowerShell 算法，本脚本不修改旧脚本）
. (Join-Path $PSScriptRoot 'lib\ota-ed25519.ps1')

# ============================ 通用小工具 ============================
function Get-RepoRoot {
    if ($PSScriptRoot) { return (Split-Path -Parent $PSScriptRoot) }
    return (Split-Path -Parent $MyInvocation.MyCommand.Path)
}

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, $script:Utf8NoBom)
}

function Get-UtcIsoNow {
    return [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
}

function Get-Sha256Lower([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-DerivedVersionCode([string]$Ver) {
    # 5.4.0 -> 5040000（major*1000000 + minor*10000 + patch*100），仅在 gradle 版本不匹配时兜底
    $parts = @($Ver -split '[.\-+]' | ForEach-Object { ($_ -replace '[^0-9].*$', '') })
    $maj = if ($parts.Count -gt 0 -and $parts[0]) { [int]$parts[0] } else { 0 }
    $min = if ($parts.Count -gt 1 -and $parts[1]) { [int]$parts[1] } else { 0 }
    $pat = if ($parts.Count -gt 2 -and $parts[2]) { [int]$parts[2] } else { 0 }
    return ([long]($maj * 1000000 + $min * 10000 + $pat * 100))
}

function Read-Utf8Text([string]$Path) {
    return [System.IO.File]::ReadAllText($Path, $script:Utf8NoBom)
}

# 私钥文件格式与旧发布脚本一致：允许 # 注释行，首个非注释行是 base64(32B seed)。
# 只返回内存中的种子字节，不打印路径/内容。
function Read-Seed([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw '私钥文件不存在（用 -KeyFile 或 EASYSSH_OTA_KEY_FILE 指定）' }
    $lines = [System.IO.File]::ReadAllLines($Path, $script:Utf8NoBom)
    foreach ($l in $lines) {
        $t = $l.Trim()
        if ($t -eq '' -or $t.StartsWith('#')) { continue }
        try { $seed = [Convert]::FromBase64String($t) } catch { throw '私钥文件格式非法（首个非注释行不是合法 base64）' }
        if ($seed.Length -ne 32) { throw "私钥种子长度非法($($seed.Length) != 32)" }
        return , $seed
    }
    throw '私钥文件为空'
}

function Resolve-KeyPath([string]$Explicit) {
    if ($Explicit) { return [System.IO.Path]::GetFullPath($Explicit) }
    if ($env:EASYSSH_OTA_KEY_FILE) { return [System.IO.Path]::GetFullPath($env:EASYSSH_OTA_KEY_FILE) }
    throw '缺少 OTA 私钥路径：请传 -KeyFile 或设置 EASYSSH_OTA_KEY_FILE'
}

# ============================ 版本读取 ============================
function Get-AndroidGradleVersion([string]$Root) {
    $file = Join-Path $Root 'android\app\build.gradle.kts'
    $res = @{ Version = ''; VersionCode = [long]0; Source = 'android/app/build.gradle.kts' }
    if (Test-Path -LiteralPath $file -PathType Leaf) {
        $text = Read-Utf8Text $file
        $m1 = [regex]::Match($text, 'versionName\s*=\s*"([^"]+)"')
        $m2 = [regex]::Match($text, 'versionCode\s*=\s*(\d+)')
        if ($m1.Success) { $res.Version = $m1.Groups[1].Value }
        if ($m2.Success) { $res.VersionCode = [long]$m2.Groups[1].Value }
    }
    return $res
}

function Get-HarmonyAppVersion([string]$Root) {
    $file = Join-Path $Root 'harmony\AppScope\app.json5'
    $res = @{ Version = ''; VersionCode = [long]0; Source = 'harmony/AppScope/app.json5' }
    if (Test-Path -LiteralPath $file -PathType Leaf) {
        $text = Read-Utf8Text $file
        $m1 = [regex]::Match($text, '"versionName"\s*:\s*"([^"]+)"')
        $m2 = [regex]::Match($text, '"versionCode"\s*:\s*(\d+)')
        if ($m1.Success) { $res.Version = $m1.Groups[1].Value }
        if ($m2.Success) { $res.VersionCode = [long]$m2.Groups[1].Value }
    }
    return $res
}

function Get-HarmonyApiFromProfile([string]$Root) {
    $file = Join-Path $Root 'harmony\build-profile.json5'
    if (Test-Path -LiteralPath $file -PathType Leaf) {
        $text = Read-Utf8Text $file
        $m = [regex]::Match($text, '"compatibleSdkVersion"\s*:\s*"[^"]*\((\d+)\)"')
        if ($m.Success) { return [int]$m.Groups[1].Value }
    }
    return 0
}

# ============================ Android APK 预检 ============================
function Find-AndroidBuildTool([string]$ExeName) {
    $roots = @()
    if ($env:ANDROID_HOME) { $roots += $env:ANDROID_HOME }
    if ($env:ANDROID_SDK_ROOT -and ($roots -notcontains $env:ANDROID_SDK_ROOT)) { $roots += $env:ANDROID_SDK_ROOT }
    foreach ($r in $roots) {
        $bt = Join-Path $r 'build-tools'
        if (-not (Test-Path -LiteralPath $bt -PathType Container)) { continue }
        $dirs = @(Get-ChildItem -LiteralPath $bt -Directory -ErrorAction SilentlyContinue)
        $scored = @()
        foreach ($d in $dirs) {
            $ver = [version]'0.0'
            try { $ver = [version](($d.Name -replace '[^0-9.].*$', '')) } catch { $ver = [version]'0.0' }
            $scored += New-Object PSObject -Property @{ Ver = $ver; Name = $d.Name; FullName = $d.FullName }
        }
        $sorted = @($scored | Sort-Object -Property Ver -Descending)
        foreach ($d in $sorted) {
            $p = Join-Path $d.FullName $ExeName
            if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
        }
    }
    $cmd = Get-Command $ExeName -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    return $null
}

function Invoke-NativeCapture([string]$Exe, [string[]]$ArgList) {
    # 调用运算符 + 数组参数（路径含空格安全）；局部降级 ErrorActionPreference 以容忍 stderr 警告
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $text = (& $Exe @ArgList 2>&1 | Out-String)
        $rc = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prev
    }
    return @{ Output = $text; ExitCode = $rc }
}

function Invoke-AndroidApkPrecheck([string]$ApkFullPath, [string]$ExpectVersion, [long]$ExpectVersionCode, [string]$Root) {
    $apksigner = Find-AndroidBuildTool 'apksigner.bat'
    $aapt2 = Find-AndroidBuildTool 'aapt2.exe'
    if (-not $apksigner -or -not $aapt2) {
        $missing = @()
        if (-not $apksigner) { $missing += 'apksigner.bat' }
        if (-not $aapt2) { $missing += 'aapt2.exe' }
        throw "APK 预检需要 Android SDK build-tools（缺: $($missing -join ', ')）；请安装/设置 ANDROID_HOME 或 ANDROID_SDK_ROOT，或将 build-tools 加入 PATH。仅本地调试可显式加 -SkipApkCheck"
    }
    Write-Host "APK 预检: apksigner=$apksigner"
    Write-Host "APK 预检: aapt2=$aapt2"

    # 1) 签名证书 SHA-256
    $r1 = Invoke-NativeCapture $apksigner @('verify', '--print-certs', $ApkFullPath)
    if ($r1.ExitCode -ne 0) {
        throw "apksigner verify 失败（exit=$($r1.ExitCode)）: $((($r1.Output -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 6) -join ' | '))"
    }
    $certMatches = [regex]::Matches($r1.Output, 'Signer #\d+ certificate SHA-256 digest:\s*([0-9a-fA-F]{64})')
    if ($certMatches.Count -lt 1) { throw 'apksigner 输出中未解析到签名证书 SHA-256' }
    $digests = @()
    foreach ($m in $certMatches) { $digests += $m.Groups[1].Value.ToLowerInvariant() }
    if ($digests -notcontains $script:ExpectedCertSha256) {
        throw "APK 签名证书 SHA-256 不符: got=$($digests -join ',') want=$($script:ExpectedCertSha256)"
    }
    foreach ($dg in $digests) {
        if ($dg -ne $script:ExpectedCertSha256) { throw "APK 含非发布证书签名者: $dg" }
    }

    # 2) 包名 / versionCode / versionName
    $r2 = Invoke-NativeCapture $aapt2 @('dump', 'badging', $ApkFullPath)
    if ($r2.ExitCode -ne 0) {
        throw "aapt2 dump badging 失败（exit=$($r2.ExitCode)）: $((($r2.Output -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 6) -join ' | '))"
    }
    $mName = [regex]::Match($r2.Output, "package:\s+name='([^']+)'")
    if (-not $mName.Success) { throw 'aapt2 输出中未解析到 package name' }
    if ($mName.Groups[1].Value -ne $script:AppId) {
        throw "APK 包名不符: got=$($mName.Groups[1].Value) want=$($script:AppId)"
    }
    $mCode = [regex]::Match($r2.Output, "versionCode='(\d+)'")
    if (-not $mCode.Success) { throw 'aapt2 输出中未解析到 versionCode' }
    $apkCode = [long]$mCode.Groups[1].Value
    if ($apkCode -ne $ExpectVersionCode) {
        throw "APK 实际 versionCode($apkCode) 与参数 versionCode($ExpectVersionCode) 不一致"
    }
    $mVer = [regex]::Match($r2.Output, "versionName='([^']*)'")
    if ($mVer.Success -and $mVer.Groups[1].Value -ne '' -and $mVer.Groups[1].Value -ne $ExpectVersion) {
        throw "APK 实际 versionName($($mVer.Groups[1].Value)) 与参数 Version($ExpectVersion) 不一致"
    }
    Write-Host "APK 预检通过: appId=$($script:AppId) versionCode=$apkCode certSha256=$($digests[0])"
}

# ============================ Harmony HAP 预检 ============================
# HAP 是 ZIP 容器；发布元数据在 pack.info（明文 JSON）或 module.json（可能是二进制，取不到则失败）。
function Get-HapZipEntryTexts([string]$ZipPath) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null
    $texts = @{}
    $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        foreach ($entry in $zip.Entries) {
            $leaf = [System.IO.Path]::GetFileName($entry.FullName)
            $key = ''
            if ($leaf -ieq 'pack.info') { $key = 'pack.info' }
            elseif ($leaf -ieq 'module.json') { $key = 'module.json' }
            if ($key -eq '' -or $texts.ContainsKey($key)) { continue }
            $reader = $null
            try {
                $reader = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
                $texts[$key] = $reader.ReadToEnd()
            } catch {
                # 单条目读取失败不中断；后续字段缺失会 fail-closed
            } finally {
                if ($reader) { $reader.Dispose() }
            }
        }
    } finally {
        $zip.Dispose()
    }
    return $texts
}

function ConvertFrom-PackInfoText([string]$Text) {
    try { $o = $Text | ConvertFrom-Json } catch { return $null }
    if ($null -eq $o.summary -or $null -eq $o.summary.app) { return $null }
    $app = $o.summary.app
    $bn = [string]$app.bundleName
    $vn = ''
    $vc = [long]0
    if ($null -ne $app.version) {
        if ($null -ne $app.version.name) { $vn = [string]$app.version.name }
        if ($null -ne $app.version.code) { try { $vc = [long]$app.version.code } catch { $vc = [long]0 } }
    }
    if ($bn -and $vn -and $vc -gt 0) {
        return [pscustomobject]@{ BundleName = $bn; VersionName = $vn; VersionCode = $vc; Source = 'pack.info' }
    }
    return $null
}

function ConvertFrom-ModuleJsonText([string]$Text) {
    # 1) 结构化 JSON：兼容 bundleName/versionName/versionCode 位于 module / app / 根
    try {
        $o = $Text | ConvertFrom-Json
        foreach ($cand in @($o.module, $o.app, $o)) {
            if ($null -eq $cand) { continue }
            $bn = ''
            $vn = ''
            $vc = [long]0
            if ($null -ne $cand.bundleName) { $bn = [string]$cand.bundleName }
            if ($null -ne $cand.versionName) { $vn = [string]$cand.versionName }
            if ($null -ne $cand.versionCode) { try { $vc = [long]$cand.versionCode } catch { $vc = [long]0 } }
            if ($bn -and $vn -and $vc -gt 0) {
                return [pscustomobject]@{ BundleName = $bn; VersionName = $vn; VersionCode = $vc; Source = 'module.json' }
            }
        }
    } catch { }
    # 2) 纯文本 JSON 兜底
    $mb = [regex]::Match($Text, '"bundleName"\s*:\s*"([^"]+)"')
    $mv = [regex]::Match($Text, '"versionName"\s*:\s*"([^"]+)"')
    $mc = [regex]::Match($Text, '"versionCode"\s*:\s*(\d+)')
    if ($mb.Success -and $mv.Success -and $mc.Success) {
        try {
            return [pscustomobject]@{
                BundleName  = $mb.Groups[1].Value
                VersionName = $mv.Groups[1].Value
                VersionCode = [long]$mc.Groups[1].Value
                Source      = 'module.json'
            }
        } catch { }
    }
    return $null
}

function Get-HapMetadata([string]$HapFullPath) {
    $texts = Get-HapZipEntryTexts $HapFullPath
    if ($texts.ContainsKey('pack.info')) {
        $meta = ConvertFrom-PackInfoText $texts['pack.info']
        if ($null -ne $meta) { return $meta }
    }
    if ($texts.ContainsKey('module.json')) {
        $meta = ConvertFrom-ModuleJsonText $texts['module.json']
        if ($null -ne $meta) { return $meta }
    }
    throw '无法从 HAP 读取元数据（pack.info/module.json 均未解析出 bundleName/versionName/versionCode），拒绝发布'
}

function Invoke-HapPrecheck([string]$HapFullPath, [string]$ExpectVersion, [long]$ExpectVersionCode) {
    $verify = Join-Path $PSScriptRoot 'verify-hap-signature.ps1'
    if (-not (Test-Path -LiteralPath $verify -PathType Leaf)) { throw '缺少 scripts/verify-hap-signature.ps1，无法做 HAP release 验签' }
    $r = Invoke-NativeCapture 'powershell.exe' @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $verify, '-Hap', $HapFullPath)
    $out = $r.Output.Trim()
    if ($r.ExitCode -ne 0 -or $out -notmatch 'HAP-SIGN-RESULT=PASS profile_type=release') {
        throw "HAP 验签未通过（要求 HAP-SIGN-RESULT=PASS profile_type=release，exit=$($r.ExitCode)）: $out"
    }
    Write-Host 'HAP 预检通过: HAP-SIGN-RESULT=PASS profile_type=release'

    # P2-3：HAP 内元数据必须与参数/源 app.json5 一致
    $meta = Get-HapMetadata $HapFullPath
    if ($meta.BundleName -ne $script:AppId) {
        throw "HAP bundleName 不符: got=$($meta.BundleName) want=$($script:AppId)"
    }
    if ($meta.VersionName -ne $ExpectVersion) {
        throw "HAP 实际 versionName($($meta.VersionName)) 与参数 Version($ExpectVersion) 不一致"
    }
    if ($meta.VersionCode -ne $ExpectVersionCode) {
        throw "HAP 实际 versionCode($($meta.VersionCode)) 与参数 versionCode($ExpectVersionCode) 不一致"
    }
    Write-Host "HAP 元数据预检通过: bundleName=$($meta.BundleName) versionName=$($meta.VersionName) versionCode=$($meta.VersionCode) source=$($meta.Source)"
}

# ============================ manifest 组装 ============================
function ConvertTo-OrderedVariant($VariantObj) {
    $d = [ordered]@{}
    if ($null -ne $VariantObj) {
        foreach ($p in $VariantObj.PSObject.Properties) { $d[$p.Name] = $p.Value }
    }
    return , $d
}

function Get-VariantKey($Variant, [string]$Plat) {
    $a = [string]$Variant.abi
    $c = [string]$Variant.channel
    if ($Plat -eq 'android') { return "$a|$c|$([string]$Variant.minSdk)" }
    return "$a|$c|$([string]$Variant.api)"
}

function New-MobileVariant {
    param(
        [string]$Version,
        [long]$VersionCode,
        [string]$Url,
        [string]$Sha256,
        [long]$Size,
        [string]$Abi,
        [int]$SdkValue,
        [string]$SdkField,
        [string]$Channel,
        [string]$MinVersion,
        [string]$Notes,
        [string]$PublishedAt,
        [int]$RolloutPercent
    )
    $v = [ordered]@{}
    $v['version'] = $Version
    $v['versionCode'] = $VersionCode
    $v['url'] = $Url
    $v['sha256'] = $Sha256
    $v['size'] = $Size
    $v['abi'] = $Abi
    $v[$SdkField] = $SdkValue
    $v['channel'] = $Channel
    $v['minVersion'] = $MinVersion
    $v['notes'] = $Notes
    $v['publishedAt'] = $PublishedAt
    $v['rolloutPercent'] = $RolloutPercent
    return , $v
}

function Get-StrListParam([string]$Raw, [string]$Name) {
    $items = @()
    foreach ($part in ($Raw -split ',')) {
        $t = $part.Trim()
        if ($t -eq '') { continue }
        if ($items -contains $t) { throw "-Abis 含重复项: $t" }
        if ($t -notmatch '^[A-Za-z0-9._-]+$') { throw "-Abis 项非法: $t" }
        $items += $t
    }
    if ($items.Count -lt 1) { throw "缺少 -$Name" }
    return $items
}

# 从 URL 取文件名（与 BaseUrl + 文件名 的约定一致）
function Get-UrlFileName([string]$Url) {
    $i = $Url.LastIndexOf('/')
    if ($i -lt 0 -or $i -eq ($Url.Length - 1)) { throw "URL 无法解析文件名: $Url" }
    return $Url.Substring($i + 1)
}

# 本地回读验签（原始字节）；失败返回 false 或抛异常
function Test-ManifestSignature([string]$ManifestPath, [string]$SigPath, [byte[]]$PubKey) {
    $bytes = [System.IO.File]::ReadAllBytes($ManifestPath)
    $sigRaw = [System.IO.File]::ReadAllText($SigPath, $script:Ascii)
    if ($sigRaw -notmatch '^[A-Za-z0-9+/]{86}==\n$') { throw '.sig 格式非法（要求 base64(64B) 单行 + LF）' }
    $sig = [Convert]::FromBase64String($sigRaw.Trim())
    if ($sig.Length -ne 64) { throw ".sig 解码长度非法: $($sig.Length) != 64" }
    if (-not (Invoke-Ed25519Verify $PubKey $bytes $sig)) { throw 'manifest 原始字节验签失败' }
    # 篡改 1 字节必须验签失败
    $tampered = New-Object 'byte[]' $bytes.Length
    [Array]::Copy($bytes, 0, $tampered, 0, $bytes.Length)
    $tampered[0] = [byte]($tampered[0] -bxor 0xFF)
    if (Invoke-Ed25519Verify $PubKey $tampered $sig) { throw '篡改 1 字节后竟然验签通过（Ed25519 实现异常）' }
    return , $bytes
}

# ============================ 自检 ============================
function Invoke-MobileSelfTest {
    Write-Host '[1/4] RFC 8032 §7.1 TEST 1（空消息）…'
    $seed1 = Get-HexBytes '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60'
    $wantPk1 = 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a'
    $wantSig1 = 'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b'
    $pk1 = Get-PublicKeyBytes $seed1
    $pk1Hex = Get-HexString $pk1
    if ($pk1Hex -ne $wantPk1) { throw "TEST1 公钥不符: got=$pk1Hex want=$wantPk1" }
    $sig1 = Invoke-Ed25519Sign $seed1 ([byte[]]@())
    $sig1Hex = Get-HexString $sig1
    if ($sig1Hex -ne $wantSig1) { throw "TEST1 签名不符: got=$sig1Hex want=$wantSig1" }
    if (-not (Invoke-Ed25519Verify $pk1 ([byte[]]@()) $sig1)) { throw 'TEST1 自验失败' }

    Write-Host '[2/4] RFC 8032 §7.1 TEST 2（1 字节消息 0x72）…'
    $seed2 = Get-HexBytes '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb'
    $wantPk2 = '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c'
    $wantSig2 = '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00'
    $pk2 = Get-PublicKeyBytes $seed2
    $pk2Hex = Get-HexString $pk2
    if ($pk2Hex -ne $wantPk2) { throw "TEST2 公钥不符: got=$pk2Hex want=$wantPk2" }
    $sig2 = Invoke-Ed25519Sign $seed2 ([byte[]](0x72))
    $sig2Hex = Get-HexString $sig2
    if ($sig2Hex -ne $wantSig2) { throw "TEST2 签名不符: got=$sig2Hex want=$wantSig2" }
    if (-not (Invoke-Ed25519Verify $pk2 ([byte[]](0x72)) $sig2)) { throw 'TEST2 自验失败' }

    Write-Host '[3/4] manifest 原始字节签名/验签 + 篡改 1 字节拒绝 …'
    $msgText = "{`"schema`":`"easymobile-ota-v1`",`"note`":`"原始字节签名自测`"}`n"
    $msgBytes = Get-Utf8Bytes $msgText
    $rawSig = Invoke-Ed25519Sign $seed2 $msgBytes
    if ($rawSig.Length -ne 64) { throw "签名长度非法: $($rawSig.Length)" }
    if (-not (Invoke-Ed25519Verify $pk2 $msgBytes $rawSig)) { throw '原始字节自签自验失败' }
    $badMsg = New-Object 'byte[]' $msgBytes.Length
    [Array]::Copy($msgBytes, 0, $badMsg, 0, $msgBytes.Length)
    $badMsg[0] = [byte]($badMsg[0] -bxor 0xFF)
    if (Invoke-Ed25519Verify $pk2 $badMsg $rawSig) { throw '篡改消息 1 字节后竟然验签通过' }
    $badSig = New-Object 'byte[]' $rawSig.Length
    [Array]::Copy($rawSig, 0, $badSig, 0, $rawSig.Length)
    $badSig[10] = [byte]($badSig[10] -bxor 0x01)
    if (Invoke-Ed25519Verify $pk2 $msgBytes $badSig) { throw '篡改签名 1 字节后竟然验签通过' }
    # 签名单行 base64 + LF 落盘形态可逆
    $sigLine = [Convert]::ToBase64String($rawSig) + "`n"
    if ($sigLine -notmatch '^[A-Za-z0-9+/]{86}==\n$') { throw "签名单行格式非法: $sigLine" }
    if ([Convert]::FromBase64String($sigLine.Trim()).Length -ne 64) { throw 'sig base64 解码长度非法' }

    Write-Host '[4/4] 内嵌公钥常量结构校验（base64 32B + 合法曲线点）…'
    $embeddedPub = [Convert]::FromBase64String($script:EmbeddedPubKeyB64)
    if ($embeddedPub.Length -ne 32) { throw "内嵌公钥常量不是 32 字节: $($embeddedPub.Length)" }
    $null = Get-DecodePoint $embeddedPub   # 非曲线点会抛异常
    if ((Get-HexString $embeddedPub) -eq (Get-HexString $pk2)) { throw '内嵌公钥不应等于自检临时公钥' }
    Write-Host "内嵌公钥指纹(前16): $(Get-Ed25519Fingerprint $embeddedPub)"

    Write-Host 'MOBILE-OTA-SELFTEST=PASS'
}

# ============================ 主流程 ============================
try {
    if ($SelfTest) { Invoke-MobileSelfTest; exit 0 }

    $root = Get-RepoRoot

    # --- 基础参数校验 ---
    if ($RolloutPercent -lt 0 -or $RolloutPercent -gt 100) { throw "-RolloutPercent 必须在 0..100（实际 $RolloutPercent）" }
    # P3-1：-MinVersion 必填且必须是 X.Y.Z（取消 0.0.0 默认值）
    if (-not $MinVersion) { throw '缺少 -MinVersion（必填，格式 X.Y.Z，例 5.3.10）' }
    if ($MinVersion -notmatch '^\d+\.\d+\.\d+$') { throw "-MinVersion 必须形如 X.Y.Z（实际: $MinVersion）" }
    if ($Platform -eq 'android' -and $MinSdk -lt 1) { throw "-MinSdk 非法: $MinSdk" }

    # --- notes（二选一，必须非空） ---
    if ($Notes -and $NotesFile) { throw '-Notes 与 -NotesFile 只能二选一' }
    if (-not $Notes -and -not $NotesFile) { throw '缺少 -Notes 或 -NotesFile（必须非空）' }
    if ($NotesFile) {
        if (-not (Test-Path -LiteralPath $NotesFile -PathType Leaf)) { throw "NotesFile 不存在: $NotesFile" }
        $Notes = Read-Utf8Text $NotesFile
    }
    $Notes = ($Notes -replace "`r`n", "`n") -replace "`r", "`n"
    $Notes = $Notes.TrimEnd()
    if ($Notes.Trim() -eq '') { throw 'notes 内容为空（必须非空）' }

    # --- PublishedAt ---
    if (-not $PublishedAt) { $PublishedAt = Get-UtcIsoNow }
    if ($PublishedAt -notmatch '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$') {
        throw "PublishedAt 必须为 ISO8601 UTC（...Z）: $PublishedAt"
    }
    $generatedAt = Get-UtcIsoNow

    # --- BaseUrl ---
    if (-not $BaseUrl) { $BaseUrl = "https://easyssh.cn/ota/mobile/$Platform/" }
    $BaseUrl = $BaseUrl.Trim()
    if (-not $BaseUrl.EndsWith('/')) { throw "BaseUrl 必须以 / 结尾: $BaseUrl" }
    if ($BaseUrl -notmatch '^https://') {
        if ($AllowHttp -and $BaseUrl -match '^http://') {
            Write-Warning 'BaseUrl 使用 http://（仅允许本地自测，禁止用于正式发布）'
        } else {
            throw "BaseUrl 必须为 https://（本地自测可加 -AllowHttp）: $BaseUrl"
        }
    }
    try { $uriCheck = [Uri]$BaseUrl } catch { throw "BaseUrl 不是合法绝对地址: $BaseUrl" }
    if (-not $uriCheck.IsAbsoluteUri) { throw "BaseUrl 不是合法绝对地址: $BaseUrl" }

    # --- OutDir ---
    if (-not $OutDir) { $OutDir = Join-Path $root 'dist\ota\mobile' }
    $outFull = [System.IO.Path]::GetFullPath($OutDir)
    $manifestPath = Join-Path $outFull 'manifest.json'
    $sigPath = Join-Path $outFull 'manifest.json.sig'

    # --- 私钥路径与内嵌公钥匹配（尽早失败，避免复制包后才暴露密钥问题；不打印路径/内容） ---
    $keyPath = Resolve-KeyPath $KeyFile
    $seedBytes = Read-Seed $keyPath
    $derivedPub = Get-PublicKeyBytes $seedBytes
    $embeddedPub = [Convert]::FromBase64String($script:EmbeddedPubKeyB64)
    if ((Get-HexString $derivedPub) -ne (Get-HexString $embeddedPub)) {
        throw 'OTA 私钥与内嵌公钥常量不匹配，拒绝签名（未产出 manifest）'
    }

    # --- 读取已有 manifest（-MergeExisting） ---
    $existingAndroid = New-Object System.Collections.ArrayList
    $existingHarmony = New-Object System.Collections.ArrayList
    if ($MergeExisting -and (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        $existingText = Read-Utf8Text $manifestPath
        try { $existing = $existingText | ConvertFrom-Json } catch { throw '已有 manifest.json 不是合法 JSON，拒绝合并' }
        if ($existing.schema -ne $script:SchemaName) { throw "已有 manifest schema 非 $($script:SchemaName): $($existing.schema)" }
        if ($existing.platforms) {
            foreach ($platName in @('android', 'harmony')) {
                $pf = $existing.platforms.$platName
                if ($null -ne $pf -and $pf.appId -and $pf.appId -ne $script:AppId) {
                    throw "已有 manifest $platName.appId 非 $($script:AppId): $($pf.appId)"
                }
                $target = $existingAndroid
                if ($platName -ne 'android') { $target = $existingHarmony }
                if ($null -ne $pf -and $null -ne $pf.variants) {
                    foreach ($ev in @($pf.variants)) { [void]$target.Add((ConvertTo-OrderedVariant $ev)) }
                }
            }
        }
        Write-Host "MergeExisting: 已读入已有 manifest（android=$($existingAndroid.Count) harmony=$($existingHarmony.Count)）"
    }

    # --- 本次新增 variant 准备 ---
    $newAndroid = New-Object System.Collections.ArrayList
    $newHarmony = New-Object System.Collections.ArrayList
    $publishFileName = ''
    $publishSha = ''
    $publishSize = [long]0

    if ($Platform -eq 'android') {
        if (-not $ApkPath) { throw '缺少 -ApkPath（Android 必填）' }
        $apkFull = [System.IO.Path]::GetFullPath($ApkPath)
        if (-not (Test-Path -LiteralPath $apkFull -PathType Leaf)) { throw "APK 不存在: $apkFull" }
        $apkItem = Get-Item -LiteralPath $apkFull
        if ($apkItem.Extension -ne '.apk') { Write-Warning "文件扩展名不是 .apk（$($apkItem.Extension)），继续按 APK 处理" }
        if ($apkItem.Name -match '\s') { throw "APK 文件名含空白字符，无法安全拼接 URL: $($apkItem.Name)" }

        # 版本默认从 build.gradle.kts 读取
        $gradleInfo = Get-AndroidGradleVersion $root
        if (-not $Version) {
            if (-not $gradleInfo.Version) { throw '缺少 -Version（且 android/app/build.gradle.kts 未找到 versionName）' }
            $Version = $gradleInfo.Version
            Write-Host "版本取自 $($gradleInfo.Source): $Version"
        }
        if ($VersionCode -le 0) {
            if ($gradleInfo.VersionCode -gt 0 -and $gradleInfo.Version -eq $Version) {
                $VersionCode = $gradleInfo.VersionCode
                Write-Host "versionCode 取自 $($gradleInfo.Source): $VersionCode"
            } else {
                $VersionCode = Get-DerivedVersionCode $Version
                Write-Host "versionCode 由版本号推导: $VersionCode"
            }
        }
        if ($VersionCode -le 0) { throw "versionCode 非法: $VersionCode" }
        if ($Version -notmatch '^[A-Za-z0-9._-]+$') { throw "Version 含非法字符（仅允许 A-Za-z0-9._-）: $Version" }

        # APK 预检（包名 / versionCode / 证书），失败必须在产出 manifest 之前中止
        if ($SkipApkCheck) {
            Write-Warning '已指定 -SkipApkCheck：跳过 APK 包名/versionCode/签名证书预检（仅本地调试，禁止用于正式发布）'
        } else {
            Invoke-AndroidApkPrecheck $apkFull $Version $VersionCode $root
        }

        $publishSha = Get-Sha256Lower $apkFull
        $publishSize = [long]$apkItem.Length
        # P1-1：唯一包文件名（版本/渠道/versionCode/sha 前 8 位），多 ABI 复用同一 URL
        $publishFileName = "EasySSH-android-$Version-$Channel-$VersionCode-$($publishSha.Substring(0, 8)).apk"
        $url = "$BaseUrl$publishFileName"

        # 注意：变量名不能叫 $abis —— PowerShell 变量大小写不敏感，会命中 [string]$Abis 参数并被强制转成单串
        $abiList = @(Get-StrListParam $Abis 'Abis')
        foreach ($abi in $abiList) {
            $v = New-MobileVariant -Version $Version -VersionCode $VersionCode -Url $url -Sha256 $publishSha `
                -Size $publishSize -Abi $abi -SdkValue $MinSdk -SdkField 'minSdk' -Channel $Channel `
                -MinVersion $MinVersion -Notes $Notes -PublishedAt $PublishedAt -RolloutPercent $RolloutPercent
            [void]$newAndroid.Add($v)
        }

        # 复制 APK 到 OutDir/android/<唯一文件名>；已存在不同内容则失败（不覆盖）
        New-Item -ItemType Directory -Force -Path (Join-Path $outFull 'android') | Out-Null
        $destApk = Join-Path (Join-Path $outFull 'android') $publishFileName
        if ([System.IO.Path]::GetFullPath($destApk) -ne $apkFull) {
            if (Test-Path -LiteralPath $destApk -PathType Leaf) {
                $existSha = Get-Sha256Lower $destApk
                $existSize = [long](Get-Item -LiteralPath $destApk).Length
                if ($existSha -ne $publishSha -or $existSize -ne $publishSize) {
                    throw "目标包已存在且内容不同，拒绝覆盖: android/$publishFileName（existing sha=$existSha size=$existSize）"
                }
                Write-Host "目标包已存在且内容一致，复用: android/$publishFileName"
            } elseif (Test-Path -LiteralPath $destApk) {
                throw "目标路径已存在且不是文件: android/$publishFileName"
            } else {
                Copy-Item -LiteralPath $apkFull -Destination $destApk
            }
        }
        if ((Get-Sha256Lower $destApk) -ne $publishSha -or (Get-Item -LiteralPath $destApk).Length -ne $publishSize) {
            throw 'APK 复制到输出目录后 size/sha256 不一致（拷贝损坏）'
        }
    } else {
        # Harmony：未提供 -HapPath 时本次不新增 harmony variant（不伪造 release 包）；绝不写 variants:[]
        if ($HapPath) {
            $hapFull = [System.IO.Path]::GetFullPath($HapPath)
            if (-not (Test-Path -LiteralPath $hapFull -PathType Leaf)) { throw "HAP 不存在: $hapFull" }
            $hapItem = Get-Item -LiteralPath $hapFull
            if ($hapItem.Extension -ne '.hap') { Write-Warning "文件扩展名不是 .hap（$($hapItem.Extension)），继续按 HAP 处理" }
            if ($hapItem.Name -match '\s') { throw "HAP 文件名含空白字符，无法安全拼接 URL: $($hapItem.Name)" }

            $hapInfo = Get-HarmonyAppVersion $root
            if (-not $Version) {
                if (-not $hapInfo.Version) { throw '缺少 -Version（且 harmony/AppScope/app.json5 未找到 versionName）' }
                $Version = $hapInfo.Version
                Write-Host "版本取自 $($hapInfo.Source): $Version"
            }
            if ($VersionCode -le 0) {
                if ($hapInfo.VersionCode -gt 0 -and $hapInfo.Version -eq $Version) {
                    $VersionCode = $hapInfo.VersionCode
                    Write-Host "versionCode 取自 $($hapInfo.Source): $VersionCode"
                } else {
                    $VersionCode = Get-DerivedVersionCode $Version
                    Write-Host "versionCode 由版本号推导: $VersionCode"
                }
            }
            if ($VersionCode -le 0) { throw "versionCode 非法: $VersionCode" }
            if ($Version -notmatch '^[A-Za-z0-9._-]+$') { throw "Version 含非法字符（仅允许 A-Za-z0-9._-）: $Version" }
            # P2-3：参数与源 harmony/AppScope/app.json5 必须一致
            if ($hapInfo.Version -and $Version -ne $hapInfo.Version) {
                throw "Version($Version) 与 harmony/AppScope/app.json5($($hapInfo.Version)) 不一致，拒绝发布"
            }
            if ($hapInfo.VersionCode -gt 0 -and $VersionCode -ne $hapInfo.VersionCode) {
                throw "VersionCode($VersionCode) 与 harmony/AppScope/app.json5($($hapInfo.VersionCode)) 不一致，拒绝发布"
            }

            $apiValue = $Api
            if ($apiValue -le 0) { $apiValue = Get-HarmonyApiFromProfile $root }
            if ($apiValue -le 0) { throw '缺少 Harmony API 版本：请传 -Api 或在 harmony/build-profile.json5 提供 compatibleSdkVersion' }

            # HAP 必须通过 release profile 验签，且包内元数据与参数一致（debug profile/元数据不符不得进入清单）
            Invoke-HapPrecheck $hapFull $Version $VersionCode

            $publishSha = Get-Sha256Lower $hapFull
            $publishSize = [long]$hapItem.Length
            # P1-1：唯一包文件名
            $publishFileName = "EasySSH-harmony-$Version-$Channel-$VersionCode-$($publishSha.Substring(0, 8)).hap"
            $url = "$BaseUrl$publishFileName"
            $abi = @(Get-StrListParam $Abis 'Abis')[0]
            if ($abi -ne 'arm64-v8a') { throw "Harmony 仅支持 abi=arm64-v8a（实际 $abi）" }

            $v = New-MobileVariant -Version $Version -VersionCode $VersionCode -Url $url -Sha256 $publishSha `
                -Size $publishSize -Abi $abi -SdkValue $apiValue -SdkField 'api' -Channel $Channel `
                -MinVersion $MinVersion -Notes $Notes -PublishedAt $PublishedAt -RolloutPercent $RolloutPercent
            [void]$newHarmony.Add($v)

            New-Item -ItemType Directory -Force -Path (Join-Path $outFull 'harmony') | Out-Null
            $destHap = Join-Path (Join-Path $outFull 'harmony') $publishFileName
            if ([System.IO.Path]::GetFullPath($destHap) -ne $hapFull) {
                if (Test-Path -LiteralPath $destHap -PathType Leaf) {
                    $existSha = Get-Sha256Lower $destHap
                    $existSize = [long](Get-Item -LiteralPath $destHap).Length
                    if ($existSha -ne $publishSha -or $existSize -ne $publishSize) {
                        throw "目标包已存在且内容不同，拒绝覆盖: harmony/$publishFileName（existing sha=$existSha size=$existSize）"
                    }
                    Write-Host "目标包已存在且内容一致，复用: harmony/$publishFileName"
                } elseif (Test-Path -LiteralPath $destHap) {
                    throw "目标路径已存在且不是文件: harmony/$publishFileName"
                } else {
                    Copy-Item -LiteralPath $hapFull -Destination $destHap
                }
            }
            if ((Get-Sha256Lower $destHap) -ne $publishSha -or (Get-Item -LiteralPath $destHap).Length -ne $publishSize) {
                throw 'HAP 复制到输出目录后 size/sha256 不一致（拷贝损坏）'
            }
        } else {
            Write-Host 'Harmony: 未提供 -HapPath，本次不新增 harmony variant（不伪造 release 包；最终清单若无任何非空平台则失败）'
        }
    }

    # --- 合并（按 platform+abi+channel[+minSdk/api] 替换，保留其它渠道/平台 variant） ---
    function Build-PlatformVariants($ExistingList, $NewList, [string]$Plat, [bool]$IsTarget) {
        $out = New-Object System.Collections.ArrayList
        if ($IsTarget) {
            $newKeys = @{}
            foreach ($nv in $NewList) { $newKeys[(Get-VariantKey $nv $Plat)] = $true }
            foreach ($ev in $ExistingList) {
                $k = Get-VariantKey $ev $Plat
                if (-not $newKeys.ContainsKey($k)) { [void]$out.Add($ev) }
            }
            foreach ($nv in $NewList) { [void]$out.Add($nv) }
        } else {
            foreach ($ev in $ExistingList) { [void]$out.Add($ev) }
        }
        return , $out
    }

    $androidVariants = Build-PlatformVariants $existingAndroid $newAndroid 'android' ($Platform -eq 'android')
    $harmonyVariants = Build-PlatformVariants $existingHarmony $newHarmony 'harmony' ($Platform -eq 'harmony')

    # --- P0：只输出有 variant 的平台对象（禁止 variants:[]）；至少一个平台非空 ---
    $platformsObj = [ordered]@{}
    if ($androidVariants.Count -gt 0) {
        $platformsObj['android'] = [ordered]@{ appId = $script:AppId; variants = $androidVariants }
    }
    if ($harmonyVariants.Count -gt 0) {
        $platformsObj['harmony'] = [ordered]@{ appId = $script:AppId; variants = $harmonyVariants }
    }
    if ($platformsObj.Count -lt 1) {
        throw '最终清单没有任何非空平台 variants（拒绝生成空清单；请提供包或使用 -MergeExisting 保留已有平台）'
    }
    foreach ($pn in @($platformsObj.Keys)) {
        if ($null -eq $platformsObj[$pn].variants -or $platformsObj[$pn].variants.Count -lt 1) {
            throw "最终清单出现 variants:[] 的平台对象: $pn"
        }
    }

    # --- P1-1：同一 URL 只能对应同一 (sha256,size)；新 URL 与旧 variant 冲突直接失败 ---
    $urlSig = @{}
    foreach ($pn in @($platformsObj.Keys)) {
        foreach ($v in $platformsObj[$pn].variants) {
            $u = [string]$v.url
            if (-not $u) { throw "最终清单存在空 url（平台 $pn）" }
            $sigKey = "$(([string]$v.sha256).ToLowerInvariant())|$([string]$v.size)"
            if ($urlSig.ContainsKey($u)) {
                if ($urlSig[$u] -ne $sigKey) {
                    throw "最终清单 URL 冲突: $u 对应不同 (sha256,size): $($urlSig[$u]) vs $sigKey"
                }
            } else {
                $urlSig[$u] = $sigKey
            }
        }
    }

    $manifestObj = [ordered]@{
        schema      = $script:SchemaName
        generatedAt = $generatedAt
        platforms   = $platformsObj
    }

    $json = ($manifestObj | ConvertTo-Json -Depth 10) -replace "`r`n", "`n"
    if (-not $json.EndsWith("`n")) { $json += "`n" }

    # --- 签名（Ed25519 覆盖 manifest 原始字节） ---
    $manifestBytes = Get-Utf8Bytes $json
    $sigBytes = Invoke-Ed25519Sign $seedBytes $manifestBytes
    if (-not (Invoke-Ed25519Verify $embeddedPub $manifestBytes $sigBytes)) { throw '签名自验失败（拒绝产出发布物）' }
    $sigText = [Convert]::ToBase64String($sigBytes) + "`n"
    $sigTextBytes = $script:Ascii.GetBytes($sigText)

    # --- 先写临时文件：验签 + 最终清单结构/URL 一致性/本地包全量回读全部通过后才原子落位 ---
    New-Item -ItemType Directory -Force -Path $outFull | Out-Null
    $tmpManifest = "$manifestPath.tmp"
    $tmpSig = "$sigPath.tmp"
    [System.IO.File]::WriteAllBytes($tmpManifest, $manifestBytes)
    [System.IO.File]::WriteAllBytes($tmpSig, $sigTextBytes)
    $backPlatformNames = @()
    $manifestSha = ''
    $localVerifiedGroups = 0
    $localVerifiedVariants = 0
    $unverifiedOld = New-Object System.Collections.ArrayList
    try {
        # 回读临时文件原始字节：验签 + 篡改 1 字节拒绝
        $tmpBytes = Test-ManifestSignature $tmpManifest $tmpSig $embeddedPub
        $manifestSha = (Get-FileHash -LiteralPath $tmpManifest -Algorithm SHA256).Hash.ToLowerInvariant()
        $shaAlg = [System.Security.Cryptography.SHA256]::Create()
        try { $tmpHash = $shaAlg.ComputeHash($tmpBytes) } finally { $shaAlg.Dispose() }
        $tmpSha = (($tmpHash | ForEach-Object { $_.ToString('x2') }) -join '')
        if ($manifestSha -ne $tmpSha) { throw 'manifest 回读字节哈希异常' }
        if ($tmpBytes.Length -ge 3 -and $tmpBytes[0] -eq 0xEF -and $tmpBytes[1] -eq 0xBB -and $tmpBytes[2] -eq 0xBF) {
            throw 'manifest 含 UTF-8 BOM（违反原始字节签名约定）'
        }
        $readBackText = $script:Utf8NoBom.GetString($tmpBytes)
        try { $back = $readBackText | ConvertFrom-Json } catch { throw 'manifest 不是合法 JSON' }
        if ($back.schema -ne $script:SchemaName) { throw "manifest schema 异常: $($back.schema)" }

        # --- P0：平台对象规则（存在即非空；至少一个平台）；P1-1：URL 一致性 + 全量 variant 本地回读 ---
        foreach ($pp in $back.platforms.PSObject.Properties) { $backPlatformNames += $pp.Name }
        if ($backPlatformNames.Count -lt 1) { throw 'manifest 没有任何平台对象' }
        $backUrlSig = @{}
        $localGroups = [ordered]@{}
        foreach ($pn in $backPlatformNames) {
            if ($pn -notin @('android', 'harmony')) { throw "manifest 出现未知平台对象: $pn" }
            $pf = $back.platforms.$pn
            if ([string]$pf.appId -ne $script:AppId) { throw "manifest $pn.appId 异常: $($pf.appId)" }
            $pvs = @()
            if ($null -ne $pf.variants) { $pvs = @($pf.variants) }
            if ($pvs.Count -lt 1) { throw "manifest 平台 $pn 的 variants 为空（禁止 variants:[]）" }
            foreach ($bv in $pvs) {
                $u = [string]$bv.url
                if (-not $u) { throw "manifest $pn 存在空 url" }
                $sha = ([string]$bv.sha256).ToLowerInvariant()
                $sz = [long]$bv.size
                $sigKey = "$sha|$sz"
                if ($backUrlSig.ContainsKey($u)) {
                    if ($backUrlSig[$u] -ne $sigKey) { throw "manifest URL 冲突: $u 对应不同 (sha256,size)" }
                } else {
                    $backUrlSig[$u] = $sigKey
                }
                $gk = "$pn|$u"
                if (-not $localGroups.Contains($gk)) {
                    $localGroups[$gk] = @{ Platform = $pn; Url = $u; Sha256 = $sha; Size = $sz; Variants = 0 }
                } elseif ($localGroups[$gk].Sha256 -ne $sha -or $localGroups[$gk].Size -ne $sz) {
                    throw "manifest 同平台同 URL 冲突: $u"
                }
                $localGroups[$gk].Variants = [int]$localGroups[$gk].Variants + 1
            }
        }

        # 本次新增 URL（用于判断本地缺失是否不可接受）
        $newUrls = @{}
        foreach ($nv in $newAndroid) { $newUrls[([string]$nv.url)] = $true }
        foreach ($nv in $newHarmony) { $newUrls[([string]$nv.url)] = $true }
        # 说明：$newUrls 可为空（-MergeExisting 仅合并/重签已有清单，无新包）；只要最终清单至少一个非空平台即可

        foreach ($gk in @($localGroups.Keys)) {
            $g = $localGroups[$gk]
            $fname = Get-UrlFileName ([string]$g.Url)
            $localFile = Join-Path (Join-Path $outFull ([string]$g.Platform)) $fname
            $isNewUrl = $newUrls.ContainsKey([string]$g.Url)
            if (Test-Path -LiteralPath $localFile -PathType Leaf) {
                $actualSha = Get-Sha256Lower $localFile
                $actualSize = [long](Get-Item -LiteralPath $localFile).Length
                if ($actualSha -ne $g.Sha256) { throw "本地回读失败：$($g.Platform)/$fname sha256 与 manifest 不一致" }
                if ($actualSize -ne $g.Size) { throw "本地回读失败：$($g.Platform)/$fname size($actualSize) 与 manifest($($g.Size)) 不一致" }
                $localVerifiedGroups++
                $localVerifiedVariants += [int]$g.Variants
            } elseif ($isNewUrl) {
                throw "回读失败：本次新增 URL 的本地包不存在: $($g.Platform)/$fname"
            } else {
                [void]$unverifiedOld.Add("$($g.Platform)/$fname")
            }
        }
        if ($newUrls.Count -gt 0 -and $localVerifiedGroups -lt 1) { throw '本地回读失败：没有任何可本地复核的新产物 URL 组' }
        if ($unverifiedOld.Count -gt 0) {
            $oldListText = (@($unverifiedOld) -join ', ')
            if (-not $AllowUnverifiedOldUrl) {
                throw "本地回读失败：最终清单有 $($unverifiedOld.Count) 个保留旧 URL 在本地产物中缺失/未本地复核（默认 FAIL；确认旧包由线上回读补证后可显式加 -AllowUnverifiedOldUrl）：$oldListText"
            }
            Write-Host "WARN 已指定 -AllowUnverifiedOldUrl：$($unverifiedOld.Count) 个保留旧 URL 未本地复核，需线上回读确认：$oldListText"
        }

        # 全部通过才原子落位
        Move-Item -LiteralPath $tmpManifest -Destination $manifestPath -Force
        Move-Item -LiteralPath $tmpSig -Destination $sigPath -Force
    } finally {
        if (Test-Path -LiteralPath $tmpManifest) { Remove-Item -LiteralPath $tmpManifest -Force -ErrorAction SilentlyContinue }
        if (Test-Path -LiteralPath $tmpSig) { Remove-Item -LiteralPath $tmpSig -Force -ErrorAction SilentlyContinue }
    }

    # --- 生成后最终回读：重新读取 manifest 原始字节验 .sig + 与已校验字节一致 ---
    $readBackBytes = Test-ManifestSignature $manifestPath $sigPath $embeddedPub
    $finalSha = (Get-FileHash -LiteralPath $manifestPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($finalSha -ne $manifestSha) { throw '最终 manifest 与已校验字节不一致（落盘异常）' }
    $shaAlg = [System.Security.Cryptography.SHA256]::Create()
    try { $finalHash = $shaAlg.ComputeHash($readBackBytes) } finally { $shaAlg.Dispose() }
    $finalReadSha = (($finalHash | ForEach-Object { $_.ToString('x2') }) -join '')
    if ($finalReadSha -ne $finalSha) { throw '最终 manifest 回读字节哈希异常' }

    $newList = $newAndroid
    if ($Platform -ne 'android') { $newList = $newHarmony }

    # --- 汇总输出 ---
    $embeddedFp = Get-Ed25519Fingerprint $embeddedPub
    Write-Host ''
    Write-Host '================= Mobile OTA 发布物已生成 ================='
    Write-Host "platform     : $Platform"
    Write-Host "outputDir    : $outFull"
    Write-Host "manifest     : $manifestPath"
    Write-Host "signature    : $sigPath"
    Write-Host "generatedAt  : $generatedAt"
    Write-Host "manifestSha256: $manifestSha"
    Write-Host "pubkey指纹(前16): $embeddedFp"
    if ($publishFileName) {
        Write-Host "package      : $Platform/$publishFileName"
        Write-Host "packageSha256: $publishSha"
        Write-Host "packageSize  : $publishSize"
    }
    Write-Host "variants     : android=$($androidVariants.Count) harmony=$($harmonyVariants.Count) (new=$($newList.Count))"
    Write-Host "platforms    : $(@($backPlatformNames) -join ', ')"
    Write-Host "localCheck   : URL组通过=$localVerifiedGroups（覆盖 variants=$localVerifiedVariants），未本地复核旧URL=$($unverifiedOld.Count)"
    foreach ($u in $unverifiedOld) {
        Write-Host "  WARN 未本地复核（本地无该旧包，需线上回读确认；未与新 variant 冲突）: $u"
    }
    Write-Host 'manifest 摘要:'
    Write-Host $json
    Write-Host '================= 下一步（本脚本不执行上传） ================='
    if ($publishFileName) {
        Write-Host "1) 先传包: $Platform/$publishFileName → <webroot>/ota/mobile/$Platform/（临时名→原子 rename）"
    } else {
        Write-Host '1) 本次未新增包文件（仅合并/重签已有清单，上传前请确认清单引用的包仍在原 URL）'
    }
    Write-Host '2) 再传签名: manifest.json.sig（须先于 manifest）'
    Write-Host '3) 最后传清单: manifest.json（唯一原子切换点）'
    Write-Host '4) 回读: 全量下载包比对 size/sha256；回读 manifest 原始字节比对 sha256 并验 .sig；确认 Cache-Control: no-cache, must-revalidate'
    Write-Host '5) 密钥纪律: 私钥仅发布机持有；一次定稿、一次签名、一次部署'
    if ($unverifiedOld.Count -gt 0) {
        Write-Host 'PASS 口径: 本次生成、签名与可用本地项通过；存在未本地复核的旧 URL（已显式允许），必须线上回读确认。'
        Write-Host 'MOBILE-OTA-PUBLISH=PASS_WITH_UNVERIFIED_OLD'
    } else {
        Write-Host 'PASS 口径: 本次生成、签名与最终清单全部 variant 的本地复核通过。'
        Write-Host 'MOBILE-OTA-PUBLISH=PASS'
    }
    exit 0
}
catch {
    if ($SelfTest) {
        Write-Host "MOBILE-OTA-SELFTEST=FAIL reason=$($_.Exception.Message)"
    } else {
        Write-Host ''
        Write-Host "MOBILE-OTA-PUBLISH=FAIL reason=$($_.Exception.Message)" -ForegroundColor Red
    }
    exit 1
}
