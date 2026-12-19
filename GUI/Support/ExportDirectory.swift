import Foundation

/// 导出目录里的两个账本文件。GUI 只读、只统计，从不改写。
struct ExportDirectoryState {
    var manifestPath: String
    var importedLogPath: String
    var manifestCount: Int
    var manifestBytes: Int64
    var importedCount: Int
    var videoFiles: Int
    var videoBytes: Int64
    var earliest: Date?
    var latest: Date?
    var missingFiles: Int

    var hasManifest: Bool { manifestCount > 0 }
    var pendingImport: Int { max(0, manifestCount - importedCount) }
}

enum ExportDirectoryReader {
    static func read(directory: URL) -> ExportDirectoryState {
        let fm = FileManager.default
        let manifestURL = directory.appendingPathComponent("manifest.jsonl")
        let logURL = directory.appendingPathComponent("imported.log.jsonl")

        var entries: [[String: Any]] = []
        var manifestBytes: Int64 = 0
        if let attrs = try? fm.attributesOfItem(atPath: manifestURL.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value {
            manifestBytes = size
        }
        if let text = try? String(contentsOf: manifestURL, encoding: .utf8) {
            for line in text.split(separator: "\n") {
                guard let data = line.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data),
                      let dict = object as? [String: Any] else { continue }
                entries.append(dict)
            }
        }

        var imported = 0
        if let text = try? String(contentsOf: logURL, encoding: .utf8) {
            for line in text.split(separator: "\n") where line.contains("\"uuid\"") {
                imported += 1
            }
        }

        var earliest: Date?
        var latest: Date?
        var totalBytes: Int64 = 0
        var missing = 0
        for entry in entries {
            if let size = (entry["fileSize"] as? NSNumber)?.int64Value { totalBytes += size }
            if let iso = entry["creationDate"] as? String, let date = Fmt.parseISO(iso) {
                earliest = earliest.map { min($0, date) } ?? date
                latest = latest.map { max($0, date) } ?? date
            }
            if let name = entry["exportedFile"] as? String,
               !fm.fileExists(atPath: directory.appendingPathComponent(name).path) {
                missing += 1
            }
        }

        return ExportDirectoryState(
            manifestPath: manifestURL.path,
            importedLogPath: logURL.path,
            manifestCount: entries.count,
            manifestBytes: manifestBytes,
            importedCount: imported,
            videoFiles: entries.count,
            videoBytes: totalBytes,
            earliest: earliest,
            latest: latest,
            missingFiles: missing
        )
    }
}
