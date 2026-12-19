import Foundation

/// 单次 CLI 子进程执行的桥接层。
/// 只负责「起进程、收到文本/事件、等退出、可取消」，不含任何业务判断。
@MainActor
final class ProcessBridge {
    private var process: CLIProcess?
    private(set) var isRunning = false

    struct RunResult {
        var exitCode: Int32 = -1
        var startError: String?
        var cancelled = false
    }

    @discardableResult
    func run(executable: URL, arguments: [String],
             onText: ((String) -> Void)? = nil,
             onEvent: ((CLIEvent) -> Void)? = nil) async -> RunResult {
        var result = RunResult()
        let proc = CLIProcess(executable: executable, arguments: arguments)
        process = proc
        proc.onText = { line in onText?(line) }
        proc.onEvent = { event in onEvent?(event) }
        proc.onExit = { code in result.exitCode = code }
        do {
            try proc.start()
            isRunning = true
        } catch {
            result.startError = error.localizedDescription
            process = nil
            return result
        }

        while proc.isRunning {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        // 让 terminationHandler 把管道末尾的字节处理完再返回
        try? await Task.sleep(nanoseconds: 150_000_000)
        isRunning = false
        process = nil
        result.cancelled = proc.cancellationRequested
        return result
    }

    func cancel() {
        process?.cancel()
    }
}
