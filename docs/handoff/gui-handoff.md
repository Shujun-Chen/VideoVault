# 交接文档：VideoVault GUI

更新时间：2026-12-01　分支：`main`　最后提交：`9ff657f`

## 目标

为 VideoVault（macOS 相册视频导出/导回 CLI）做一个图形界面，让非命令行用户也能完成：查看占用 → 导出到移动硬盘 → 删除已导出视频释放 iCloud → 以后导回相册。

**验收标准**
1. 能完成「导出 → 删除 → 导回」完整闭环，不需要用户打开终端
2. 导出/导回过程中有进度反馈，可中断、可续传
3. 删除前必须明确展示「将删除多少个、多少 GB、跳过多少个共享图库视频」，并要求二次确认
4. 导回后能在界面上核对日期是否与清单一致

## 核心决定（不要推翻）

| 决定 | 理由 |
|---|---|
| **GUI 调用现有 CLI 作为后端**（推荐） | 日期保真、共享图库识别、断点续传等逻辑已实测通过（1457 个视频、171 GB 全量验证）。重写一遍 PhotoKit 逻辑极易引入日期丢失的 bug |
| **日期写入相册用 `PHAssetCreationRequest.creationDate`** | 这是唯一可靠方式，**不依赖视频文件的内嵌元数据**（原片经常没有内嵌日期，或时区错误） |
| **删除按 `manifest.jsonl` 的 `localIdentifier` 精确匹配** | 保证绝不误删清单外的照片/视频 |
| **共享图库默认跳过** | 那是家庭成员共用的，删了会影响别人 |

## 必须保持的约束

- **不要改动 `manifest.jsonl` 的字段含义**。已有用户的硬盘上存着这个格式的清单，破坏兼容性等于让他们的日期丢失。
- **不要在导出时改写视频文件内容**（如重封装、重新编码）。只允许写文件系统时间属性。
- **`purge` 的共享图库保护不能被绕过成默认行为**。
- **不要删除 `imported.log.jsonl`**，否则全量导回时会重复导入。

## 已排除的方案

- **用 ffmpeg/ExifTool 改写视频内嵌元数据来保日期** —— 不可靠。相册显示的是数据库里的 `creationDate`，不是文件元数据；很多 iPhone 原片根本没有内嵌 creation time，或写成 UTC 导致时区错位。
- **用 AppleScript 操作相册 App 界面** —— 不稳定，且无法批量。
- **读 `Photos.sqlite` 数据库直接改** —— 破坏签名/一致性，会被系统判为损坏图库。
- **用公有 API `PHAsset.sourceType` 识别共享图库** —— 行不通。实测共享图库资产和普通资产都返回 `1`（UserLibrary）。必须用私有属性 `participatesInLibraryScope`。

## 当前状态

**已完成并验证**（实测数据：1457 个视频 / 171 GB / 全量 sha256 通过 / 导回 5 个日期秒级精确还原）

| 命令 | 作用 | 状态 |
|---|---|---|
| `list` | 概览视频数量、大小、年份分布 | ✅ |
| `export <dir>` | 导出 + 写清单，支持 iCloud 按需下载、断点续传 | ✅ |
| `import <dir>` | 按清单导回，日期/收藏/位置/相册还原 | ✅ |
| `verify <dir>` | 核对已导回视频的日期 | ✅ |
| `purge <dir>` | 从相册删除已导出视频，**默认跳过共享图库** | ✅ |
| `pending <dir>` | 列出还没导出的视频 | ✅ |
| `inspect <dir> <名>` | 单个视频的资源构成诊断 | ✅ |
| `delete <dir>` | 删除本工具导入过的视频 | ✅ |

代码规模：7 个 Swift 文件共 1129 行，无第三方依赖。

## CLI 契约（GUI 需要依赖的部分）

### 调用方式

```bash
videovault <command> <args...> [flags...]
```

二进制位置：`~/.local/bin/videovault`（`make install` 后），或仓库内 `./videovault`。

### 退出码

- `0` — 成功（包括「全部已导入，无需操作」这类空操作）
- `1` — 出错（参数错误、无权限、找不到清单）

⚠️ 注意：**部分失败仍返回 0**。例如 `export` 里个别视频失败，会打印「失败 N 个」但退出码是 0。GUI 必须解析输出文本，不能只看退出码。

### 输出格式

全部是**人类可读的中文文本**，无 JSON。关键行格式：

```
# 导出进度（逐行）
[3/1457] IMG_1234.MOV  2024-03-15 10:22:11  … 完成（45.2 MB）
[4/1457] IMG_1235.MOV  2024-03-15 10:25:03  … 失败: xxx

# 导出汇总
导出完成: 成功 1453 个，失败 4 个，共 170.97 GB，耗时 3600 秒

# 删除预览/执行
🛡 已跳过 210 个 iCloud 共享图库视频（20.47 GB），它们归家庭成员共用，不受影响
即将从相册删除 1242 个已导出视频:
  总大小: 138.82 GB
  拍摄时间范围: 2023-07-13 22:16 ～ 2026-10-31 09:28

# 导回进度
[1/1457] 2775.mp4  ✓ 日期已恢复: 2021-12-08 16:51:26

# 导回汇总
导入完成: 成功 5 个，日期异常 0 个，失败 0 个，耗时 12 秒
```

stdout 已设 `setbuf(stdout, nil)` 不缓冲，可以直接逐行流式读取做进度条。

**⚠ 已知问题（GUI 需要处理）**：`[n/total] ...` 这类行用了 `terminator: ""` 后接进度补充，所以**一个逻辑行可能分多次 write 到达**，且 `purge` 的进度用 `\r` 回车覆盖。GUI 按 `\n` 切分时会遇到不完整的行，建议用 `\r` 和 `\n` 都作为分隔符处理，或用 `readabilityHandler` 累积缓冲。

### 推荐改进（做 GUI 时顺手加）

给 CLI 加一个 `--json` 开关，让每条进度输出一行 JSON：

```json
{"event":"item","index":3,"total":1457,"file":"IMG_1234.MOV","date":"2024-03-15T10:22:11Z","status":"ok","size":47392256}
{"event":"summary","ok":1453,"failed":4,"bytes":183560000000,"seconds":3600}
```

这比正则解析中文文本稳得多，工作量约 50 行。

## 下一步

1. **先决定 GUI 形态**：SwiftUI 原生 App（推荐，能拿到自己的 TCC 照片权限）还是 Electron/Tauri 壳？
2. **加 `--json` 输出**（见上），再让 GUI 只解析 JSON
3. **实现主流程四步**：概览 → 导出（带进度条）→ 删除（带二次确认）→ 导回（带日期核对结果）
4. 处理长任务的**后台运行与窗口关闭**：导出 171 GB 可能跑几小时，进程被杀会丢进度（有断点续传兜底，但体验差）

## 需要注意的坑

### 1. 照片权限（最容易卡住的地方）

CLI 由终端启动时，TCC 授权是记在**终端 App** 名下的。如果 GUI 直接 `Process` 起 CLI，权限会继承 GUI 自己的 TCC 条目。

- **SwiftUI 原生 App**：需要在 `Info.plist` 加 `NSPhotoLibraryUsageDescription`，首次运行会正常弹授权框（比 CLI 的处境好）
- **如果 GUI 只做壳、所有 PhotoKit 操作都在 CLI 里**：CLI 继承壳进程的权限，同样需要壳有照片权限

建议：让 GUI 自己拥有 `NSPhotoLibraryUsageDescription`，并把它作为 CLI 的父进程启动。

### 2. 内存暴涨

Swift CLI 没有 runloop，PhotoKit 临时对象会累积，跑到几百个时进程涨到 3 GB+ 会被系统静默 kill（**没有崩溃报告**）。

现有缓解：每个资产包 `autoreleasepool`、每个资产 `Thread.sleep(1)`、**每 150 个主动退出进程**让调度器重启。

`export` 跑满 150 个会自己退出（打印「本批 150 个完成，进程自动重启以释放内存」）。GUI 如果只调一次 CLI，会以为跑完了。**必须循环调用直到「本次待导出 0 个」**。

### 3. iCloud 下载

相册里 iCloud-only 的视频只有小预览文件，真实内容要联网拉。CLI 已设 `isNetworkAccessAllowed = true`。

- 单个视频下载可能几十秒到几分钟，进度回调在 PhotoKit 的后台线程
- **绝对不要在 `progressHandler` 里做 I/O 或打印** —— 曾经因为这个导致最后 28 个视频一律失败（排查了很久）

### 4. 编辑过的视频

`hasAdjustments = 1` 的视频有原片（`type=2`）和编辑渲染版（`type=6` FullSizeRender.mov）。iCloud 上编辑版经常缺失，导致 0% 秒失败。CLI 已实现候选资源逐个回退（编辑版失败自动退回原片），清单里 `version` 字段会标 `original` / `edited`。

### 5. 网络环境

如果用户开着 Clash / Tailscale 等 TUN 模式代理，Apple 内容 CDN 的 DNS 可能被劫持，导致下载全部失败（报 `PHPhotosErrorDomain error -1`）。不是程序问题。

### 6. ExFAT 外置盘

- 会有大量 `._*` AppleDouble 文件，是正常的元数据，不占实际空间，**不要当垃圾清理**
- Finder 显示的「项目数」会包含 `manifest.jsonl` 和 `imported.log.jsonl` 两个账本文件，所以会比视频数多 2
- 写速约 62 MB/s（USB 机械盘），171 GB 全量校验要 40+ 分钟

### 7. 删除操作的错误码

`PHPhotosErrorDomain error 3072` = `PHPhotosErrorUserCancelled`，是**用户在授权弹窗点了不允许**，不是程序 bug。GUI 要把这个情况明确告诉用户。

## 关键文件

| 文件 | 内容 |
|---|---|
| `Sources/Models.swift` | `ManifestEntry` 数据结构、ISO8601 解析、sha256、`authorize()` 授权流程 |
| `Sources/Export.swift` | `cmdList` / `cmdExport` / `exportOne`（候选资源回退）/ `writeOne`（重试 3 次） |
| `Sources/Import.swift` | `cmdImport`（核心：`req.creationDate = creation`）/ `cmdVerify` / `cmdDelete` |
| `Sources/Purge.swift` | `cmdPurge` + `isInSharedLibrary()`（私有属性 `participatesInLibraryScope`） |
| `Sources/main.swift` | 手写参数解析、命令分发、完整 help 文本 |
| `Tools/verify-integrity.py` | 全量 sha256 校验，退出码可用于 CI |

## 仓库状态

```
main / 9ff657f  Initial commit
13 个文件，无未提交改动
```

**GitHub 还没推送** —— `gh` 的 token 失效，需要在用户机器上先跑 `gh auth login`，然后：

```bash
gh repo create VideoVault --public --source=. --push
```

## 给接手者的开头建议

```
请先读 docs/handoff/gui-handoff.md。
在开始写代码前，用你自己的话复述一遍：目标是什么、为什么 GUI 要复用 CLI 而不是重写 PhotoKit 逻辑、
以及共享图库保护为什么必须保留。然后给出你的实现方案，等我确认。
```
