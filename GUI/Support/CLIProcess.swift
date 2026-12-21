import Foundation

/// 一个 CLI 子进程的流式输出管道。
///
/// 设计要点：
/// - stdout 与 stderr 分开读，全部在后台队列累积缓冲，避免 GUI 主线程被阻塞；
/// - stdout 按 `\n` / `\r` 都切分（`--json` 模式下 stdout 只有 JSON 行，但兼容处理更稳）；
/// - 每次只派发完整行，半行留到下一次，杜绝「一个逻辑行分多次 write」导致的解析失败。
final class CLIProcess {
    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private let queue = DispatchQueue(label: "videovault.gui.cli", qos: .userInitiated)

    // isRunning 在后台队列读，写入都发生在主线程（start / terminationHandler），用锁保证可见性
    private let stateLock = NSLock()
    private var _isRunning = false
    var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return _isRunning
    }
    private(set) var cancellationRequested = false
    private var terminating = false

    var onEvent: ((CLIEvent) -> Void)?
    var onText: ((String) -> Void)?
    var onExit: ((Int32) -> Void)?

    init(executable: URL, arguments: [String]) {
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        process.standardInput = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["VIDEOVAULT_GUI"] = "1"
        process.environment = env

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self = self else { return }
            self.queue.async { self.consume(chunk: chunk, isError: false) }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self = self else { return }
            self.queue.async { self.consume(chunk: chunk, isError: true) }
        }
        process.terminationHandler = { [weak self] proc in
            guard let self = self else { return }
            // 进程结束后把管道里剩余的内容读完再报告退出，避免丢最后几行
            self.queue.async {
                self.flushRemaining()
                let code = proc.terminationStatus
                DispatchQueue.main.async {
                    self.setRunning(false)
                    self.onExit?(code)
                }
            }
        }
    }

    func start() throws {
        try process.run()
        setRunning(true)
    }

    private func setRunning(_ value: Bool) {
        stateLock.lock()
        _isRunning = value
        stateLock.unlock()
    }

    /// 请求取消：先 SIGTERM（CLI 会立刻停在当前条目），5 秒内没退出再 SIGKILL。
    /// 清单是逐条同步落盘的，所以中断不会丢已完成记录，重跑同一任务即可续传。
    func cancel() {
        guard isRunning, !terminating else { return }
        cancellationRequested = true
        terminating = true
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.queue.async {
                guard let self = self, self.isRunning else { return }
                kill(pid, SIGKILL)
            }
        }
    }

    private func consume(chunk: Data, isError: Bool) {
        guard !chunk.isEmpty else {
            // EOF：可读句柄返回空数据即流已关闭，把对应 handler 置空避免继续回调
            if isError {
                stderrPipe.fileHandleForReading.readabilityHandler = nil
            } else {
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
            }
            return
        }
        if isError {
            stderrBuffer.append(chunk)
            emitCompleteLines(isError: true)
        } else {
            stdoutBuffer.append(chunk)
            emitCompleteLines(isError: false)
        }
    }

    private func flushRemaining() {
        emitCompleteLines(isError: false, force: true)
        emitCompleteLines(isError: true, force: true)
    }

    private func emitCompleteLines(isError: Bool, force: Bool = false) {
        var buffer = isError ? stderrBuffer : stdoutBuffer
        var lines: [String] = []
        var lineStart = buffer.startIndex
        var idx = buffer.startIndex
        while idx < buffer.endIndex {
            let byte = buffer[idx]
            if byte == 0x0A || byte == 0x0D {
                let slice = buffer[lineStart..<idx]
                if !slice.isEmpty { lines.append(String(decoding: slice, as: UTF8.self)) }
                lineStart = buffer.index(after: idx)
            }
            idx = buffer.index(after: idx)
        }
        if force {
            let rest = buffer[lineStart..<buffer.endIndex]
            if !rest.isEmpty { lines.append(String(decoding: rest, as: UTF8.self)) }
            buffer.removeAll()
        } else {
            buffer = Data(buffer[lineStart..<buffer.endIndex])
        }
        if isError { stderrBuffer = buffer } else { stdoutBuffer = buffer }

        guard !lines.isEmpty else { return }
        let eventHandler = onEvent
        let textHandler = onText
        DispatchQueue.main.async {
            for line in lines {
                if !isError, let event = CLIEvent(line: line) {
                    eventHandler?(event)
                } else {
                    let cleaned = line.components(separatedBy: "\r").joined()
                    if !cleaned.trimmingCharacters(in: .whitespaces).isEmpty {
                        textHandler?(cleaned)
                    }
                }
            }
        }
    }
}
