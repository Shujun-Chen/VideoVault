#!/bin/bash
# 编译 VideoVault GUI 并打包成 .app
#
# 说明：
# - 不用 xcodeproj，直接 swiftc + 手工组装 .app，避免依赖工程文件与 xcodebuild。
# - SwiftUI 的 @State/@ObservableObject 等宏需要 SwiftUI 宏插件；
#   Command Line Tools 的 SDK 里没有这些插件，所以优先使用 Xcode 工具链，
#   通过 DEVELOPER_DIR 指定，不修改系统全局的 xcode-select 设置。
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="VideoVault"
BUILD_DIR="build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
BIN_NAME="videovault"

# 1. CLI 必须先存在（GUI 只是它的外壳）
if [ ! -x "./$BIN_NAME" ]; then
  echo "==> 先编译 CLI"
  make build
fi

# 2. 选择工具链
# Xcode 的 swiftc 在 Toolchains 子目录下，Command Line Tools 的在 usr/bin 下。
TOOLCHAIN_DIR=""
SWIFTC=""
for candidate in \
  "/Applications/Xcode.app/Contents/Developer" \
  "$(xcode-select -p 2>/dev/null || true)" \
  "/Library/Developer/CommandLineTools"; do
  toolchain_swiftc="$candidate/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
  if [ -x "$toolchain_swiftc" ] && [ -d "$candidate/Platforms/MacOSX.platform" ]; then
    TOOLCHAIN_DIR="$candidate"
    SWIFTC="$toolchain_swiftc"
    break
  fi
  if [ -x "$candidate/usr/bin/swiftc" ] && [ -d "$candidate/Platforms/MacOSX.platform" ]; then
    TOOLCHAIN_DIR="$candidate"
    SWIFTC="$candidate/usr/bin/swiftc"
    break
  fi
done

if [ -z "$SWIFTC" ]; then
  SWIFTC="swiftc"
else
  export DEVELOPER_DIR="$TOOLCHAIN_DIR"
fi

SDK_PATH="$("$SWIFTC" -print-target-info 2>/dev/null \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["paths"]["sdkPath"])' 2>/dev/null \
  || xcrun --show-sdk-path)"

# 3. 编译 GUI
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources" "$BUILD_DIR/module-cache"
echo "==> 编译 GUI（工具链: ${TOOLCHAIN_DIR:-system}）"

ARCH_FLAGS=""
if [[ "$(uname -m)" == "arm64" ]]; then
  ARCH_FLAGS="-target arm64-apple-macosx13.0"
else
  ARCH_FLAGS="-target x86_64-apple-macosx13.0"
fi

"$SWIFTC" -O -swift-version 5 \
  $ARCH_FLAGS \
  -sdk "$SDK_PATH" \
  -module-cache-path "$BUILD_DIR/module-cache" \
  -framework SwiftUI -framework AppKit -framework Photos -framework CoreLocation \
  -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME" \
  GUI/App/*.swift GUI/Support/*.swift GUI/Views/*.swift

# 4. 组装 bundle
cp GUI/Resources/Info.plist "$APP_BUNDLE/Contents/Info.plist"
printf 'APPL????' > "$APP_BUNDLE/Contents/PkgInfo"

# 把 CLI 也打进包里：用户单独拷走 .app 也能工作（运行时仍优先用 ~/.local/bin 的版本）
cp "./$BIN_NAME" "$APP_BUNDLE/Contents/Resources/$BIN_NAME"
chmod +x "$APP_BUNDLE/Contents/Resources/$BIN_NAME"

# 5. ad-hoc 签名（本地运行足够；对外分发需要开发者证书 + 公证）
codesign --force --deep --sign - --identifier "local.videovault.gui" \
  "$APP_BUNDLE" >/dev/null 2>&1 || echo "⚠︎ ad-hoc 签名失败，本地仍可用 open 打开"

echo "✅ GUI 打包完成: $APP_BUNDLE"
echo "   打开: open \"$APP_BUNDLE\""
