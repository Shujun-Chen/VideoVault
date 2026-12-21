import Foundation
import Photos

// MARK: - purge 命令：把清单里已导出的视频从相册删除（释放 iCloud 空间用）

/// 安全设计：
/// 1. 只删清单（manifest.jsonl）里记录的资产——按 localIdentifier 精确匹配，绝不碰其他照片/视频
/// 2. 再校验一次媒体类型是视频，双重保险
/// 3. **默认跳过 iCloud 共享图库中的资产**（participatesInLibraryScope）
///    —— 共享图库是家庭成员共用的，删除会影响其他成员；需显式 --include-shared 才会删
/// 4. 默认只预览，必须加 --confirm 才真正删除
/// 5. 删除进入相册"最近删除"，30 天内可恢复
///
/// 判定共享图库：PhotoKit 公开 API 无此标记，使用私有属性
///   participatesInLibraryScope == true
/// 注意区分：
///   - 共享相簿 (Shared Albums, sourceType == PHAssetSourceTypeCloudShared) 是别人分享的独立相簿
///   - 共享图库 (iCloud Shared Library) 是家庭成员共用的同一图库，资产混在主图库中
func cmdPurge(_ dir: URL, confirm: Bool, limit: Int, includeShared: Bool) {
    authorize()
    let entries = loadManifest(dir)
    // 同一 uuid 可能因 --no-dedup 重复导出而出现多行；按 uuid 去重并保留最后一条，
    // 这样 notFound 统计不会把重复记录算成"相册中已不存在"。
    var entryByUUID: [String: ManifestEntry] = [:]
    for e in entries { entryByUUID[e.uuid] = e }
    let ids = Array(entryByUUID.keys)
    say("清单记录 \(entries.count) 行（\(ids.count) 个不同视频），正在与相册库匹配…")

    let opts = PHFetchOptions()
    opts.includeHiddenAssets = true
    let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: opts)

    // 只保留确实存在且是视频的资产；同时分离共享图库资产
    var assets: [PHAsset] = []
    var sharedAssets: [PHAsset] = []
    var notFound = 0
    var notVideo = 0
    fetch.enumerateObjects { a, _, _ in
        guard a.mediaType == .video else { notVideo += 1; return }
        if isInSharedLibrary(a) { sharedAssets.append(a) }
        else { assets.append(a) }
    }
    notFound = ids.count - Int(fetch.count)
    if notVideo > 0 { say("⚠ 跳过 \(notVideo) 个非视频资产（清单异常，请报告）") }
    if notFound > 0 { say("相册中已不存在 \(notFound) 个（可能已被手动删除），自动跳过") }

    let sharedBytes = sharedAssets.reduce(Int64(0)) { sum, a in
        sum + (entryByUUID[a.localIdentifier]?.fileSize ?? 0)
    }
    if !sharedAssets.isEmpty {
        if includeShared {
            say("⚠ 包含 \(sharedAssets.count) 个 iCloud 共享图库视频（\(humanSize(sharedBytes))）——已指定 --include-shared")
            assets += sharedAssets
        } else {
            say("🛡 已跳过 \(sharedAssets.count) 个 iCloud 共享图库视频（\(humanSize(sharedBytes))），它们归家庭成员共用，不受影响")
            say("   （如确需一并删除，请加 --include-shared）")
        }
    }

    if limit > 0 && limit < assets.count {
        say("⚠ --limit \(limit)：本次只处理前 \(limit) 个（按拍摄时间从旧到新）")
        assets = Array(assets.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }.prefix(limit))
    }

    // 预览统计
    var totalBytes: Int64 = 0
    var dates: [Date] = []
    for a in assets {
        if let e = entryByUUID[a.localIdentifier] {
            totalBytes += e.fileSize ?? 0
            if let d = parseISO(e.creationDate) { dates.append(d) }
        }
    }
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm"
    let range = dates.isEmpty ? "?" : "\(df.string(from: dates.min()!)) ～ \(df.string(from: dates.max()!))"
    say("\n即将从相册删除 \(assets.count) 个已导出视频:")
    say("  总大小: \(humanSize(totalBytes))（约占 iCloud \(humanSize(totalBytes))）")
    say("  拍摄时间范围: \(range)")

    say("""
    \n⚠ 删除说明:
    - 将同步删除到所有登录同一 Apple ID 的设备（iPhone/iPad）
    - 删除后进入相册"最近删除"，30 天内可恢复
    - 必须手动清空"最近删除"，iCloud 空间才真正释放
    - 导出文件不受影响，仍在 \(dir.path)
    - 想找回: videovault import <目录> 即可按原日期全部导回
    """)

    var previewFields: [String: Any] = [
        "deleteCount": assets.count,
        "deleteBytes": Int(totalBytes),
        "sharedCount": sharedAssets.count,
        "sharedBytes": Int(sharedBytes),
        "notFound": notFound,
        "notVideo": notVideo,
        "includeShared": includeShared,
        "confirm": confirm,
        "dir": dir.path,
        "dateRange": dates.isEmpty ? "" : range,
    ]
    if let s = dates.min() { previewFields["minDate"] = isoString(s) }
    if let e = dates.max() { previewFields["maxDate"] = isoString(e) }
    emit("purgePreview", previewFields)

    guard confirm else {
        say("预览模式，未删除。确认执行请加 --confirm")
        return
    }

    // 分批删除，避免大批量变更超时/内存压力
    let batch = 100
    var deleted = 0
    let started = Date()
    var idx = 0
    while idx < assets.count {
        let chunk = Array(assets[idx ..< min(idx + batch, assets.count)])
        autoreleasepool {
            do {
                try PHPhotoLibrary.shared().performChangesAndWait {
                    PHAssetChangeRequest.deleteAssets(chunk as NSArray)
                }
                deleted += chunk.count
                sayPartial("  已删除 \(deleted)/\(assets.count) 个…\r")
                emit("purgeProgress", ["deleted": deleted, "total": assets.count])
            } catch {
                say("\n本批 \(chunk.count) 个删除失败: \(error.localizedDescription)")
                var fields: [String: Any] = ["error": error.localizedDescription,
                                             "failedBatch": chunk.count,
                                             "deleted": deleted,
                                             "total": assets.count]
                if let code = photosErrorCode(error) { fields["photosError"] = code }
                emit("purgeError", fields)
            }
        }
        idx += batch
        Thread.sleep(forTimeInterval: 0.5)
    }
    say("\n删除完成: \(deleted)/\(assets.count) 个已进入\"最近删除\"（30 天内可恢复）")
    say("耗时 \(Int(Date().timeIntervalSince(started))) 秒")
    say("\n下一步: 打开相册 App → 最近删除 → 清空，iCloud 空间即释放")
    emit("purgeSummary", ["deleted": deleted, "total": assets.count,
                          "seconds": Int(Date().timeIntervalSince(started))])
}

/// 判断资产是否属于 iCloud 共享图库（非"共享相簿"）
/// PhotoKit 公开 API 无此能力，使用私有属性 participatesInLibraryScope。
/// 该属性在所有已测试资产上均可用；不可用时保守返回 false（不误跳）。
func isInSharedLibrary(_ a: PHAsset) -> Bool {
    let sel = NSSelectorFromString("participatesInLibraryScope")
    guard a.responds(to: sel) else { return false }
    return (a.value(forKey: "participatesInLibraryScope") as? NSNumber)?.boolValue ?? false
}
