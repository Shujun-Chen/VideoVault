import Foundation

/// 一行 `--json` 事件（stdout 上每行一个 JSON）
struct CLIEvent {
    let name: String
    let payload: [String: Any]

    init?(line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let event = dict["event"] as? String else { return nil }
        self.name = event
        self.payload = dict
    }

    func int(_ key: String) -> Int? {
        if let n = payload[key] as? NSNumber { return n.intValue }
        if let i = payload[key] as? Int { return i }
        return nil
    }

    func int64(_ key: String) -> Int64? {
        if let n = payload[key] as? NSNumber { return n.int64Value }
        if let i = payload[key] as? Int64 { return i }
        return nil
    }

    func double(_ key: String) -> Double? {
        if let n = payload[key] as? NSNumber { return n.doubleValue }
        if let d = payload[key] as? Double { return d }
        return nil
    }

    func string(_ key: String) -> String? { payload[key] as? String }

    func bool(_ key: String) -> Bool? {
        if let n = payload[key] as? NSNumber { return n.boolValue }
        return payload[key] as? Bool
    }

    var message: String? { string("message") }
    var photosErrorCode: Int? { int("photosError") }
}
