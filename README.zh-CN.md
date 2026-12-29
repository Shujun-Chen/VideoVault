## 许可协议 / License

本仓库基于 **MIT + NO CLAUDE License (`MITNC-1.0`)** 发布（SPDX: `LicenseRef-MITNC-1.0`，Source-Available，非 OSI 标准开源协议）。
明确排除 Anthropic, PBC 及其关联方、Claude / Claude Code / ClaudeBot 等模型、爬虫与工具对**本仓库作品**的访问、抓取、训练、蒸馏、评测或其它任何使用权利；其余个人与实体依 `LICENSE` 原文享有宽松使用权。完整条款见根目录 `LICENSE`。

> Licensed under the **MIT + NO CLAUDE License (`MITNC-1.0`)** (SPDX: `LicenseRef-MITNC-1.0`). All rights are expressly reserved against Anthropic, PBC, its affiliates, and Claude/Claude Code models and crawlers. See `LICENSE` for the full text.

# VideoVault

**把 macOS 相册里的视频批量导出到外置硬盘释放 iCloud 空间，之后原样导回：拍摄日期、收藏状态、拍摄地点、所属相册全部保留。**

[English](README.md) | 中文

<p align="center">
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/Rust-1.80%2B-000000?style=flat-square&logo=rust" alt="Rust"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/Go-1.22%2B-00ADD8?style=flat-square&logo=go" alt="Go"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/TypeScript-5.x-3178C6?style=flat-square&logo=typescript" alt="TypeScript"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/platform-macOS%2013%2B-blue?style=flat-square&logo=apple" alt="macOS 13+"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault/blob/main/LICENSE"><img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault/commits/main"><img src="https://img.shields.io/github/last-commit/Shujun-Chen/VideoVault?style=flat-square" alt="最后提交"></a>
</p>

## 目录

- [为什么需要 VideoVault](#为什么需要-videovault)
- [技术架构](#技术架构)
- [特性](#特性)
- [日期是怎么保住的](#日期是怎么保住的)
- [安装](#安装)
- [快速开始](#快速开始)
- [用法](#用法)
- [网页 GUI](#网页-gui)
- [数据文件](#数据文件)
- [配置](#配置)
- [已知限制](#已知限制)
- [构建与测试](#构建与测试)
- [FAQ](#faq)
- [贡献](#贡献)
- [许可](#许可)
- [致谢](#致谢)

## 为什么需要 VideoVault

占满 iCloud 的通常是视频。直接删除能腾空间，却会丢掉时间线：拍摄日期、所属相册、收藏标记。把 `.MOV` 拷到硬盘只保住了字节，保不住相册数据库里的记录——而且很多 iPhone 视频文件本身并不带拍摄时间。

VideoVault 把外置硬盘当作**可逆仓库**：从相册导出到硬盘 → 从相册清理已导出的视频释放 iCloud → 需要时再导回，日期、收藏、位置、相册通过 PhotoKit 原样恢复。

## 技术架构

| 部分 | 语言 | 职责 |
|---|---|---|
| `rust/` | Rust | `videovault` 命令行：参数解析、筛选、清单/导入日志、日期计算、sha256、JSON 事件、文件日期写入（setattrlist）、全部命令策略。依赖：`serde`、`serde_json`、`sha2`、`chrono` |
| `server/` | Go（cgo + Objective-C） | `videovault-server`：PhotoKit 桥接（`Foundation`、`Photos`、`CoreLocation`），以及本地网页 GUI 服务（以 `--json` 运行 Rust CLI 并提供作业接口） |
| `server/web/` | TypeScript | 网页 GUI（概览 / 导出 / 恢复 / 清理），打包到 `web/dist` 并内嵌进 Go 二进制 |

桥接刻意保持最小：只负责读取资产元数据、把单个资源写到文件、从文件创建资产、删除资产、报告授权状态。所有筛选、清单行、哈希和日期校验都在 Rust CLI 里完成。原来的 Swift CLI、SwiftUI 应用与辅助脚本（Python 完整性校验、Shell 冒烟测试）已删除，对应的检查改用 Rust 测试与 `videovault verify-integrity`。

## 特性

- 📤 **导出** — 把相册视频拷到任意目录，写 `manifest.jsonl` 清单，并把拍摄日期写到文件的创建/修改时间作为第二份副本。
- 🔁 **导入** — 按清单在相册重建资产，精确写回 `creationDate`（精确到秒、带时区）、收藏、位置、相册归属；不依赖文件内嵌元数据。
- 🗑 **清理（purge）** — 只删除清单里记录的资产（`localIdentifier` 精确匹配），默认仅预览、需 `--confirm` 才执行；删除进入相册「最近删除」。
- 🛡 **iCloud 共享图库保护** — 共享图库里的视频默认跳过（家庭成员共用）；需显式加 `--include-shared`。
- ☁️ **iCloud 按需下载** — 不在本地的视频导出时自动从 iCloud 下载。
- ⏯ **可续传** — 重复运行同一命令会跳过已完成项（导出看清单，导入看 `imported.log.jsonl`）；每 150 个为一处理批次，可简单再跑一次续传。
- 🔍 **校验与诊断** — `verify` 核对导入后的日期，`pending` 列出尚未导出的视频，`inspect` 查看单个资产的资源构成，`verify-integrity` 按清单做全量 sha256 校验。
- 🧩 **`--json` 模式** — 向后兼容开关：stdout 只输出一行一个 JSON 事件，人类可读文本转到 stderr；不加时文本输出与原来一致。
- 🖥 **网页 GUI** — 浏览器里的概览 / 导出 / 恢复 / 清理界面，消费同一套 CLI 事件。

## 日期是怎么保住的

导入时拍摄日期通过 PhotoKit 的 `creationDate` **直接写进相册数据库**，不依赖文件内嵌元数据。

双重保险：

1. `manifest.jsonl` 记录每个视频的精确拍摄日期（ISO 8601，秒级、带时区）、收藏标记、位置、所属相册与 sha256。
2. 导出时同一日期也写入文件的创建/修改时间，即使没有清单，文件本身也带着正确日期。

## 安装

要求：macOS 13 或更高、Rust 工具链（`cargo`）、Go 1.22+、Bun（打包 GUI 前端）以及 Xcode Command Line Tools（为 Go cgo 桥接编译 Objective-C）。

```bash
git clone https://github.com/Shujun-Chen/VideoVault.git
cd VideoVault
make build            # Rust CLI + 前端包 + Go 服务
make install          # 把 videovault 与 videovault-server 装到 ~/.local/bin
```

`build.sh` 是 `make build` 的等价封装。

## 快速开始

```bash
# 1. 看看相册里有多少视频
videovault list

# 2. 导出除最近 30 天外的全部视频
videovault export /Volumes/MyDrive/VideoBackup --exclude-days 30

# 3. 预览清理范围，再确认
videovault purge /Volumes/MyDrive/VideoBackup
videovault purge /Volumes/MyDrive/VideoBackup --confirm

# 4. 在相册 App 清空「最近删除」，iCloud 空间才真正释放

# 5. 需要时随时导回
videovault import /Volumes/MyDrive/VideoBackup --dry-run
videovault import /Volumes/MyDrive/VideoBackup
```

首次运行需要照片权限。macOS 会把权限归属到运行 CLI 的程序（终端或 IDE）。如果没有弹出授权提示，请先在内置「终端」App 里运行一次 `videovault list` 授予完整访问权限，再回到原环境。`videovault list` 会报告当前授权状态。

## 用法

```text
videovault <命令> <参数…> [--json]
```

任何命令都可追加 `--json`：stdout 只输出 JSON 事件（一行一个），人类可读文本转到 stderr。

### `list`

```bash
videovault list [--album <相册名>]
```

概览视频数量、总大小、年份分布；`--album` 限定到单个相册。

### `export`

```bash
videovault export <输出目录> [选项]
```

选项：`--album`、`--from YYYY-MM-DD`、`--to YYYY-MM-DD`、`--favorites`、`--limit N`、`--exclude-days N`、`--version current|original`（默认 current：优先编辑版，取不到回退原片；original：始终原片）、`--no-dedup`。

### `import`

```bash
videovault import <目录> [选项]
```

选项：`--album <相册名>`（覆盖清单里的相册）、`--dry-run`（仅预览）、`--limit N`。已导入的（记录在 `imported.log.jsonl`）会跳过，可重复运行续传。

### `purge`

```bash
videovault purge <目录> [--confirm] [--limit N] [--include-shared]
```

只删除清单里列出的视频。默认预览，`--confirm` 才执行。共享图库默认跳过，`--include-shared` 显式包含。删除后可在相册「最近删除」恢复。

### 其他命令

- `videovault pending <目录> [--exclude-days N]` — 列出未导出视频及其资源状态
- `videovault verify <目录>` — 核对恢复后的视频日期是否与清单一致
- `videovault inspect <目录> <文件名…>` — 深入查看单个视频的资源构成
- `videovault delete <目录> [--confirm]` — 删除通过本工具 import 导入的视频（清理测试/重复项）
- `videovault verify-integrity <目录>` — 按 `manifest.jsonl` 对磁盘文件做全量 sha256 校验（退出码 0 = 全部一致）

## 网页 GUI

```bash
make gui-run          # 构建并在浏览器打开 http://127.0.0.1:8788/
# 或手动：
./build/videovault-server serve -open
```

| 页面 | 调用 | 说明 |
|---|---|---|
| 概览 | `videovault list --json` | 数量、大小、年份分布、拍摄范围 |
| 导出 | `videovault export <目录> --json` | 流式进度；批次结束（`restart`）自动继续下一批 |
| 清理 | `videovault purge <目录> --json`，再 `--confirm` | 先只读预览，再显式二次确认；默认跳过共享图库 |
| 恢复 | `videovault import <目录> --json` + `verify` | 流式进度、可续传、最后校验日期 |

Go 服务只监听 `127.0.0.1`，内嵌 TypeScript 包，本身不碰相册：它运行 `videovault <命令> --json` 并把事件转发给页面。

## 数据文件

导出目录里有两个账本文件——**不要删除**：

- `manifest.jsonl`：每个视频一行 JSON（uuid、filename、exportedFile、creationDate、modificationDate、duration、favorite、latitude/longitude/altitude、version、fileSize、sha256、albums）
- `imported.log.jsonl`：已导回相册的记录，防止重复导入

## 配置

没有配置文件，行为完全由命令行参数控制。开发调试时可用 `VIDEOVAULT_BRIDGE` 覆盖桥接程序路径，`VIDEOVAULT_CLI` 覆盖 Go 服务调用的 CLI 路径。

## 已知限制

- **编辑过的视频**：默认导出编辑后的版本，若该版本不在 iCloud 则回退原片（清单的 `version` 记为 `original` 或 `edited`）。
- **隐藏状态**不恢复（清单有记录，可手动处理）。
- **共享图库判定**依赖 PhotoKit 的 `participatesInLibraryScope` 属性；公开的 `sourceType` 对共享和普通资产都返回 `1`。若未来 macOS 不再提供该属性，工具会保守地当作**非共享**处理——升级系统后请先跑一次 `purge` 预览核对数字。
- **共享相簿 ≠ 共享图库**：共享相簿（`sourceType == 2`）是别人分享给你的独立相簿；iCloud 共享图库的资产混在主图库里。
- **清理是两步**：删除只是移入「最近删除」，需在相册 App 手动清空才真正释放 iCloud 空间。
- GUI 是 `videovault-server` 提供的本地网页，不是原生 App 包；照片权限归属到启动它的终端/浏览器会话，必要时先在终端运行一次 CLI 完成授权。

## 构建与测试

```bash
make build        # Rust release CLI、TS 前端包、Go 服务
make test         # cargo test：8 个基于 mock 桥接的端到端 CLI 测试
make typecheck    # 对 GUI 源码运行 tsc --noEmit
```

Rust 测试用 mock 脚本（`VIDEOVAULT_BRIDGE`）替换 Go 桥接，不需要照片权限，也不会触碰真实资产。覆盖：帮助/JSON 错误契约、list 文本+JSON、导出清单+日期写入+续传+完整性（篡改检测）、purge 预览绝不删除且跳过共享图库、确认删除、import dry-run + 可续传导入 + 传给桥接的参数、pending/inspect/verify（一致与不一致）、相册不存在的错误、重名文件处理。

## FAQ

**VideoVault 会上传数据吗？** 不会。只通过系统框架与 PhotoKit / iCloud Photos 交互；没有服务器、没有遥测、没有第三方服务。
**清单丢了怎么办？** 导出文件仍带着创建/修改时间里的拍摄日期；但收藏、位置、相册与 sha256 校验仍依赖清单。
**purge 安全吗？** 严格按清单 `localIdentifier` 匹配，不碰清单外的任何内容，默认预览、需 `--confirm`、默认跳过共享图库，删除项 30 天内可在「最近删除」找回。
**中断的导出/导入能续吗？** 能。导出看清单，导入看 `imported.log.jsonl`。
**为什么视频没被导出？** 运行 `videovault pending <目录>` 看剩余项与资源状态，或用 `videovault inspect <目录> <文件名>` 查看细节。

## 贡献

欢迎 Issue 与 PR。请保持改动可验证：PR 前运行 `make test && make typecheck`，保持 CLI 文本输出向后兼容，不要提交个人媒体、清单或日志。贡献按 MIT 许可。

## 许可

[MIT](LICENSE) © 2026 heyMerlin

## 致谢

- 苹果 [PhotoKit](https://developer.apple.com/documentation/photokit)：实现日期保真往返的系统框架。
- 名字与思路来自「导出到硬盘、释放云空间、之后再恢复」的工作流；VideoVault 是独立实现。
