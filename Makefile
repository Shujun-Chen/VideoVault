# VideoVault — Rust CLI core + Go PhotoKit bridge / web GUI server + TypeScript frontend
PREFIX ?= $(HOME)/.local
CARGO  ?= cargo
BUN    ?= bun
GO     ?= go

.PHONY: build core web server install test typecheck gui gui-run clean

build: core web server
	@echo "✅ 构建完成: rust/target/release/videovault, build/videovault-server"

core:
	cd rust && $(CARGO) build --release

web:
	cd server && $(BUN) run build

server: web
	cd server && $(GO) build -o ../build/videovault-server .

install: build
	mkdir -p $(PREFIX)/bin
	cp rust/target/release/videovault $(PREFIX)/bin/videovault
	cp build/videovault-server $(PREFIX)/bin/videovault-server
	@echo "✅ 已安装到 $(PREFIX)/bin/videovault 与 $(PREFIX)/bin/videovault-server"

# 不需要照片权限：Rust 集成测试用 mock 桥接覆盖 CLI 契约与全部命令
test: core
	cd rust && $(CARGO) test

typecheck:
	cd server && ./node_modules/.bin/tsc --noEmit

gui: build

gui-run: gui
	./build/videovault-server serve -open

clean:
	cd rust && $(CARGO) clean
	rm -rf build server/node_modules
