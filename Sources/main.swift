import Foundation

// MARK: - 命令行入口

// 输出不缓冲：日志实时写入文件，进程意外终止也不丢日志
setbuf(stdout, nil)

let usage = """
VideoVault — 苹果相册视频灵活导出/导入（拍摄日期保持不乱）

用法:
  videovault <命令> <参数…> [--json]
      加 --json 时 stdout 只输出一行一个的 JSON 事件，人类可读文本转到 stderr
      （GUI 依赖这个开关；不加时输出与以前完全一致）

  videovault list [--album 相册名]
      概览相册中的视频数量、大小、年份分布

  videovault export <输出目录> [选项]
      导出视频到指定目录，并把拍摄日期写入文件属性 + manifest.jsonl 清单
      选项:
        --album 相册名        只导出指定相册
        --from YYYY-MM-DD     只导出该日期（含）之后
        --to YYYY-MM-DD       只导出该日期（含）之前
        --favorites           只导出收藏
        --limit N             只导出前 N 个
        --exclude-days N      排除最近 N 天内拍摄的视频（如 30 = 排除最近一个月）
        --version current     导出编辑后的当前版本（默认，未编辑则用原片）
        --version original    始终导出未编辑的原片
        --no-dedup            忽略已有清单记录，强制重新导出
      注: iCloud 上未下载的视频会自动联网下载

  videovault import <目录> [选项]
      按清单导入视频，日期/收藏/位置/相册精确还原（不依赖文件内嵌元数据）
      选项:
        --album 相册名        覆盖清单中的相册，导入到指定相册
        --dry-run             预览，不实际导入
        --limit N             只导入前 N 个
      注: 自动跳过 imported.log.jsonl 中已导入过的文件，可重复执行续传

  videovault purge <目录> [--confirm] [--limit N] [--include-shared]
      把清单里已导出的视频从相册删除（释放 iCloud 空间用）
      只按清单精确匹配，未导出的视频（如最近30天）不动
      **默认跳过 iCloud 共享图库中的视频**（家庭成员共用，不能删）
      加 --include-shared 才会连共享图库一起删
      默认仅预览，加 --confirm 执行；删除后可在相册"最近删除"中恢复

  videovault verify <目录>
      核对已导入视频在相册中的日期是否与清单一致

  videovault pending <目录> [--exclude-days N]
      列出还没导出的视频及其资源状态

  videovault inspect <目录> <文件名…>
      深度检查单个视频的资源构成（排查导出失败）

  videovault delete <目录> [--confirm]
      删除通过本工具 import 导入的视频（用于清理测试或重复导入）

典型流程（释放 iCloud 空间）:
  1) videovault export ~/视频仓库 --exclude-days 30   # 全量导出（含 iCloud 下载）
  2) videovault purge ~/视频仓库                      # 预览删除范围
  3) videovault purge ~/视频仓库 --confirm            # 从相册删除已导出视频
  4) 在相册 App 清空"最近删除" → iCloud 空间即释放
  5) 以后随时: videovault import ~/视频仓库           # 日期、收藏、相册原样恢复
"""

// MARK: 参数解析

let boolFlags: Set<String> = ["--favorites", "--dry-run", "--confirm", "--no-dedup", "--help", "-h", "--include-shared", "--json"]

var positional: [String] = []
var flags: [String: String] = [:]
var bools = Set<String>()

let argv = Array(CommandLine.arguments.dropFirst())
var i = 0
while i < argv.count {
    let a = argv[i]
    if boolFlags.contains(a) {
        bools.insert(a)
        i += 1
    } else if a.hasPrefix("--") {
        if i + 1 < argv.count && !argv[i + 1].hasPrefix("--") {
            flags[a] = argv[i + 1]
            i += 2
        } else {
            flags[a] = ""
            i += 1
        }
    } else {
        positional.append(a)
        i += 1
    }
}

// --json 必须在任何输出前生效：stdout 只留 JSON 事件，人类可读文本转 stderr
OutputMode.json = bools.contains("--json")

func expandPath(_ p: String) -> URL {
    var path = p
    if path.hasPrefix("~") {
        path = (path as NSString).expandingTildeInPath
    }
    return URL(fileURLWithPath: path, isDirectory: true)
}

// MARK: 分发

if bools.contains("--help") || bools.contains("-h") || argv.isEmpty {
    say(usage)
    exit(0)
}

guard let cmd = positional.first else {
    say(usage)
    exit(0)
}

switch cmd {
case "list":
    let o = ListOptions(album: flags["--album"])
    cmdList(o)

case "export":
    guard positional.count >= 2 else { fail("用法: videovault export <输出目录> [--album 名称] …\n详见 --help") }
    var o = ExportOptions(outDir: expandPath(positional[1]))
    o.album = flags["--album"]
    if let f = flags["--from"] {
        guard let d = parseDay(f) else { fail("--from 日期格式应为 YYYY-MM-DD") }
        o.from = d
    }
    if let t = flags["--to"] {
        guard let d = parseDay(t, isEnd: true) else { fail("--to 日期格式应为 YYYY-MM-DD") }
        o.to = d
    }
    if bools.contains("--favorites") { o.favoritesOnly = true }
    if let l = flags["--limit"], let n = Int(l) { o.limit = n }
    if let d = flags["--exclude-days"], let n = Int(d), n > 0 { o.excludeDays = n }
    if let v = flags["--version"] {
        guard v == "current" || v == "original" else { fail("--version 只能是 current 或 original") }
        o.version = v
    }
    if bools.contains("--no-dedup") { o.noDedup = true }
    cmdExport(o)

case "import":
    guard positional.count >= 2 else { fail("用法: videovault import <目录> [--dry-run]\n详见 --help") }
    var o = ImportOptions(dir: expandPath(positional[1]))
    o.album = flags["--album"]
    if bools.contains("--dry-run") { o.dryRun = true }
    if let l = flags["--limit"], let n = Int(l) { o.limit = n }
    cmdImport(o)

case "verify":
    guard positional.count >= 2 else { fail("用法: videovault verify <目录>") }
    cmdVerify(expandPath(positional[1]))

case "delete":
    guard positional.count >= 2 else { fail("用法: videovault delete <目录> [--confirm]") }
    cmdDelete(expandPath(positional[1]), confirm: bools.contains("--confirm"))

case "purge":
    guard positional.count >= 2 else { fail("用法: videovault purge <目录> [--confirm] [--limit N] [--include-shared]") }
    let lim = flags["--limit"].flatMap { Int($0) } ?? 0
    cmdPurge(expandPath(positional[1]), confirm: bools.contains("--confirm"), limit: lim,
             includeShared: bools.contains("--include-shared"))

case "inspect":
    guard positional.count >= 3 else { fail("用法: videovault inspect <目录> <文件名1> [文件名2 …]") }
    cmdInspect(expandPath(positional[1]), names: Array(positional.dropFirst(2)))

case "pending":
    guard positional.count >= 2 else { fail("用法: videovault pending <目录> [--exclude-days N]") }
    let ed = flags["--exclude-days"].flatMap { Int($0) } ?? 0
    cmdPending(expandPath(positional[1]), excludeDays: ed)

default:
    say(usage)
    fail("未知命令: \(cmd)")
}
