#!/bin/bash
# 安装「解析组件」yt-dlp —— 用于把 YouTube / B站 等网页链接解析成音频
# 双击运行即可；文件会装到 ~/Library/Application Support/定时音乐/bin/

set -e

DIR="$HOME/Library/Application Support/工作小伴/bin"
URL="https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos"

echo "================================"
echo "  工作小伴 · 安装解析组件"
echo "================================"
echo ""

mkdir -p "$DIR"

# 自动沿用 macOS 系统代理（GitHub 在国内常需代理）
PROXY_HOST=$(scutil --proxy | awk '/HTTPSProxy/ {print $3}')
PROXY_PORT=$(scutil --proxy | awk '/HTTPSPort/ {print $3}')
PROXY_ARG=""
if [ -n "$PROXY_HOST" ] && [ -n "$PROXY_PORT" ]; then
    PROXY_ARG="-x http://$PROXY_HOST:$PROXY_PORT"
    echo "使用系统代理：http://$PROXY_HOST:$PROXY_PORT"
fi

echo "正在下载 yt-dlp（约 35 MB）..."
if ! curl -L --fail --progress-bar $PROXY_ARG --max-time 600 -o "$DIR/yt-dlp.part" "$URL"; then
    rm -f "$DIR/yt-dlp.part"
    echo ""
    echo "❌ 下载失败：GitHub 无法访问。"
    echo "   请开启代理/VPN 后重试，或手动执行：brew install yt-dlp"
    echo ""
    read -r -p "按回车关闭窗口..."
    exit 1
fi

mv "$DIR/yt-dlp.part" "$DIR/yt-dlp"
chmod +x "$DIR/yt-dlp"
xattr -dr com.apple.quarantine "$DIR/yt-dlp" 2>/dev/null || true

echo ""
echo "✅ 安装完成，版本：$("$DIR/yt-dlp" --version)"
echo "   现在回到「工作小伴」，点「立即播放」即可解析网页链接。"
echo ""
read -r -p "按回车关闭窗口..."
