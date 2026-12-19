import Foundation

// MARK: - 输出通道
//
// 默认行为与以前完全一致：人类可读中文全部写到 stdout。
// 加 --json 时：stdout 只输出「一行一个」的 JSON 事件，人类可读文本改走 stderr，
// 这样 GUI 只要按 \n 逐行解析 stdout，不会被中文进度文本或 \r 覆盖行干扰。

enum OutputMode {
    static var json = false
    static var command = ""
}

/// 写一行人类可读文本（默认 stdout；--json 时 stderr）
func say(_ line: String = "") {
    if OutputMode.json {
        FileHandle.standardError.write((line + "\n").data(using: .utf8)!)
    } else {
        print(line)
    }
}

/// 写一段不带换行的人类可读文本（默认 stdout；--json 时 stderr）
func sayPartial(_ text: String) {
    if OutputMode.json {
        FileHandle.standardError.write(text.data(using: .utf8)!)
    } else {
        print(text, terminator: "")
    }
}

/// 输出一条 JSON 事件行（仅在 --json 模式下生效）
func emit(_ event: String, _ fields: [String: Any] = [:]) {
    guard OutputMode.json else { return }
    var payload = fields
    payload["event"] = event
    guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
          let line = String(data: data, encoding: .utf8) else { return }
    print(line)
}

/// PhotoKit 错误码（如 3072 = 用户在授权弹窗点了不允许）
func photosErrorCode(_ error: Error) -> Int? {
    let ns = error as NSError
    return ns.domain == "PHPhotosErrorDomain" ? ns.code : nil
}

private func stripped(_ s: String) -> String? { s.isEmpty ? nil : s }

func emitError(_ message: String, code: Int? = nil, command: String? = nil) {
    var fields: [String: Any] = ["message": message]
    if let code = code { fields["photosError"] = code }
    if let command = command ?? stripped(OutputMode.command) { fields["command"] = command }
    emit("error", fields)
}
