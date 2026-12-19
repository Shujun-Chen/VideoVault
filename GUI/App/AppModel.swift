import Foundation
import SwiftUI
import AppKit

// MARK: - 结构化状态

struct LibraryYear: Identifiable, Hashable {
    var year: Int
    var count: Int
    var bytes: Int64
    var id: Int { year }
}

struct LibrarySummary {
    var total: Int
    var bytes: Int64
    var seconds: Double
    var years: [LibraryYear]
    var earliest: Date?
    var latest: Date?
    var album: String?
}

struct PurgePreview {
    var deleteCount: Int
    var deleteBytes: Int64
    var sharedCount: Int
    var sharedBytes: Int64
    var notFound: Int
    var notVideo: Int
    var dateRangeText: String
    var minDate: Date?
    var maxDate: Date?
}

struct VerifyItem: Identifiable, Hashable {
    enum Status { case ok, bad }
    var id: String { "\(file)|\(status)|\(expected)" }
    var file: String
    var status: Status
    var expected: String
    var shown: String
    var missing: Bool
}

struct VerifyReport {
    var checked: Int
    var good: Int
    var bad: Int
    var items: [VerifyItem]
    var generatedAt = Date()
}

enum TaskKind: String, Identifiable {
    case listing = "读取相册概览"
    case exporting = "导出"
    case purging = "删除"
    case importing = "导回"
    case verifying = "日期核对"
    var id: String { rawValue }
}

struct ProgressState {
    var kind: TaskKind?
    var current = 0
    var total = 0
    var okCount = 0
    var failedCount = 0
    var bytes: Int64 = 0
    var currentFile = ""
    var detail = ""
    var startedAt: Date?
    var batchSize = 0
    var batchIndex = 0

    var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(current) / Double(total))
    }

    var elapsed: TimeInterval {
        guard let started = startedAt else { return 0 }
        return Date().timeIntervalSince(started)
    }
}

// MARK: - 单次执行的捕获容器

@MainActor
final class RunCapture {
    var lastByEvent: [String: CLIEvent] = [:]
    var fatalMessage: String?
    var photosErrorCode: Int?
    var itemFailures = 0

    func record(_ event: CLIEvent) {
        if event.name != "item" && event.name != "verifyItem" && event.name != "purgeProgress" {
            lastByEvent[event.name] = event
        }
        switch event.name {
        case "error":
            fatalMessage = fatalMessage ?? event.message
        case "purgeError":
            fatalMessage = event.string("error")
            photosErrorCode = event.photosErrorCode ?? photosErrorCode
        case "item" where event.string("status") == "fail":
            itemFailures += 1
            photosErrorCode = event.photosErrorCode ?? photosErrorCode
        default:
            break
        }
    }

    func event(_ name: String) -> CLIEvent? { lastByEvent[name] }
}

// MARK: - 主模型

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    // 偏好
    @Published var cliPath: String = UserDefaults.standard.string(forKey: "cliPath") ?? ""
    @Published var exportDirectory: String = UserDefaults.standard.string(forKey: "exportDirectory") ?? ""
    @Published var excludeDays: Int = UserDefaults.standard.object(forKey: "excludeDays") as? Int ?? 30
    @Published var version: String = UserDefaults.standard.string(forKey: "version") ?? "current"
    @Published var favoritesOnly: Bool = UserDefaults.standard.bool(forKey: "favoritesOnly")

    // 环境
    @Published var cliLocations: [CLILocation] = []
    @Published var photoAccess: PhotoAccess.State = .unknown
    @Published var photoAccessChecked = false

    // 数据
    @Published var summary: LibrarySummary?
    @Published var directoryState: ExportDirectoryState?
    @Published var purgePreview: PurgePreview?
    @Published var purgePreviewAt: Date?
    @Published var verifyReport: VerifyReport?

    // 任务
    @Published var runningKind: TaskKind?
    @Published var stopping = false
    @Published var progress = ProgressState()
    @Published var banner: Banner?
    @Published var showPurgeConfirm = false
    @Published var exportPhaseText = ""
    @Published var importPhaseText = ""
    @Published var lastExportFailed = false
    @Published var lastImportFailed = false

    let log = LogStore()
    private let bridge = ProcessBridge()

    var isBusy: Bool { runningKind != nil }

    struct Banner: Identifiable, Equatable {
        enum Kind { case info, success, warning, error }
        let id = UUID()
        var kind: Kind
        var text: String
    }

    private init() {
        refreshCLI()
        photoAccess = PhotoAccess.current()
        photoAccessChecked = true
        if !exportDirectory.isEmpty { refreshDirectory() }
    }

    // MARK: 持久化

    func persistPreferences() {
        let defaults = UserDefaults.standard
        defaults.set(cliPath, forKey: "cliPath")
        defaults.set(exportDirectory, forKey: "exportDirectory")
        defaults.set(excludeDays, forKey: "excludeDays")
        defaults.set(version, forKey: "version")
        defaults.set(favoritesOnly, forKey: "favoritesOnly")
    }

    // MARK: CLI 定位

    func refreshCLI() {
        cliLocations = CLILocator.candidates(overridePath: cliPath)
        if cliPath.isEmpty, let first = cliLocations.first { cliPath = first.path }
    }

    var selectedCLI: CLILocation? {
        if let match = cliLocations.first(where: { $0.path == cliPath }) { return match }
        return CLILocator.locate()
    }

    var cliProblem: String? {
        guard let cli = selectedCLI else { return "未找到 videovault，请先 make build，或用「选择…」指定可执行文件" }
        guard FileManager.default.isExecutableFile(atPath: cli.path) else { return "该路径不可执行" }
        return nil
    }

    // MARK: 目录

    func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "使用此目录"
        panel.message = "选择已在用的导出目录，或新建一个空目录用于本次导出"
        panel.directoryURL = URL(fileURLWithPath: PathTool.expand(exportDirectory.isEmpty ? "~" : exportDirectory))
        if panel.runModal() == .OK, let url = panel.url {
            exportDirectory = url.path
            persistPreferences()
            purgePreview = nil
            verifyReport = nil
            refreshDirectory()
        }
    }

    func refreshDirectory() {
        guard !exportDirectory.isEmpty else { directoryState = nil; return }
        let url = PathTool.url(exportDirectory)
        Task {
            let state = await Task.detached(priority: .utility) {
                ExportDirectoryReader.read(directory: url)
            }.value
            self.directoryState = state
        }
    }

    // MARK: 日志

    private func logLine(_ text: String, _ level: LogLine.Level = .info) {
        log.append(text, level: level)
    }

    func showBanner(_ text: String, kind: Banner.Kind = .info) {
        banner = Banner(kind: kind, text: text)
    }

    private func handleText(_ line: String) {
        let level: LogLine.Level
        if line.contains("失败") || line.contains("错误") || line.contains("⚠ 日期") {
            level = .error
        } else if line.contains("🛡") || line.contains("跳过") || line.contains("重复") {
            level = .warning
        } else if line.contains("完成") {
            level = .success
        } else {
            level = .info
        }
        logLine(line, level)
    }

    // MARK: 照片权限

    func checkPhotoAccess(requestIfNeeded: Bool) async {
        photoAccess = PhotoAccess.current()
        photoAccessChecked = true
        if requestIfNeeded, photoAccess == .notDetermined {
            logLine("正在请求照片访问权限…")
            photoAccess = await PhotoAccess.request()
        }
        logLine("照片权限：\(photoAccess.title)", photoAccess.isUsable ? .success : .warning)
    }

    // MARK: 概览

    func runList(album: String? = nil) async {
        guard !isBusy, let cli = selectedCLI else { return }
        runningKind = .listing
        progress = ProgressState(kind: .listing, startedAt: Date())
        progress.detail = "正在读取相册视频列表…"
        logLine("运行 \(cli.path) list\(album.map { " --album \($0)" } ?? "") --json")

        let capture = RunCapture()
        let args = ["list", "--json"] + (album.map { ["--album", $0] } ?? [])
        let result = await bridge.run(executable: cli.url, arguments: args,
                                      onText: { [weak self] line in self?.handleText(line) },
                                      onEvent: { event in capture.record(event) })
        runningKind = nil
        progress = ProgressState()

        if let startError = result.startError {
            showBanner("无法启动 CLI：\(startError)", kind: .error); return
        }
        if result.cancelled { showBanner("已取消读取", kind: .warning); return }
        guard let event = capture.event("list") else {
            showBanner(capture.fatalMessage ?? "读取失败（退出码 \(result.exitCode)）", kind: .error)
            return
        }

        var years: [LibraryYear] = []
        for item in (event.payload["years"] as? [[String: Any]] ?? []) {
            guard let y = (item["year"] as? NSNumber)?.intValue else { continue }
            years.append(LibraryYear(year: y,
                                     count: (item["count"] as? NSNumber)?.intValue ?? 0,
                                     bytes: (item["bytes"] as? NSNumber)?.int64Value ?? 0))
        }
        summary = LibrarySummary(total: event.int("total") ?? 0,
                                 bytes: event.int64("bytes") ?? 0,
                                 seconds: event.double("seconds") ?? 0,
                                 years: years,
                                 earliest: event.string("minDate").flatMap(Fmt.parseISO),
                                 latest: event.string("maxDate").flatMap(Fmt.parseISO),
                                 album: event.string("album"))
        showBanner("相册概览已更新：\(event.int("total") ?? 0) 个视频，\(Fmt.bytes(event.int64("bytes") ?? 0))",
                   kind: .success)
    }

    // MARK: 导出

    /// 单次 export 调用的结论，纯逻辑便于阅读与推演
    private enum ExportOutcome {
        case finished                 // 本次待导出已全部处理
        case restart                  // 已按 150 个自动退出，需要再调一次续跑
        case allFailed(Int)           // 本批全部失败，停止自动重试
        case fatal(String)            // 权限/启动/参数错误，必须停下
        case cancelled
    }

    private func classifyExport(_ capture: RunCapture, result: ProcessBridge.RunResult) -> ExportOutcome {
        if result.cancelled { return .cancelled }
        if let code = capture.photosErrorCode, code == 3072 {
            return .fatal("你在系统照片授权弹窗中点了「不允许」（PHPhotosErrorDomain 3072），导出已中止。请到 系统设置 › 隐私与安全性 › 照片 重新允许后重试。")
        }
        if let startError = result.startError { return .fatal("无法启动 CLI：\(startError)") }
        if let fatal = capture.fatalMessage, capture.event("exportPlan") == nil {
            return .fatal(fatal)
        }
        if let plan = capture.event("exportPlan"), (plan.int("pending") ?? 0) == 0 {
            return .finished
        }
        if let summary = capture.event("exportSummary") {
            let ok = summary.int("ok") ?? 0
            let failed = summary.int("failed") ?? 0
            if ok == 0 && failed > 0 { return .allFailed(failed) }
            if summary.bool("restart") == true { return .restart }
            return .finished
        }
        if let fatal = capture.fatalMessage { return .fatal(fatal) }
        if result.exitCode != 0 {
            return .fatal("导出进程异常退出（退出码 \(result.exitCode)）")
        }
        return .finished
    }

    func startExport() async {
        guard !isBusy else { return }
        guard let cli = selectedCLI else {
            showBanner(cliProblem ?? "未找到 CLI", kind: .error); return
        }
        guard !exportDirectory.isEmpty else {
            showBanner("请先选择导出目录", kind: .error); return
        }
        let dir = PathTool.url(exportDirectory)
        logLine("开始导出 → \(dir.path)", .success)
        logLine("CLI：\(cli.path)")

        runningKind = .exporting
        stopping = false
        lastExportFailed = false
        let started = Date()
        progress = ProgressState(kind: .exporting, startedAt: started, batchSize: 150)
        exportPhaseText = "准备中…"

        var iterations = 0
        var outcome: ExportOutcome = .finished
        let maxIterations = 200   // 200 × 150 > 全量 1457，留足余量

        while iterations < maxIterations {
            iterations += 1
            progress.batchIndex = iterations
            let capture = RunCapture()
            var args = ["export", dir.path, "--json"]
            if excludeDays > 0 { args += ["--exclude-days", "\(excludeDays)"] }
            if version == "original" { args += ["--version", "original"] }
            if favoritesOnly { args.append("--favorites") }

            exportPhaseText = iterations == 1
                ? "正在导出…"
                : "自动续跑第 \(iterations) 批（CLI 每 150 个主动重启，用于释放 PhotoKit 内存）…"
            if iterations > 1 { logLine("第 \(iterations) 批开始（自动续跑）") }

            let result = await bridge.run(
                executable: cli.url,
                arguments: args,
                onText: { [weak self] line in self?.handleText(line) },
                onEvent: { event in
                    capture.record(event)
                    self.handleExportEvent(event)
                })

            outcome = classifyExport(capture, result: result)
            switch outcome {
            case .restart:
                continue
            default:
                break
            }
            break
        }

        if iterations >= maxIterations { outcome = .fatal("自动续跑次数已达上限，已停止。请查看日志。") }

        runningKind = nil
        stopping = false
        progress.detail = ""
        let elapsed = Int(Date().timeIntervalSince(started))

        switch outcome {
        case .finished:
            exportPhaseText = "导出完成：成功 \(progress.okCount) 个，失败 \(progress.failedCount) 个，\(Fmt.bytes(progress.bytes))（\(iterations) 批，\(elapsed) 秒）"
            showBanner(exportPhaseText, kind: progress.failedCount > 0 ? .warning : .success)
            logLine(exportPhaseText, .success)
        case .cancelled:
            exportPhaseText = "已取消。已完成的条目已写入清单，重新开始会自动续传。"
            showBanner(exportPhaseText, kind: .warning)
            logLine(exportPhaseText, .warning)
        case .restart:
            exportPhaseText = "已中断"
            showBanner("导出中断", kind: .warning)
        case .allFailed(let count):
            lastExportFailed = true
            exportPhaseText = "本批 \(count) 个全部失败，已停止自动续跑。可能是网络/代理导致 iCloud 下载失败，或该批视频原件缺失。"
            showBanner(exportPhaseText, kind: .error)
            logLine(exportPhaseText, .error)
        case .fatal(let message):
            lastExportFailed = true
            exportPhaseText = "已停止：\(message)"
            showBanner(message, kind: .error)
            logLine(message, .error)
        }
        refreshDirectory()
    }

    private func handleExportEvent(_ event: CLIEvent) {
        switch event.name {
        case "exportPlan":
            progress.current = 0
            progress.total = event.int("pending") ?? 0
            progress.detail = "本批待导出 \(event.int("pending") ?? 0) 个；条件匹配 \(event.int("targets") ?? 0) 个，已导出跳过 \(event.int("skipped") ?? 0) 个"
            logLine("本批待导出 \(event.int("pending") ?? 0) 个（条件匹配 \(event.int("targets") ?? 0) 个，已完成跳过 \(event.int("skipped") ?? 0) 个）")
        case "item":
            progress.current = event.int("index") ?? progress.current
            progress.total = event.int("total") ?? progress.total
            progress.currentFile = event.string("file") ?? progress.currentFile
            if event.string("status") == "ok" {
                progress.okCount += 1
                progress.bytes += event.int64("size") ?? 0
            } else {
                progress.failedCount += 1
            }
        case "batchDone":
            progress.detail = "本批 \(event.int("exported") ?? 0) 个完成，正在自动续跑"
            logLine("本批 \(event.int("exported") ?? 0) 个完成，进程按设计自动重启以释放内存，接着续跑")
        case "exportSummary":
            progress.detail = "本批成功 \(event.int("ok") ?? 0) 个，失败 \(event.int("failed") ?? 0) 个"
        default:
            break
        }
    }

    // MARK: 删除

    func loadPurgePreview() async {
        guard !isBusy, let cli = selectedCLI else { return }
        guard !exportDirectory.isEmpty else {
            showBanner("请先选择导出目录", kind: .error); return
        }
        runningKind = .purging
        stopping = false
        progress = ProgressState(kind: .purging, startedAt: Date())
        progress.detail = "正在统计清单中可从相册删除的视频…"
        logLine("运行 purge 预览（不会删除任何东西）")

        let capture = RunCapture()
        let result = await bridge.run(executable: cli.url,
                                      arguments: ["purge", PathTool.url(exportDirectory).path, "--json"],
                                      onText: { [weak self] line in self?.handleText(line) },
                                      onEvent: { event in capture.record(event) })
        runningKind = nil
        progress = ProgressState()

        if let startError = result.startError {
            showBanner("无法启动 CLI：\(startError)", kind: .error); return
        }
        if result.cancelled { showBanner("已取消预览", kind: .warning); return }
        guard let event = capture.event("purgePreview") else {
            showBanner(capture.fatalMessage ?? "无法获取删除预览（退出码 \(result.exitCode)）", kind: .error)
            return
        }
        purgePreview = PurgePreview(
            deleteCount: event.int("deleteCount") ?? 0,
            deleteBytes: event.int64("deleteBytes") ?? 0,
            sharedCount: event.int("sharedCount") ?? 0,
            sharedBytes: event.int64("sharedBytes") ?? 0,
            notFound: event.int("notFound") ?? 0,
            notVideo: event.int("notVideo") ?? 0,
            dateRangeText: event.string("dateRange") ?? "",
            minDate: event.string("minDate").flatMap(Fmt.parseISO),
            maxDate: event.string("maxDate").flatMap(Fmt.parseISO))
        purgePreviewAt = Date()
        if purgePreview?.deleteCount == 0 {
            showBanner("清单中没有可从相册删除的视频（可能已全部删除，或清单为空）", kind: .info)
        } else {
            showPurgeConfirm = true
        }
    }

    func performPurge() async {
        guard !isBusy, let cli = selectedCLI, let preview = purgePreview else { return }
        guard preview.deleteCount > 0 else {
            showBanner("没有待删除的视频", kind: .info); return
        }
        showPurgeConfirm = false
        runningKind = .purging
        stopping = false
        progress = ProgressState(kind: .purging, startedAt: Date())
        progress.total = preview.deleteCount
        progress.detail = "正在从相册删除（进入「最近删除」，30 天内可恢复）…"
        logLine("执行删除：\(preview.deleteCount) 个视频（共享图库已按默认策略跳过）")

        let capture = RunCapture()
        let result = await bridge.run(executable: cli.url,
                                      arguments: ["purge", PathTool.url(exportDirectory).path, "--json", "--confirm"],
                                      onText: { [weak self] line in self?.handleText(line) },
                                      onEvent: { event in
                                          capture.record(event)
                                          if event.name == "purgeProgress" {
                                              self.progress.current = event.int("deleted") ?? self.progress.current
                                              self.progress.total = event.int("total") ?? self.progress.total
                                          }
                                      })
        runningKind = nil
        stopping = false
        progress.detail = ""

        if let code = capture.photosErrorCode, code == 3072 {
            let message = "删除时你在授权弹窗点了「不允许」（PHPhotosErrorDomain 3072），本次未删除任何视频。请重新允许照片权限后再试。"
            showBanner(message, kind: .error); logLine(message, .error); return
        }
        if let startError = result.startError {
            showBanner("无法启动 CLI：\(startError)", kind: .error); return
        }
        if result.cancelled {
            let message = "已请求取消删除。已进入「最近删除」的视频 30 天内可恢复，清单与导出文件不受影响。"
            showBanner(message, kind: .warning); logLine(message, .warning); return
        }
        if let summary = capture.event("purgeSummary") {
            let message = "已删除 \(summary.int("deleted") ?? 0)/\(summary.int("total") ?? 0) 个视频，已进入「最近删除」。到相册 App 清空「最近删除」后 iCloud 空间才真正释放。"
            showBanner(message, kind: .success); logLine(message, .success)
            purgePreview = nil
        } else if let error = capture.fatalMessage {
            showBanner(error, kind: .error)
        } else {
            showBanner("删除未完成（退出码 \(result.exitCode)），请查看日志", kind: .error)
        }
        refreshDirectory()
    }

    // MARK: 导回

    func startImport() async {
        guard !isBusy else { return }
        guard let cli = selectedCLI else {
            showBanner(cliProblem ?? "未找到 CLI", kind: .error); return
        }
        guard !exportDirectory.isEmpty else {
            showBanner("请先选择导出目录", kind: .error); return
        }
        let dir = PathTool.url(exportDirectory)
        runningKind = .importing
        stopping = false
        lastImportFailed = false
        progress = ProgressState(kind: .importing, startedAt: Date())
        importPhaseText = "正在导回…"
        logLine("开始导回 ← \(dir.path)", .success)

        let capture = RunCapture()
        let result = await bridge.run(executable: cli.url,
                                      arguments: ["import", dir.path, "--json"],
                                      onText: { [weak self] line in self?.handleText(line) },
                                      onEvent: { event in
                                          capture.record(event)
                                          self.handleImportEvent(event)
                                      })

        runningKind = nil
        stopping = false
        progress.detail = ""
        var shouldVerify = false

        if let startError = result.startError {
            showBanner("无法启动 CLI：\(startError)", kind: .error); return
        }
        if result.cancelled {
            importPhaseText = "已中断。已导入的记录写在 imported.log.jsonl，再点「继续导回」会接着导。"
            showBanner(importPhaseText, kind: .warning); logLine(importPhaseText, .warning)
            return
        }
        if let code = capture.photosErrorCode, code == 3072, capture.event("importSummary") == nil {
            let message = "导入时你在授权弹窗点了「不允许」（3072），已中止。请重新允许照片权限。"
            showBanner(message, kind: .error); logLine(message, .error); return
        }

        if let plan = capture.event("importPlan"), (plan.int("pending") ?? 0) == 0 {
            importPhaseText = "全部已导回，无需操作"
            showBanner(importPhaseText, kind: .info)
        } else if let summary = capture.event("importSummary") {
            let ok = summary.int("ok") ?? 0
            let mismatch = summary.int("mismatch") ?? 0
            let failed = summary.int("failed") ?? 0
            importPhaseText = "导回完成：成功 \(ok) 个，日期异常 \(mismatch) 个，失败 \(failed) 个"
            showBanner(importPhaseText, kind: (mismatch == 0 && failed == 0) ? .success : .warning)
            logLine(importPhaseText, (mismatch == 0 && failed == 0) ? .success : .warning)
            shouldVerify = ok + mismatch > 0
        } else if let error = capture.fatalMessage {
            lastImportFailed = true
            importPhaseText = "导回失败：\(error)"
            showBanner(error, kind: .error)
        } else {
            lastImportFailed = true
            importPhaseText = "导回未完成（退出码 \(result.exitCode)）"
            showBanner(importPhaseText, kind: .error)
        }
        refreshDirectory()

        if shouldVerify {
            logLine("导回完成，开始核对相册中的日期…")
            await runVerify()
        }
    }

    private func handleImportEvent(_ event: CLIEvent) {
        switch event.name {
        case "importPlan":
            progress.current = 0
            progress.total = event.int("pending") ?? 0
            if (event.int("pending") ?? 0) == 0 { progress.detail = "全部已导回" }
            logLine("清单共 \(event.int("total") ?? 0) 个，已导回 \(event.int("already") ?? 0) 个，本次待导回 \(event.int("pending") ?? 0) 个")
        case "item":
            progress.current = event.int("index") ?? progress.current
            progress.total = event.int("total") ?? progress.total
            progress.currentFile = event.string("file") ?? progress.currentFile
            switch event.string("status") {
            case "ok", "mismatch": progress.okCount += 1
            default: progress.failedCount += 1
            }
        case "importSummary":
            progress.detail = "成功 \(event.int("ok") ?? 0)，日期异常 \(event.int("mismatch") ?? 0)，失败 \(event.int("failed") ?? 0)"
        default:
            break
        }
    }

    // MARK: 日期核对

    func runVerify() async {
        guard let cli = selectedCLI, !exportDirectory.isEmpty, !isBusy else { return }
        runningKind = .verifying
        stopping = false
        let capture = RunCapture()
        var items: [VerifyItem] = []
        let result = await bridge.run(executable: cli.url,
                                      arguments: ["verify", PathTool.url(exportDirectory).path, "--json"],
                                      onText: { [weak self] line in self?.handleText(line) },
                                      onEvent: { event in
                                          capture.record(event)
                                          if event.name == "verifyItem" {
                                              items.append(VerifyItem(
                                                  file: event.string("file") ?? "?",
                                                  status: event.string("status") == "ok" ? .ok : .bad,
                                                  expected: event.string("expected") ?? "",
                                                  shown: event.string("shown") ?? event.string("shownText") ?? "",
                                                  missing: event.bool("missing") ?? false))
                                          }
                                      })
        runningKind = nil
        if result.cancelled { return }
        guard let summaryEvent = capture.event("verifySummary") else {
            showBanner(capture.fatalMessage ?? "日期核对未返回结果（退出码 \(result.exitCode)）", kind: .error)
            return
        }
        let report = VerifyReport(checked: summaryEvent.int("checked") ?? 0,
                                  good: summaryEvent.int("good") ?? 0,
                                  bad: summaryEvent.int("bad") ?? 0,
                                  items: items)
        verifyReport = report
        let message = report.bad == 0
            ? "日期核对：\(report.checked) 个已导回视频的日期与清单完全一致"
            : "日期核对：\(report.checked) 个中 \(report.bad) 个与清单不一致，见下方明细"
        showBanner(message, kind: report.bad == 0 ? .success : .warning)
        logLine(message, report.bad == 0 ? .success : .warning)
    }

    // MARK: 取消

    func cancelCurrentTask() {
        guard runningKind != nil else { return }
        stopping = true
        bridge.cancel()
        logLine("已请求取消当前任务（进程会在当前条目处理完后停止）", .warning)
    }
}
