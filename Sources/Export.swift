import Foundation
import Photos
import CoreLocation

// MARK: - list 命令：概览视频占用情况

struct ListOptions {
    var album: String?
}

func cmdList(_ o: ListOptions) {
    authorize()
    let fetch = fetchVideos(album: o.album)
    let total = fetch.count

    var byYear: [Int: (count: Int, size: Int64, secs: Double)] = [:]
    var allSize: Int64 = 0
    var allSecs: Double = 0
    var minDate: Date?
    var maxDate: Date?
    let albums = albumMembershipMap()

    fetch.enumerateObjects { asset, _, _ in
        if let d = asset.creationDate {
            minDate = min(minDate ?? d, d)
            maxDate = max(maxDate ?? d, d)
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            let year = cal.component(.year, from: d)
            let res = PHAssetResource.assetResources(for: asset)
                .first { $0.type == .video } ?? PHAssetResource.assetResources(for: asset).first
            let size = res.flatMap { resourceFileSize($0) } ?? 0
            let cur = byYear[year] ?? (0, 0, 0)
            byYear[year] = (cur.count + 1, cur.size + size, cur.secs + asset.duration)
            allSize += size
            allSecs += asset.duration
        }
    }

    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm"
    say("视频总数: \(total) 个" + (o.album.map { "（相册「\($0)」）" } ?? ""))
    if let s = minDate, let e = maxDate {
        say("拍摄日期范围: \(df.string(from: s)) ~ \(df.string(from: e))")
    }
    say("总大小约: \(humanSize(allSize))，总时长约: \(Int(allSecs / 60)) 分钟\n")
    say("按年份分布:")
    for year in byYear.keys.sorted() {
        let v = byYear[year]!
        say("  \(year) 年: \(v.count) 个, \(humanSize(v.size))")
    }
    let orphan = fetch.objects(at: IndexSet(integersIn: 0..<min(total, fetch.count)))
        .filter { albums[$0.localIdentifier] == nil }.count
    if orphan > 0 && o.album == nil {
        say("\n其中 \(orphan) 个不在任何个人相册中（仍会全部导出）")
    }

    var fields: [String: Any] = [
        "total": total,
        "bytes": Int(allSize),
        "seconds": Int(allSecs),
        "orphans": orphan,
        "years": byYear.keys.sorted().map { y -> [String: Any] in
            let v = byYear[y]!
            return ["year": y, "count": v.count, "bytes": Int(v.size)]
        },
    ]
    if let album = o.album { fields["album"] = album }
    if let s = minDate { fields["minDate"] = isoString(s) }
    if let e = maxDate { fields["maxDate"] = isoString(e) }
    emit("list", fields)
}

// MARK: - export 命令

struct ExportOptions {
    var outDir: URL
    var album: String?
    var from: Date?
    var to: Date?
    var favoritesOnly = false
    var limit = 0
    var excludeDays = 0               // 排除最近 N 天内拍摄的视频（0 = 不排除）
    var version: String = "current"   // current = 编辑后的当前版本（无编辑则原片）; original = 始终原片
    var noDedup = false               // 允许重复导出（忽略已有清单记录）
}

func cmdExport(_ o: ExportOptions) {
    authorize()

    let fm = FileManager.default
    do { try fm.createDirectory(at: o.outDir, withIntermediateDirectories: true) } catch {
        fail("无法创建输出目录: \(error.localizedDescription)")
    }

    let manifestPath = o.outDir.appendingPathComponent("manifest.jsonl")
    var doneUUIDs = Set<String>()
    if !o.noDedup, let data = try? String(contentsOf: manifestPath, encoding: .utf8) {
        for line in data.split(separator: "\n") {
            if let d = line.data(using: .utf8),
               let e = try? JSONDecoder().decode(ManifestEntry.self, from: d) {
                doneUUIDs.insert(e.uuid)
            }
        }
    }

    let fetch = fetchVideos(album: o.album)
    let albums = albumMembershipMap()

    // 先筛选并统计
    let recentCutoff: Date? = o.excludeDays > 0 ? Date().addingTimeInterval(-Double(o.excludeDays) * 86400) : nil
    var excludedRecent = 0
    var targets: [PHAsset] = []
    fetch.enumerateObjects { asset, _, _ in
        if let f = o.from, let d = asset.creationDate, d < f { return }
        if let t = o.to, let d = asset.creationDate, d > t { return }
        if o.favoritesOnly && !asset.isFavorite { return }
        if let cutoff = recentCutoff, let d = asset.creationDate, d >= cutoff {
            excludedRecent += 1
            return
        }
        targets.append(asset)
    }
    let pending = targets.filter { !doneUUIDs.contains($0.localIdentifier) }
    let skipped = targets.count - pending.count

    if o.excludeDays > 0 {
        let df2 = DateFormatter()
        df2.dateFormat = "yyyy-MM-dd"
        say("已排除最近 \(o.excludeDays) 天（\(df2.string(from: recentCutoff!)) 起）拍摄的 \(excludedRecent) 个视频")
    }
    say("共 \(targets.count) 个视频匹配条件，已导出 \(skipped) 个（断点续传跳过），本次待导出 \(pending.count) 个")
    emit("exportPlan", [
        "targets": targets.count,
        "skipped": skipped,
        "pending": pending.count,
        "excludedRecent": excludedRecent,
        "excludeDays": o.excludeDays,
        "manifest": manifestPath.path,
        "outDir": o.outDir.path,
        "batchSize": 150,
    ])
    if pending.isEmpty {
        say("清单位置: \(manifestPath.path)")
        emit("exportSummary", ["ok": 0, "failed": 0, "bytes": 0, "seconds": 0,
                               "pendingAtStart": 0, "restart": false, "complete": true])
        return
    }

    var mfHandleOpt = FileHandle(forWritingAtPath: manifestPath.path)
    if mfHandleOpt == nil {
        _ = fm.createFile(atPath: manifestPath.path, contents: nil)
        mfHandleOpt = FileHandle(forWritingAtPath: manifestPath.path)
    }
    guard let mfHandle = mfHandleOpt else {
        fail("无法写入清单文件 \(manifestPath.path)")
    }
    defer { try? mfHandle.close() }
    _ = mfHandle.seekToEndOfFile()

    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    var okCount = 0
    var failCount = 0
    var totalBytes: Int64 = 0
    var sessionExported = 0
    let sessionBatch = 150   // 每批主动退出，让调度器重启进程以释放 PhotoKit 内存缓存
    let started = Date()

    for (idx, asset) in pending.enumerated() {
        if o.limit > 0 && okCount >= o.limit { break }
        autoreleasepool {
            let dateStr = asset.creationDate.map { df.string(from: $0) } ?? "?"
            let name = PHAssetResource.assetResources(for: asset).first?.filename ?? "?"
            sayPartial("[\(idx + 1)/\(pending.count)] \(name)  \(dateStr)  …")

            do {
                let entry = try exportOne(asset, o: o, albums: albums, mfHandle: mfHandle)
                okCount += 1
                sessionExported += 1
                totalBytes += entry.fileSize ?? 0
                say(" 完成（\(humanSize(entry.fileSize ?? 0))）")
                emit("item", [
                    "index": idx + 1,
                    "total": pending.count,
                    "file": name,
                    "date": entry.creationDate,
                    "status": "ok",
                    "size": Int(entry.fileSize ?? 0),
                    "version": entry.version,
                    "exportedFile": entry.exportedFile,
                ])
            } catch {
                failCount += 1
                say(" 失败: \(error.localizedDescription)")
                var fields: [String: Any] = [
                    "index": idx + 1,
                    "total": pending.count,
                    "file": name,
                    "status": "fail",
                    "error": error.localizedDescription,
                ]
                if let code = photosErrorCode(error) { fields["photosError"] = code }
                emit("item", fields)
            }
        }
        Thread.sleep(forTimeInterval: 1)  // 给照片守护进程一点清理时间
        if sessionExported >= sessionBatch {
            say("\n本批 \(sessionExported) 个完成，进程自动重启以释放内存（调度器会立即续传）")
            emit("batchDone", ["exported": sessionExported, "batchSize": sessionBatch, "total": pending.count])
            break
        }
    }

    let elapsed = Date().timeIntervalSince(started)
    say("\n导出完成: 成功 \(okCount) 个，失败 \(failCount) 个，共 \(humanSize(totalBytes))，耗时 \(Int(elapsed)) 秒")
    say("清单位置: \(manifestPath.path)")
    if failCount > 0 { errPrint("有失败项，可重新运行同一命令自动续传") }
    emit("exportSummary", [
        "ok": okCount,
        "failed": failCount,
        "bytes": Int(totalBytes),
        "seconds": Int(elapsed),
        "pendingAtStart": pending.count,
        "restart": sessionExported >= sessionBatch,
        "complete": okCount + failCount >= pending.count || sessionExported >= sessionBatch,
    ])
}

func exportOne(_ asset: PHAsset, o: ExportOptions, albums: [String: [String]], mfHandle: FileHandle) throws -> ManifestEntry {
    let resources = PHAssetResource.assetResources(for: asset)
    let originalRes = resources.first { $0.type == .video }
    let editedRes = resources.first { $0.type == .fullSizeVideo }
    guard originalRes != nil || editedRes != nil else { throw VaultError.noVideoResource }

    // 候选资源及其版本标记，按优先级排列
    var candidates: [(PHAssetResource, String)] = []
    if o.version == "original" {
        if let r = originalRes { candidates.append((r, "original")) }
        if let r = editedRes { candidates.append((r, "edited")) }
    } else {
        if let r = editedRes { candidates.append((r, "edited")) }
        if let r = originalRes { candidates.append((r, "original")) }
    }

    // 逐个候选尝试导出，失败则自动回退（编辑版取不到时退回原片）
    var lastError: Error = VaultError.noVideoResource
    for (res, ver) in candidates {
        do {
            return try writeOne(res, version: ver, asset: asset, o: o, albums: albums, mfHandle: mfHandle)
        } catch {
            lastError = error
            if candidates.count > 1 {
                sayPartial("\n  \(ver) 版本导出失败，尝试回退…")
            }
        }
    }
    throw lastError
}

private func writeOne(_ chosen: PHAssetResource, version: String, asset: PHAsset, o: ExportOptions,
                      albums: [String: [String]], mfHandle: FileHandle) throws -> ManifestEntry {

    // 目标文件名：优先原始文件名，冲突时加 uuid 前缀，仍冲突则追加序号
    let baseName = sanitizeFilename(chosen.filename ?? "video.mov")
    var outURL = o.outDir.appendingPathComponent(baseName)
    if fmFileExists(outURL) {
        let uid = String(asset.localIdentifier.prefix(8))
        outURL = o.outDir.appendingPathComponent("\(uid)-\(baseName)")
        var n = 2
        while fmFileExists(outURL) {
            outURL = o.outDir.appendingPathComponent("\(uid)-\(n)-\(baseName)")
            n += 1
        }
    }
    let outFileURL = outURL

    // 写出文件（支持 iCloud 按需下载，失败自动重试 3 次）
    let ropts = PHAssetResourceRequestOptions()
    ropts.isNetworkAccessAllowed = true
    // 注意：progressHandler 在后台线程回调，不做任何 I/O 或打印，避免干扰请求
    var lastProgressPct = -1
    ropts.progressHandler = { p in lastProgressPct = Int(p * 100) }
    var lastError: Error?
    for attempt in 0..<3 {
        let sem = DispatchSemaphore(value: 0)
        var writeError: Error?
        PHAssetResourceManager.default().writeData(for: chosen, toFile: outURL, options: ropts) { err in
            writeError = err
            sem.signal()
        }
        sem.wait()
        if writeError == nil { lastError = nil; break }
        lastError = writeError
        if attempt < 2 {
            try? FileManager.default.removeItem(at: outURL)  // 清掉写了一半的文件
            Thread.sleep(forTimeInterval: attempt == 0 ? 5 : 15)
            sayPartial("\n  下载失败(进度\(lastProgressPct)%)，重试 \(attempt + 1)/2 …")
            lastProgressPct = -1
        }
    }
    if let e = lastError {
        // 彻底失败：删除可能残留的损坏/半截文件，避免污染目录
        try? FileManager.default.removeItem(at: outURL)
        throw e
    }

    // 把拍摄日期写进文件属性（清单丢失时的兜底）
    let creation = asset.creationDate ?? Date()
    _ = setFileDates(outURL, creation: creation, modified: asset.modificationDate)

    let fileSize = ((try? FileManager.default.attributesOfItem(atPath: outFileURL.path))?[.size] as? NSNumber)?.int64Value
    var entry = ManifestEntry(
        uuid: asset.localIdentifier,
        filename: chosen.filename ?? baseName,
        exportedFile: outURL.lastPathComponent,
        creationDate: isoString(creation),
        modificationDate: asset.modificationDate.map(isoString),
        duration: asset.duration,
        favorite: asset.isFavorite,
        latitude: nil, longitude: nil, altitude: nil,
        version: version,
        fileSize: fileSize,
        sha256: sha256(of: outURL),
        albums: albums[asset.localIdentifier] ?? []
    )
    if let loc = asset.location, loc.coordinate.latitude != 0 || loc.coordinate.longitude != 0 {
        entry.latitude = loc.coordinate.latitude
        entry.longitude = loc.coordinate.longitude
        entry.altitude = loc.altitude
    }

    let line = (try? JSONEncoder().encode(entry)) ?? Data()
    mfHandle.write(line)
    mfHandle.write("\n".data(using: .utf8)!)
    // 立即同步到磁盘，避免进程意外退出时丢失清单记录
    mfHandle.synchronizeFile()
    return entry
}

enum VaultError: Error, LocalizedError {
    case noVideoResource
    var errorDescription: String? {
        switch self {
        case .noVideoResource: return "找不到视频资源"
        }
    }
}

func fmFileExists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
}
