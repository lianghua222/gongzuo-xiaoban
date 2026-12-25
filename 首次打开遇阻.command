#!/bin/bash
# 首次打开如果提示「无法验证开发者」或「已损坏」，双击本脚本即可解除限制

DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$DIR/工作小伴.app"

echo "正在解除 macOS 的隔离标记..."
xattr -dr com.apple.quarantine "$APP" 2>/dev/null

if [ -d "$APP" ]; then
    echo "✅ 完成。现在可以直接双击「工作小伴.app」打开。"
else
    echo "⚠️ 没找到 工作小伴.app，请确保本脚本和应用在同一个文件夹里。"
fi

echo ""
read -r -p "按回车关闭窗口..."
