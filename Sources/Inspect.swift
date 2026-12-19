import Foundation
import Photos

// MARK: - inspect 命令：深入检查资产资源状态（针对失败文件）

func cmdInspect(_ dir: URL, names: [String]) {
    authorize()
    let fetch = fetchVideos(album: nil)
    var matched: [PHAsset] = []
    fetch.enumerateObjects { a, _, _ in
        let res = PHAssetResource.assetResources(for: a)
        let n = res.first?.filename ?? ""
        if names.contains(n) { matched.append(a) }
    }
    say("匹配到 \(matched.count) 个\n")
    emit("inspectSummary", ["matched": matched.count])
    for a in matched {
        let res = PHAssetResource.assetResources(for: a)
        say("=== \(res.first?.filename ?? "?") ===")
        say("  localIdentifier: \(a.localIdentifier)")
        say("  mediaType: \(a.mediaType.rawValue)  mediaSubtypes: \(a.mediaSubtypes.rawValue)")
        say("  creationDate: \(a.creationDate.map { isoString($0) } ?? "nil")")
        say("  duration: \(a.duration)  pixel: \(a.pixelWidth)x\(a.pixelHeight)")
        say("  isFavorite: \(a.isFavorite)  isHidden: \(a.isHidden)")
        say("  sourceType: \(a.sourceType.rawValue)  (1=用户库 2=云共享 3=iTunesSync)")
        say("  resources(\(res.count)):")
        emit("inspectItem", [
            "file": res.first?.filename ?? "?",
            "uuid": a.localIdentifier,
            "date": a.creationDate.map(isoString) ?? "",
            "duration": a.duration,
            "pixelWidth": a.pixelWidth,
            "pixelHeight": a.pixelHeight,
            "resources": res.count,
        ])
        for r in res {
            let size = resourceFileSize(r).map { humanSize($0) } ?? "nil"
            // 探测各资源的本地可用性标记（KVC 未公开字段，失败则忽略）
            let locallyAvailable = (r.value(forKey: "locallyAvailable") as? Bool)
                ?? (r.value(forKey: "isLocallyAvailable") as? Bool)
                ?? (r.value(forKey: "availableLocally") as? Bool)
            say("    type=\(r.type.rawValue) filename=\(r.filename) size=\(size) locallyAvailable=\(locallyAvailable.map { "\($0)" } ?? "unknown")")
            // dump 所有可读 KVC 键，帮助识别状态字段
            let mirror = Mirror(reflecting: r)
            _ = mirror
        }
        // 尝试读取 asset 的云端状态（键不存在时会抛异常，逐个安全探测）
        for k in ["hasAdjustments", "isHidden", "isFavorite", "sourceType"] {
            if a.responds(to: NSSelectorFromString(k)) {
                say("  asset.\(k) = \(a.value(forKey: k) ?? "nil")")
            }
        }
        say("")
    }
}
