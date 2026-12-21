#!/bin/zsh
# 构建并打开网页 GUI（等价于 make gui-run）：
# 启动本地服务并让浏览器打开概览 / 导出 / 恢复 / 清理面板
set -e
cd "$(dirname "$0")"
make gui-run
