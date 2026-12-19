# VideoVault

**把 macOS 相册里的视频批量导出到外置硬盘释放 iCloud 空间；之后随时导回，拍摄日期、收藏、地点、相册原样恢复。**

[English](README.md) | 中文

<p align="center">
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/Swift-5.x-orange?style=flat-square&logo=swift" alt="Swift 5"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/platform-macOS%2013%2B-blue?style=flat-square&logo=apple" alt="macOS 13+"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault/blob/main/LICENSE"><img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/github/stars/Shujun-Chen/VideoVault?style=flat-square&logo=github" alt="GitHub stars"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault/commits/main"><img src="https://img.shields.io/github/last-commit/Shujun-Chen/VideoVault?style=flat-square" alt="最后提交"></a>
</p>

## 目录

- [为什么需要 VideoVault](#为什么需要-videovault)
- [特性](#特性)
- [日期为什么不会乱](#日期为什么不会乱)
- [安装](#安装)
- [快速开始](#快速开始)
- [用法](#用法)
- [图形界面（可选）](#图形界面可选)
- [数据文件](#数据文件)
- [配置](#配置)
- [已知限制](#已知限制)
- [FAQ](#faq)
- [Roadmap](#roadmap)
- [贡献](#贡献)
- [许可](#许可)
- [致谢](#致谢)

## 为什么需要 VideoVault

占 iCloud 空间的大头通常是视频。删掉能腾空间，但时间线就没了：拍摄日期、所属相册、收藏状态都跟着丢。把 `.MOV` 拷到硬盘留住了字节，却留不住相册数据库里的记录——而且很多 iPhone 原片根本没有内嵌拍摄时间。

VideoVault 把外置硬盘当作一个**可逆的保险柜**：从相册导出到硬盘 → 从相册删除已导出视频释放 iCloud 空间 → 以后通过 PhotoKit 导回相册，拍摄日期、收藏、地点、相册都精确还原。

交付形态是一个零依赖的 Swift 命令行工具 `videovault`，外加一个可选的原生 SwiftUI 图形界面 `VideoVault.app`（只是 CLI 的外壳，所有 PhotoKit 操作仍由 CLI 完成）。

## 特性

- 📤 **导出**：把相册里的视频拷到任意目录，写入 `manifest.jsonl` 清单，并把拍摄日期同时写进文件的创建/修改时间作为第二份备份。
- 🔁 **导回**：通过 `PHAssetCreationRequest` 在相册里重建资产，把精确到秒（含时区）的 `creationDate`、收藏标记、位置和所属相册写回去。
- 🗑 **删除（purge）**：只删清单里的视频（按 `localIdentifier` 精确匹配），默认只预览，必须加 `--confirm` 才执行；删掉的先进**最近删除**。
- 🛡 **iCloud 共享图库保护**：共享图库里的视频默认跳过（那是家庭成员共用的）；只有显式加 `--include-shared` 才一起删。
- ☁️ **iCloud 按需下载**：本地没有原件的视频在导出时会自动从 iCloud 下载完整原片。
- ⏯ **可续传**：重跑同一条命令会跳过已完成的部分（导出看清单，导回看 `imported.log.jsonl`）；CLI 每处理 150 个会主动退出以释放 PhotoKit 内存，再跑一次即可接着来。
- 🔍 **校验与诊断**：`verify` 核对导回后的日期，`pending` 列出还没导出的视频，`inspect` 深度检查单个视频的资源构成，`Tools/verify-integrity.py` 按 sha256 全量核对磁盘文件。
- 🧩 **`--json` 模式**：向后兼容的附加开关。加上后 stdout 只输出一行一个的 JSON 事件，人类可读文本转到 stderr；不加时输出与原来完全一致。
- 🖥 **可选 GUI**：概览、导出、删除、导回四个页面，SwiftUI 实现，底层仍调用同一套 CLI。
- 📴 **除 iCloud 相册外不联网**：无遥测、无第三方依赖（只用系统框架 PhotoKit / SwiftUI / Foundation）。

## 日期为什么不会乱

导入时通过 PhotoKit 的 `creationDate` 把拍摄日期**直接写进相册数据库**，完全不依赖文件内嵌元数据。

双保险：

1. `manifest.jsonl` 记录每个视频的精确拍摄日期（ISO 8601，精确到秒，含时区）、收藏状态、位置、所属相册和 sha256；
2. 导出时把同一个日期写进文件的创建/修改时间——即使清单丢了，文件本身也带着正确日期。

## 安装

要求：macOS 13 及以上，Xcode Command Line Tools（`swiftc`）。

```bash
git clone https://github.com/Shujun-Chen/VideoVault.git
cd VideoVault
make install          # 编译并安装到 ~/.local/bin/videovault
```

或者只编译不安装：

```bash
make build            # 产物为 ./videovault
make test             # 不需要照片权限的 CLI 输出契约自检
```

`build.sh` 保留为 `make build` 的等价写法。

## 快速开始

```bash
# 1. 看看相册里有多少视频
videovault list

# 2. 导出（排除最近 30 天，避免把刚拍的删掉）
videovault export /Volumes/MyDrive/VideoBackup --exclude-days 30

# 3. 先预览要删什么，再确认执行
videovault purge /Volumes/MyDrive/VideoBackup
videovault purge /Volumes/MyDrive/VideoBackup --confirm

# 4. 到相册 App →「最近删除」→ 全部删除，iCloud 空间才真正释放

# 5. 以后随时导回
videovault import /Volumes/MyDrive/VideoBackup --dry-run
videovault import /Volumes/MyDrive/VideoBackup
```

purge 预览输出示例（数值为示例）：

```text
🛡 已跳过 210 个 iCloud 共享图库视频（20.47 GB），它们归家庭成员共用，不受影响
即将从相册删除 1242 个已导出视频:
  总大小: 138.82 GB
```

首次运行需要照片访问权限。如果 macOS 弹不出授权框（后台进程、某些 IDE 内置终端、自动化脚本），请在**系统自带的「终端」App** 里运行一次 `videovault list` 完成授权，再回到原环境使用；`videovault list` 会直接提示当前授权状态。

## 用法

```text
videovault <命令> <参数…> [--json]
```

`--json` 可以加在任何命令后面：此时 stdout 只输出 JSON 事件（一行一个），人类可读文本转到 stderr。

### `list`

```bash
videovault list [--album 相册名]
```

概览相册中的视频数量、总大小和年份分布；`--album` 只看指定相册。

### `export`

```bash
videovault export <输出目录> [选项]
```

| 选项 | 说明 |
|---|---|
| `--album 相册名` | 只导出指定相册 |
| `--from YYYY-MM-DD` | 只导出该日期（含）之后拍摄的 |
| `--to YYYY-MM-DD` | 只导出该日期（含）之前拍摄的 |
| `--favorites` | 只导出收藏 |
| `--limit N` | 只导出前 N 个 |
| `--exclude-days N` | 排除最近 N 天内拍摄的（如 30 = 把最近一个月留在相册里） |
| `--version current\|original` | `current`（默认）：导出编辑后的当前版本，缺失时回退原片；`original`：始终导出未编辑的原片 |
| `--no-dedup` | 忽略已有清单记录，强制重新导出 |

### `import`

```bash
videovault import <目录> [选项]
```

| 选项 | 说明 |
|---|---|
| `--album 相册名` | 覆盖清单中的相册，导入到指定相册 |
| `--dry-run` | 预览，不实际导入 |
| `--limit N` | 只导入前 N 个 |

已导入过的文件（记录在 `imported.log.jsonl`）会自动跳过，可重复执行续传。

### `purge`

```bash
videovault purge <目录> [--confirm] [--limit N] [--include-shared]
```

把清单里已导出的视频从相册删除（释放 iCloud 空间用）。默认仅预览，加 `--confirm` 执行。共享图库默认跳过，加 `--include-shared` 才会连共享图库一起删。删除后可在相册「最近删除」中恢复。

### 其他命令

| 命令 | 说明 |
|---|---|
| `videovault pending <目录> [--exclude-days N]` | 列出还没导出的视频及其资源状态 |
| `videovault verify <目录>` | 核对已导回视频在相册中的日期是否与清单一致 |
| `videovault inspect <目录> <文件名…>` | 深度检查单个视频的资源构成（排查导出失败） |
| `videovault delete <目录> [--confirm]` | 删除通过本工具导入的视频（清理测试或重复导入） |
| `python3 -I Tools/verify-integrity.py <目录>` | 磁盘文件与 `manifest.jsonl` 的全量 sha256 校验（退出码 0 = 全部一致） |

## 图形界面（可选）

```bash
make gui          # 编译并打包到 build/VideoVault.app
make gui-run      # 打包并打开
```

| 界面 | 实际调用 | 说明 |
|---|---|---|
| 概览 | `videovault list --json` | 数量、大小、年份分布、拍摄范围 |
| 导出 | `videovault export <目录> --json` | 流式进度；自动循环续跑直到待导出为 0 |
| 删除 | `videovault purge <目录> --json` → 确认后 `--confirm` | 先只读预览，再二次确认；共享图库默认跳过 |
| 导回 | `videovault import <目录> --json` + `verify` | 流式进度、可中断续传，完成后自动核对日期 |

几点说明：

- `--json` 是向后兼容的附加开关：不加时输出与以前逐字一致；加上后 stdout 只有 JSON 事件。
- CLI 每处理 150 个会主动退出以释放 PhotoKit 内存；GUI 把它当作「本批完成」并立刻续跑，进度跨批次累积。
- 任务运行中关闭窗口不会静默杀进程；退出 App 时会提示，确认后才中断。
- 编译 GUI 需要 Xcode 工具链（SwiftUI 的 `@State` 等宏依赖 Xcode 的宏插件，只有 Command Line Tools 编不了 GUI 源码）。GUI 的 `Info.plist` 声明了 `NSPhotoLibraryUsageDescription`，作为 CLI 的父进程会把 TCC 授权传给 CLI。

## 数据文件

导出目录里会有两个账本文件，**请勿删除**：

| 文件 | 作用 |
|---|---|
| `manifest.jsonl` | 每个视频一行 JSON：uuid（`localIdentifier`）、filename、exportedFile、creationDate、modificationDate、duration、favorite、经纬度/海拔、version、fileSize、sha256、albums |
| `imported.log.jsonl` | 已导回相册的记录，防止重复导入 |

## 配置

没有配置文件，也没有环境变量，行为完全由命令行参数控制。导出目录可以是任何挂载的卷，只要有足够空间。

## 已知限制

- **编辑过的视频**：默认导出编辑后的版本；若该版本在 iCloud 上缺失，会自动回退到原片（清单 `version` 字段标注 `original` / `edited`）。
- **「隐藏」状态**不恢复（已记录在清单中，可手动处理）。
- **共享图库识别**依赖 PhotoKit 属性 `participatesInLibraryScope`；公开的 `sourceType` 对共享图库和普通资产都返回 `1`。若未来 macOS 上该属性不可用，程序会保守地当作*不是*共享图库——升级系统后建议先跑一次 `purge` 预览确认数字。
- **共享相簿与共享图库是两回事**：共享相簿（`sourceType == 2`）是别人分享给你的独立相簿；iCloud 共享图库则把资产混在主图库里。
- **purge 是两步**：删除只把视频移进「最近删除」，要真正释放 iCloud 空间还得手动清空「最近删除」。
- GUI 无法仅靠 Command Line Tools 编译（见上）。

## FAQ

**VideoVault 会把视频上传到别处吗？** 不会。它只通过系统框架和 PhotoKit / iCloud Photos 打交道，没有服务器、没有遥测、没有第三方包。
**清单丢了怎么办？** 导出的文件本身还带着拍摄日期（写在文件创建/修改时间里）；但收藏、位置、相册和 sha256 校验仍依赖清单，请妥善保留。
**purge 安全吗？** 它严格按清单里的 `localIdentifier` 匹配、不碰清单之外的任何资产，默认只预览、必须 `--confirm`，共享图库默认跳过，删掉的东西 30 天内还能从「最近删除」找回。
**导出或导回中断了能重跑吗？** 能。两者都可续传：导出查清单，导回查 `imported.log.jsonl`。
**为什么我的视频没被导出？** 跑 `videovault pending <目录>` 看还剩什么及其资源状态，或用 `videovault inspect <目录> <文件名>` 看细节。

## Roadmap

以下只是想法，不是承诺：

- [ ] GUI 里可选的日期范围 / 相册筛选
- [ ] 在 PhotoKit 允许的范围内恢复相册「隐藏」标记
- [ ] GUI 重启后仍可续传的导回进度
- [ ] 对仅存于 iCloud 的资产输出更详细的诊断信息

## 贡献

欢迎提 Issue 和 PR。请保持改动可验证：提交前跑 `make build && make test`，保持 CLI 文本输出向后兼容，不要把个人媒体、清单或日志提交进仓库。提交即表示你的改动按 MIT 许可授权。

## 许可

[MIT](LICENSE) © 2026 heyMerlin

## 致谢

- Apple [PhotoKit](https://developer.apple.com/documentation/photokit) 与 [SwiftUI](https://developer.apple.com/documentation/swiftui)：系统框架让「保日期往返」成为可能。
- 「导出到硬盘、释放云端、日后还原」的工作流思路；VideoVault 是独立实现。
