#!/usr/bin/env bash
# EasySSH v4 (Tauri 2) Windows 交叉构建（Linux + mingw-w64，无需 Windows 环境）
# 依赖：
#   1) rustup + rust（stable）+ target x86_64-pc-windows-gnu
#   2) mingw-w64 工具链（EL8: mingw64-gcc/binutils/crt/headers rpms 解包到 ~/mingw-prefix）
#   3) ~/.cargo/config.toml（linker/rustflags/env 配置，见仓库内 scripts/setup-mingw.md）
# 产物：dist/EasySSH-v4-win64.zip（EasySSH.exe + WebView2Loader.dll）
set -euo pipefail
cd "$(dirname "$0")/../src-tauri"

source "$HOME/.cargo/env" 2>/dev/null || true
PATH="$HOME/mingw-prefix/bin:$PATH"

echo "==> cargo build --release (x86_64-pc-windows-gnu)"
cargo build --release --target x86_64-pc-windows-gnu

EXE="target/x86_64-pc-windows-gnu/release/easyssh.exe"
# v4.3.0:workspace 根 target 目录 + find 定位 DLL（构建哈希目录会变化）
WV=$(find target/x86_64-pc-windows-gnu/release/build -path '*webview2-com-sys*' -name 'WebView2Loader.dll' -path '*x64*' 2>/dev/null | head -1)
[ -f "$EXE" ] || { echo "缺少 $EXE"; exit 1; }
[ -f "$WV" ] || { echo "缺少 WebView2Loader.dll"; exit 1; }

OUT="../dist"
# 裁定 A：版本唯一来源 = 仓库根 VERSION；必须去 CR（发布机/本机混用 CRLF 时 5.3.10\r 会污染 tag 与产物版本）
VERSION=$(tr -d '\r' < ../VERSION | tr -d '[:space:]')
[ -n "$VERSION" ] || { echo "缺少 ../VERSION"; exit 1; }
printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "VERSION 格式非法: $VERSION"; exit 1; }
mkdir -p "$OUT"
ROOT="$PWD/.."
PKG="/tmp/EasySSH-pkg-$VERSION"
rm -rf "$PKG" && mkdir -p "$PKG"
cp "$EXE" "$PKG/EasySSH.exe"
cp "$WV" "$PKG/WebView2Loader.dll"
(cd "$PKG" && zip -qr "$ROOT/dist/EasySSH-v$VERSION-win64.zip" .)
echo "✅ zip 构建完成: dist/EasySSH-v$VERSION-win64.zip ($(du -h "$ROOT/dist/EasySSH-v$VERSION-win64.zip" | cut -f1))"

# 单文件 NSIS 引导安装器（与历史发布物 EasySSH-$VERSION.exe 同构）
MAKENSIS=$(find /opt/dsh/.cache/electron-builder-nsis-manual -name makensis -path '*linux*' 2>/dev/null | head -1)
if [ -n "${MAKENSIS:-}" ]; then
  "$MAKENSIS" -V2 \
    -DOUTFILE="$OUT/EasySSH-$VERSION.exe" \
    -DVERSION="$VERSION" -DVER4="$VERSION.0" \
    -DICON="$ROOT/src-tauri/icons/icon.ico" \
    -DAPP_EXE="$ROOT/$EXE" -DLOADER_DLL="$ROOT/$WV" \
    "$ROOT/nsis/bootstrap-v4.nsi" && \
    echo "✅ 安装器构建完成: dist/EasySSH-$VERSION.exe"
else
  echo "⚠ 未找到 makensis，跳过单文件安装器"
fi
