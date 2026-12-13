# android/build-rust.ps1 — EasySSH Android Rust 原生桥构建脚本
# 产物链：crates/easyssh-android（uniffi cdylib）
#   ① cargo ndk 三 ABI（arm64-v8a / armeabi-v7a / x86_64）release 编 so
#   ② host cdylib → uniffi-bindgen 生成 Kotlin（包名 easyssh_android）
#   ③ so → android/app/src/main/jniLibs/<abi>/libeasyssh_android.so
#     Kotlin → android/app/src/main/java/easyssh_android/easyssh_android.kt
# 用法：powershell -File build-rust.ps1            # release
#       powershell -File build-rust.ps1 -Debug     # debug profile
param(
    [switch]$Debug
)
$ErrorActionPreference = "Stop"

$androidDir = $PSScriptRoot
$repoRoot = Split-Path $androidDir -Parent
$crate = Join-Path $repoRoot "crates\easyssh-android"
$profileName = if ($Debug) { "debug" } else { "release" }

Write-Host "== [1/4] cargo ndk build ($profileName) x arm64-v8a armeabi-v7a x86_64 =="
Push-Location $crate
try {
    # cargo-ndk：-o 指定 so 输出根，自动落 <root>/<abi>/libeasyssh_android.so
    if ($Debug) {
        cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 -o target\ndk-jniLibs build
    } else {
        cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 -o target\ndk-jniLibs build --release
    }
    if ($LASTEXITCODE -ne 0) { throw "cargo ndk build failed (exit $LASTEXITCODE)" }

    Write-Host "== [2/4] host cdylib build（uniffi 元数据提取用）=="
    if ($Debug) {
        cargo build
    } else {
        cargo build --release
    }
    if ($LASTEXITCODE -ne 0) { throw "host cargo build failed (exit $LASTEXITCODE)" }
    $hostLib = Join-Path $crate "target\$profileName\easyssh_android.dll"
    if (-not (Test-Path $hostLib)) { throw "host cdylib not found: $hostLib" }

    Write-Host "== [3/4] uniffi-bindgen generate Kotlin =="
    cargo run --bin uniffi-bindgen -- generate --library $hostLib --language kotlin --out-dir bindings\android
    if ($LASTEXITCODE -ne 0) { throw "uniffi-bindgen generate failed (exit $LASTEXITCODE)" }

    Write-Host "== [4/4] 集成：so → jniLibs，Kotlin → app src java =="
    $jniLibs = Join-Path $androidDir "app\src\main\jniLibs"
    foreach ($abi in @("arm64-v8a", "armeabi-v7a", "x86_64")) {
        $src = Join-Path $crate "target\ndk-jniLibs\$abi\libeasyssh_android.so"
        if (-not (Test-Path $src)) { throw "so not found: $src" }
        $dstDir = Join-Path $jniLibs $abi
        New-Item -ItemType Directory -Force $dstDir | Out-Null
        Copy-Item $src (Join-Path $dstDir "libeasyssh_android.so") -Force
        Write-Host "  copied $abi/libeasyssh_android.so"
    }

    $ktSrcDir = Join-Path $crate "bindings\android"
    $javaDir = Join-Path $androidDir "app\src\main\java"
    # uniffi 0.28 生成结构：<out>/uniffi/easyssh_android/easyssh_android.kt（包名 uniffi.easyssh_android）
    # 按目录树整体映射到 java 源集：java/uniffi/easyssh_android/
    if (-not (Test-Path $ktSrcDir)) { throw "no generated kotlin dir under $ktSrcDir" }
    foreach ($pkgDir in (Get-ChildItem $ktSrcDir -Directory)) {
        $dstPkg = Join-Path $javaDir $pkgDir.Name
        if (Test-Path $dstPkg) { Remove-Item $dstPkg -Recurse -Force }
        Copy-Item $pkgDir.FullName $dstPkg -Recurse -Force
        Write-Host "  copied kotlin bindings → app\src\main\java\$($pkgDir.Name)\"
    }
} finally {
    Pop-Location
}
Write-Host "== build-rust.ps1 done =="

# -*- strip so（体积） -*-  cargo/ndk 产物默认带调试符号，单 ABI 可达 130MB+；此处显式剥离。
$stripExe = Get-ChildItem "$env:LOCALAPPDATA\Android\Sdk\ndk" -Recurse -Filter llvm-strip.exe -ErrorAction SilentlyContinue | Select-Object -First 1
if ($stripExe) {
    Write-Host "== [3.5/4] llvm-strip 剥离 so 符号 =="
    Get-ChildItem "$PSScriptRoot\app\src\main\jniLibs" -Recurse -Filter *.so -ErrorAction SilentlyContinue | ForEach-Object {
        $before = [math]::Round($_.Length / 1MB, 1)
        & $stripExe.FullName --strip-unneeded $_.FullName 2>&1 | Out-Null
        $after = [math]::Round((Get-Item $_.FullName).Length / 1MB, 1)
        Write-Host ("   {0}: {1}MB -> {2}MB" -f $_.Name, $before, $after)
    }
} else {
    Write-Warning "llvm-strip 未找到（NDK 未安装？）—— so 未剥离，APK 会偏大"
}