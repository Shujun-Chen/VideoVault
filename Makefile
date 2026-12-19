.PHONY: build install check clean gui gui-run test

PREFIX ?= $(HOME)/.local

build:
	@swiftc -O -swift-version 5 Sources/*.swift -o videovault
	@echo "✅ 编译完成: ./videovault"

install: build
	@mkdir -p $(PREFIX)/bin
	@cp videovault $(PREFIX)/bin/videovault
	@echo "✅ 已安装到 $(PREFIX)/bin/videovault"

check:
	@swiftc -typecheck -swift-version 5 Sources/*.swift
	@echo "✅ 静态检查通过"

gui:
	@./build-gui.sh

gui-run: gui
	@open build/VideoVault.app

# 不需要照片权限、也不会碰相册的安全自检：只验证 CLI 的文本/JSON 输出契约
test: build
	@./Tools/smoke-test.sh

clean:
	@rm -f videovault
	@rm -rf build
	@echo "🧹 已清理构建产物"
