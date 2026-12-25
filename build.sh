#!/bin/bash
# 一键编译：生成可双击运行的「定时音乐.app」（Intel + Apple 芯片通用）
set -e
cd "$(dirname "$0")"

APP="工作小伴.app"
NAME="GongzuoXiaoban"
BIN="$APP/Contents/MacOS/$NAME"

rm -rf "$APP" build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build

build_arch() {
    local arch="$1" out="$2"
    swiftc -O -target "${arch}-apple-macos11" -o "$out" main.swift \
        -framework Cocoa -framework AVFoundation
}

echo "==> 编译 x86_64（Intel）"
build_arch x86_64 build/x86_64

echo "==> 编译 arm64（Apple 芯片）"
if build_arch arm64 build/arm64; then
    echo "==> 合并为通用二进制"
    lipo -create build/x86_64 build/arm64 -output "$BIN"
else
    echo "!! arm64 编译失败，仅生成 Intel 版本"
    cp build/x86_64 "$BIN"
fi

cp Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# 应用图标（icns 已在工程内预生成；若缺失则跳过，不影响运行）
if [ -f AppIcon.icns ]; then
    cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
    echo "==> 已安装应用图标"
fi

echo "==> 本地签名（ad-hoc）"
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "（签名跳过，不影响本机运行）"

lipo -info "$BIN" 2>/dev/null || true
echo "==> 完成：$(pwd)/$APP"
du -sh "$APP"
