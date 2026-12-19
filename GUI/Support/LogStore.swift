import Foundation
import SwiftUI

/// 统一的日志行（界面里按等级着色）
struct LogLine: Identifiable, Equatable {
    enum Level { case info, success, warning, error }
    let id = UUID()
    var time = Date()
    var level: Level = .info
    var text: String
}

/// 日志容器：限制行数，避免几万条进度把内存和界面拖垮
@MainActor
final class LogStore: ObservableObject {
    @Published private(set) var lines: [LogLine] = []
    private let limit = 4000

    func append(_ text: String, level: LogLine.Level = .info) {
        let cleaned = text.replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        lines.append(LogLine(level: level, text: cleaned))
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
    }

    func clear() { lines.removeAll() }
}
