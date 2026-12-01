#!/bin/zsh
# 编译 VideoVault（兼容旧用法，等价于 make build）
cd "$(dirname "$0")"
swiftc -O -swift-version 5 Sources/*.swift -o videovault && echo "编译完成: ./videovault"
