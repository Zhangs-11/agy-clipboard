#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

replace=0
for arg in "$@"; do
    case "$arg" in
        --replace)
            replace=1
            ;;
        -h|--help)
            echo "Usage: ./install.sh [--replace]"
            echo "  --replace  Replace an existing ~/Applications/AGYClipboard.app after you quit it."
            exit 0
            ;;
        *)
            echo "未知参数: $arg (支持 --replace 或 --help)" >&2
            exit 2
            ;;
    esac
done

destination="$HOME/Applications/AGYClipboard.app"
if [[ -e "$destination" || -L "$destination" ]]; then
    if [[ "$replace" -ne 1 ]]; then
        echo "已存在 ${destination}。请先退出助手，备份旧版，或使用 ./install.sh --replace 覆盖安装。" >&2
        exit 1
    fi
    if pgrep -x AGYClipboard >/dev/null 2>&1; then
        echo "检测到 AGYClipboard 正在运行。请先从菜单栏「AGY ⌘ → 退出快捷键助手」后再运行 ./install.sh --replace。" >&2
        exit 1
    fi
fi

bash build.sh
mkdir -p "$HOME/Applications"
if [[ "$replace" -eq 1 && ( -e "$destination" || -L "$destination" ) ]]; then
    rm -rf "$destination"
fi
ditto build/AGYClipboard.app "$destination"
codesign --verify --strict "$destination"
if [[ -x "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister" ]]; then
    "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister" -f "$destination" || true
fi
echo "已安装到 ${destination}。请双击启动，并在系统设置中允许辅助功能。"
if [[ "$replace" -eq 1 ]]; then
    echo "提示：覆盖升级后若辅助功能未生效，可先运行：tccutil reset Accessibility io.github.zhangs-11.AGYClipboard"
fi
