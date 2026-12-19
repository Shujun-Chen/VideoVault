import Foundation
import Photos

// MARK: - pending 命令：列出真正未导出且符合排除条件的资产，并打印资源状态

func cmdPending(_ dir: URL, excludeDays: Int) {
    authorize()
    let entries = loadManifest(dir)
    let doneUUIDs = Set(entries.map { $0.uuid })

    let cutoff: Date? = excludeDays > 0 ? Date().addingTimeInterval(-Double(excludeDays) * 86400) : nil
    let fetch = fetchVideos(album: nil)
    var pending: [PHAsset] = []
    fetch.enumerateObjects { a, _, _ in
        if doneUUIDs.contains(a.localIdentifier) { return }
        if let c = cutoff, let d = a.creationDate, d >= c { return }
        pending.append(a)
    }

    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    say("真正待导出（已排除最近 \(excludeDays) 天）: \(pending.count) 个\n")
    emit("pendingPlan", ["pending": pending.count, "excludeDays": excludeDays, "dir": dir.path])
    for (i, a) in pending.enumerated() {
        let res = PHAssetResource.assetResources(for: a)
        let orig = res.first { $0.type == .video }
        let edit = res.first { $0.type == .fullSizeVideo }
        let name = orig?.filename ?? edit?.filename ?? "?"
        let date = a.creationDate.map { df.string(from: $0) } ?? "?"
        say("[\(i)] \(name)  \(date)")
        say("    uuid=\(a.localIdentifier)")
        say("    hasAdjustments=\(a.hasAdjustments)  duration=\(String(format: "%.0f", a.duration))s  \(a.pixelWidth)x\(a.pixelHeight)")
        for r in res {
            let sz = resourceFileSize(r).map { humanSize($0) } ?? "?"
            let la = (r.value(forKey: "locallyAvailable") as? Bool).map { "local=\($0)" } ?? ""
            say("    res type=\(r.type.rawValue) \(r.filename) \(sz) \(la)")
        }
        emit("pendingItem", [
            "index": i,
            "file": name,
            "date": a.creationDate.map(isoString) ?? "",
            "size": Int(orig.flatMap { resourceFileSize($0) } ?? 0),
            "hasAdjustments": a.hasAdjustments,
        ])
    }
    say("\n合计 \(pending.count) 个")
}
