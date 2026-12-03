# EasySSH H2 原生桥构建脚本（Windows / DevEco 环境）
# 用法: .\scripts\build-ohos-bridge.ps1 [-Arch aarch64|x86_64|both] [-Install]
# 产物:
#   crates/easyssh-ohos/target/aarch64-unknown-linux-ohos/release/libeasyssh_napi.so  (真机)
#   crates/easyssh-ohos/target/x86_64-unknown-linux-ohos/release/libeasyssh_napi.so   (模拟器)
# 可选 -Install: 把两个 so 拷入 harmony/entry/libs/{arm64-v8a,x86_64}/ 供 HAP 打包
param(
    [ValidateSet("aarch64", "x86_64", "both")]
    [string]$Arch = "both",
    [switch]$Install
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot                 # EasySSH\
$crate = Join-Path $root "crates\easyssh-ohos"
$llvm = "C:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\native\llvm\bin"
$arShort = "C:\PROGRA~1\Huawei\DEVECO~1\sdk\default\OPENHA~1\native\llvm\bin\llvm-ar.exe"  # cc-rs AR 按空白拆分，必须用短路径

# rustup ohos std（tier2, self-contained 无 C 运行时）+ DevEco native llvm + sysroot
# 依赖: rustup target add aarch64-unknown-linux-ohos x86_64-unknown-linux-ohos
$env:CC_aarch64_unknown_linux_ohos = Join-Path $crate "ohos-clang-aarch64.cmd"
$env:CC_x86_64_unknown_linux_ohos = Join-Path $crate "ohos-clang-x86_64.cmd"
$env:AR_aarch64_unknown_linux_ohos = $arShort
$env:AR_x86_64_unknown_linux_ohos = $arShort

$targets = if ($Arch -eq "both") { @("aarch64-unknown-linux-ohos", "x86_64-unknown-linux-ohos") }
           else { @("$Arch-unknown-linux-ohos") }

Push-Location $crate
try {
    foreach ($t in $targets) {
        Write-Host "=== cargo build --release --target $t ==="
        # cargo 的 stderr warning（如 unused import）在 PS5.1 + ErrorActionPreference=Stop
        # 下会被放大为 NativeCommandError 致脚本中断（H2 W3 实测踩坑），构建期间放宽
        $ErrorActionPreference = "Continue"
        cargo build --release --target $t
        $ErrorActionPreference = "Stop"
        if ($LASTEXITCODE -ne 0) { throw "cargo build failed for $t (exit $LASTEXITCODE)" }
    }
} finally {
    Pop-Location
}

if ($Install) {
    $libs = Join-Path $root "harmony\entry\libs"
    New-Item -ItemType Directory -Force -Path (Join-Path $libs "arm64-v8a") | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $libs "x86_64") | Out-Null
    Copy-Item -Force (Join-Path $crate "target\aarch64-unknown-linux-ohos\release\libeasyssh_napi.so") (Join-Path $libs "arm64-v8a\libeasyssh_napi.so")
    Copy-Item -Force (Join-Path $crate "target\x86_64-unknown-linux-ohos\release\libeasyssh_napi.so") (Join-Path $libs "x86_64\libeasyssh_napi.so")
    Write-Host "so 已拷贝到 harmony\entry\libs\{arm64-v8a,x86_64}\libeasyssh_napi.so"
}

# HAP 打包（so 已在 entry/libs 时执行）
# cd harmony; hvigorw assembleHap --mode module -p product=default -p buildMode=debug
# 安装: hdc install -r entry\build\default\outputs\default\entry-default-signed.hap
