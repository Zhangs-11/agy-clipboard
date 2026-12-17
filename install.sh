#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
destination="$HOME/Applications/AGYClipboard.app"
if [[ -e "$destination" || -L "$destination" ]]; then
    echo "已存在 ${destination}。请先退出助手并将旧版移到备份目录。" >&2
    exit 1
fi
bash build.sh
mkdir -p "$HOME/Applications"
ditto build/AGYClipboard.app "$destination"
codesign --verify --strict "$destination"
echo "已安装到 ${destination}。请双击启动，并在系统设置中允许辅助功能。"
