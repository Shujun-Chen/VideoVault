.PHONY: build install clean check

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

clean:
	@rm -f videovault
	@echo "🧹 已清理构建产物"
