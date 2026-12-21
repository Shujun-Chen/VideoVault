#!/bin/zsh
# 编译 VideoVault（等价于 make build）：
#   Rust CLI 核心 + Go PhotoKit 桥接/网页 GUI 服务 + TypeScript 前端
set -e
cd "$(dirname "$0")"
make build
