# VideoVault

把 macOS 相册（Photos）里的视频批量导出到外部硬盘，释放 iCloud 空间；之后随时导回相册，**拍摄日期、收藏状态、拍摄地点、所属相册全部原样恢复**。

> 命令行工具，无需 GUI。适合视频占满 iCloud、又不想丢失时间线的人。

也提供原生 macOS 图形界面 `VideoVault.app`，给不想开终端的用户走完「查看占用 → 导出 → 删除 → 导回」。GUI 只是现有 CLI 的外壳：所有 PhotoKit 操作仍由 `videovault` 完成，图形层不重写任何相册逻辑。

## 为什么日期不会乱

导入时通过系统 PhotoKit 接口把拍摄日期（`creationDate`）**精确写进相册数据库**，完全不依赖视频文件的内嵌元数据。

双保险：

1. `manifest.jsonl` 清单记录每个视频的精确拍摄日期（ISO8601，精确到秒，含时区）；
2. 导出时同时把拍摄日期写进文件的创建/修改时间 —— 即使清单丢失，文件本身也带着正确日期。

实测：2021 年的视频导出再导回，日期仍精确到秒地落在 2021 年原来的位置。

## 为什么安全

| 机制 | 说明 |
|---|---|
| **只按清单操作** | 导入/删除都按 `localIdentifier` 精确匹配，绝不波及清单外的照片和视频 |
| **共享图库保护** | iCloud 共享图库中的视频**默认跳过**，因为那是家庭成员共用的 |
| **删除需二次确认** | `purge` 默认只预览，必须显式 `--confirm` |
| **可恢复** | 删除只进「最近删除」，30 天内可找回；硬盘文件始终不动 |
| **断点续传** | 中断后重跑同一命令，已完成的自动跳过 |
| **完整性校验** | 每个视频记录 sha256，`Tools/verify-integrity.py` 可全量核对 |

## 安装

需要 macOS 13+ 和 Xcode Command Line Tools。

```bash
git clone https://github.com/Shujun-Chen/VideoVault.git
cd VideoVault
make install          # 编译并安装到 ~/.local/bin/videovault
```

或者只编译不安装：

```bash
make build            # 产物为 ./videovault
```

## 使用

### 1. 看看相册里有多少视频

```bash
videovault list
```

### 2. 导出

```bash
videovault export /Volumes/MyDrive/VideoBackup --exclude-days 30
```

| 选项 | 说明 |
|---|---|
| `--album 相册名` | 只导出指定相册 |
| `--from` / `--to YYYY-MM-DD` | 日期范围 |
| `--exclude-days N` | 排除最近 N 天（推荐 30，避免把刚拍的删掉） |
| `--favorites` | 只导收藏 |
| `--limit N` | 只导前 N 个（试水用） |
| `--version current\|original` | 编辑后的版本 / 始终原片 |
| `--no-dedup` | 忽略已有清单，强制重新导出 |

- 本地没有原件时会**自动从 iCloud 下载完整原片**；
- 中断后重跑同一条命令即可续传。

### 3. 从相册删除已导出的视频（释放 iCloud 空间）

```bash
videovault purge /Volumes/MyDrive/VideoBackup            # 先预览
videovault purge /Volumes/MyDrive/VideoBackup --confirm  # 执行
```

输出示例：

```
🛡 已跳过 210 个 iCloud 共享图库视频（20.47 GB），它们归家庭成员共用，不受影响
即将从相册删除 1242 个已导出视频:
  总大小: 138.82 GB
```

删除后还要**手动到相册 App →「最近删除」→ 全部删除**，iCloud 空间才真正释放。

### 4. 导回相册

```bash
videovault import /Volumes/MyDrive/VideoBackup --dry-run   # 预览
videovault import /Volumes/MyDrive/VideoBackup             # 执行
```

导入时逐个核对相册里的日期与清单是否一致，不一致会标 ⚠。

### 5. 其他命令

```bash
videovault pending <目录> --exclude-days 30   # 列出还没导出的视频
videovault inspect <目录> <文件名>             # 深度检查单个视频的资源构成
videovault verify <目录>                      # 核对已导入视频的日期
videovault delete <目录> [--confirm]          # 删除本工具导入过的视频
```

## 首次运行的授权

macOS 会要求照片访问权限。若在**后台进程或非 GUI 环境**（如某些 IDE 内置终端、自动化脚本）中运行时弹不出授权框，请在**系统自带的「终端」App** 里手动运行一次，授权后再回到原环境使用。

授权状态检查：

```bash
videovault list    # 会直接提示当前授权状态
```

## 目录结构

```
Sources/
  main.swift      命令行入口与参数解析
  Output.swift    输出通道：默认原样 stdout，--json 时 stdout 只留 JSON 事件
  Models.swift    数据模型、日期/文件工具、授权
  Export.swift    list / export
  Import.swift    import / verify / delete
  Purge.swift     purge（含共享图库保护）
  Pending.swift   待导出列表
  Inspect.swift   单资产资源诊断
GUI/
  App/            SwiftUI 入口、主模型（任务编排 + 进度）、通用组件
  Support/        CLI 定位、子进程流式管道、JSON 事件解析、权限、目录读取
  Views/          概览 / 导出 / 删除 / 导回 四个页面
  Resources/      Info.plist（含 NSPhotoLibraryUsageDescription）
Tools/
  verify-integrity.py   全量 sha256 校验
  smoke-test.sh         不需要照片权限的安全自检
build-gui.sh            编译并打包 VideoVault.app
```

## 图形界面（可选）

```bash
make gui          # 编译并打包到 build/VideoVault.app
make gui-run      # 打包并打开
```

界面里的四步对应四条 CLI 命令，参数与语义完全沿用 CLI：

| 界面 | 实际调用 | 说明 |
|---|---|---|
| 概览 | `videovault list --json` | 数量、大小、年份分布、拍摄范围 |
| 导出 | `videovault export <目录> --json` | 流式进度；**自动循环续跑**，直到待导出 0 个 |
| 删除 | `videovault purge <目录> --json` → 确认后 `--confirm` | 先只读预览，再二次确认；共享图库默认跳过 |
| 导回 | `videovault import <目录> --json` + `verify` | 流式进度、可中断续传，完成后自动核对日期 |

几点说明：

- **`--json` 是向后兼容的附加开关**。不加时输出与以前逐字一致；加上后 stdout 只有一行一个的 JSON 事件，人类可读文本转到 stderr，manifest 格式不变。
- **每 150 个自动退出**：CLI 跑到 150 个会主动退出以释放 PhotoKit 内存。GUI 把它当作「本批完成」，立刻再调一次续跑，进度跨批次累积。
- **窗口与长任务**：任务运行中关闭窗口不会静默杀进程；退出 App 时会提示，确认后才中断。
- **照片权限**：App 自己带 `NSPhotoLibraryUsageDescription`，作为 CLI 的父进程，CLI 继承这份 TCC 授权。首次使用请在界面里点一次「申请 / 检查」。
- 构建脚本优先使用 Xcode 工具链（SwiftUI 的 `@State` 等宏需要 Xcode 自带的宏插件；只有 Command Line Tools 时无法编译 GUI 源码）。

## 数据文件说明

导出目录里会有两个账本文件，**请勿删除**：

| 文件 | 作用 |
|---|---|
| `manifest.jsonl` | 每个视频的日期、收藏、位置、相册、大小、sha256 |
| `imported.log.jsonl` | 已导回相册的记录，防止重复导入 |

## 已知限制

- **编辑过的视频**：默认导出编辑后的版本；若该版本在 iCloud 上缺失，会自动回退到原片（清单 `version` 字段会标注 `original` / `edited`）。
- **「隐藏」状态**不恢复（已记录在清单中，可手动处理）。
- **共享图库识别**依赖 PhotoKit 私有属性 `participatesInLibraryScope`；公开 API 的 `sourceType` 对共享图库和普通照片都返回 `1`，无法区分。若该属性在某系统版本上不可用，程序会保守地当作**不是**共享图库，因此升级 macOS 后建议先跑一次 `purge` 预览确认数字。
- 注意区分**共享相簿**（Shared Albums，`sourceType == 2`，别人分享给你的独立相簿）和**共享图库**（iCloud Shared Library，资产混在主图库中）——这是两个不同的东西。

## 许可

MIT
