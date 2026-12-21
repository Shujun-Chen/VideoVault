import Foundation
import Photos
import CoreLocation

// MARK: - import 命令：按清单导入并把日期精确写回相册

struct ImportOptions {
    var dir: URL
    var album: String?       // 指定导入目标相册（覆盖清单记录）
    var dryRun = false
    var limit = 0
}

func loadManifest(_ dir: URL) -> [ManifestEntry] {
    let path = dir.appendingPathComponent("manifest.jsonl")
    guard let data = try? String(contentsOf: path, encoding: .utf8) else {
        fail("找不到清单 \(path.path)")
    }
    var out: [ManifestEntry] = []
    for line in data.split(separator: "\n") {
        if let d = line.data(using: .utf8),
           let e = try? JSONDecoder().decode(ManifestEntry.self, from: d) {
            out.append(e)
        }
    }
    if out.isEmpty { fail("清单为空: \(path.path)") }
    return out
}

func loadImportedLog(_ dir: URL) -> [ImportedRecord] {
    let path = dir.appendingPathComponent("imported.log.jsonl")
    guard let data = try? String(contentsOf: path, encoding: .utf8) else { return [] }
    var out: [ImportedRecord] = []
    for line in data.split(separator: "\n") {
        if let d = line.data(using: .utf8),
           let r = try? JSONDecoder().decode(ImportedRecord.self, from: d) {
            out.append(r)
        }
    }
    return out
}

func appendRecord(_ r: ImportedRecord, to dir: URL) {
    let path = dir.appendingPathComponent("imported.log.jsonl")
    guard let line = try? JSONEncoder().encode(r), let nl = "\n".data(using: .utf8) else { return }
    if FileManager.default.fileExists(atPath: path.path),
       let fh = try? FileHandle(forWritingTo: path) {
        _ = fh.seekToEndOfFile()
        fh.write(line); fh.write(nl)
        try? fh.close()
    } else {
        _ = FileManager.default.createFile(atPath: path.path, contents: line + nl)
    }
}

func cmdImport(_ o: ImportOptions) {
    authorize()
    let entries = loadManifest(o.dir)
    let already = loadImportedLog(o.dir)
    let importedUUIDs = Set(already.map { $0.uuid })

    let pending = entries.filter { !importedUUIDs.contains($0.uuid) }
    say("清单共 \(entries.count) 个视频，已导入 \(entries.count - pending.count) 个，本次待导入 \(pending.count) 个")
    emit("importPlan", [
        "total": entries.count,
        "already": entries.count - pending.count,
        "pending": pending.count,
        "dryRun": o.dryRun,
        "dir": o.dir.path,
        "manifest": o.dir.appendingPathComponent("manifest.jsonl").path,
    ])
    if pending.isEmpty {
        say("全部已导入，无需操作")
        emit("importSummary", ["ok": 0, "mismatch": 0, "failed": 0, "seconds": 0, "pendingAtStart": 0, "complete": true])
        return
    }

    if o.dryRun {
        say("\n预览（未实际导入）:")
        for e in pending {
            let albums = o.album.map { [$0] } ?? e.albums
            say("  \(e.exportedFile)  拍摄时间 \(e.creationDate)  \(albums.isEmpty ? "" : "→ 相册: \(albums.joined(separator: "、"))")")
            emit("importPreviewItem", [
                "file": e.exportedFile,
                "date": e.creationDate,
                "albums": albums,
                "size": Int(e.fileSize ?? 0),
            ])
        }
        say("\n去掉 --dry-run 后执行导入")
        return
    }

    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm:ss"
    var ok = 0, failed = 0, mismatch = 0
    let started = Date()

    for (idx, e) in pending.enumerated() {
        if o.limit > 0 && ok >= o.limit { break }
        autoreleasepool {
            let fileURL = o.dir.appendingPathComponent(e.exportedFile)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                say("[\(idx + 1)/\(pending.count)] \(e.exportedFile)  文件缺失，跳过")
                emit("item", ["index": idx + 1, "total": pending.count, "file": e.exportedFile,
                              "status": "fail", "error": "文件缺失（导出文件不在目录中）"])
                failed += 1
                return
            }
            guard let creation = parseISO(e.creationDate) else {
                say("[\(idx + 1)/\(pending.count)] \(e.exportedFile)  清单日期无法解析，跳过")
                emit("item", ["index": idx + 1, "total": pending.count, "file": e.exportedFile,
                              "status": "fail", "error": "清单日期无法解析"])
                failed += 1
                return
            }

            let albumNames = o.album.map { [$0] } ?? e.albums
            var newID: String?
            var importError: NSError?

            do {
                try PHPhotoLibrary.shared().performChangesAndWait {
                    let req = PHAssetCreationRequest.forAsset()
                    req.creationDate = creation          // ★ 核心：直接把拍摄日期写进相册
                    req.isFavorite = e.favorite
                    if let lat = e.latitude, let lon = e.longitude {
                        req.location = CLLocation(
                            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                            altitude: e.altitude ?? 0,
                            horizontalAccuracy: 10, verticalAccuracy: 10,
                            timestamp: creation
                        )
                    }
                    let ropts = PHAssetResourceCreationOptions()
                    ropts.originalFilename = e.filename
                    let resType: PHAssetResourceType = isVideoFile(fileURL) ? .video : .photo
                    req.addResource(with: resType, fileURL: fileURL, options: ropts)

                    if let ph = req.placeholderForCreatedAsset {
                        newID = ph.localIdentifier
                        for name in albumNames {
                            addToAlbum(named: name, placeholder: ph)
                        }
                    }
                }
            } catch {
                importError = error as NSError
            }

            if let err = importError {
                say("[\(idx + 1)/\(pending.count)] \(e.exportedFile)  失败: \(err.localizedDescription)")
                var fields: [String: Any] = ["index": idx + 1, "total": pending.count,
                                             "file": e.exportedFile, "status": "fail",
                                             "error": err.localizedDescription]
                if err.domain == "PHPhotosErrorDomain" { fields["photosError"] = err.code }
                emit("item", fields)
                failed += 1
                return
            }

            // 导入后立刻核对相册里显示的日期
            var dateOK = false
            if let id = newID {
                let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
                if let shown = asset?.creationDate {
                    dateOK = abs(shown.timeIntervalSince(creation)) < 1.0
                }
                let record = ImportedRecord(
                    uuid: e.uuid,
                    localIdentifier: id,
                    importedAt: isoString(Date()),
                    filename: e.exportedFile
                )
                appendRecord(record, to: o.dir)
            }
            let expected = isoString(creation)
            if dateOK {
                ok += 1
                say("[\(idx + 1)/\(pending.count)] \(e.exportedFile)  ✓ 日期已恢复: \(df.string(from: creation))")
                emit("item", ["index": idx + 1, "total": pending.count, "file": e.exportedFile,
                              "status": "ok", "date": expected, "shown": expected])
            } else {
                mismatch += 1
                let shown = (newID.flatMap {
                    PHAsset.fetchAssets(withLocalIdentifiers: [$0], options: nil).firstObject
                })?.creationDate.map { df.string(from: $0) } ?? "?"
                say("[\(idx + 1)/\(pending.count)] \(e.exportedFile)  ⚠ 日期不一致（期望 \(df.string(from: creation))，实际 \(shown)）")
                emit("item", ["index": idx + 1, "total": pending.count, "file": e.exportedFile,
                              "status": "mismatch", "date": expected, "shown": shown])
            }
        }
        Thread.sleep(forTimeInterval: 1)
    }

    let elapsed = Int(Date().timeIntervalSince(started))
    say("\n导入完成: 成功 \(ok) 个，日期异常 \(mismatch) 个，失败 \(failed) 个，耗时 \(elapsed) 秒")
    if ok > 0 {
        say("已写入 \(o.dir.appendingPathComponent("imported.log.jsonl").path)")
        say("确认无误后，可用 `videovault delete \(o.dir.path) --confirm` 删除这些导入的测试/重复项，或自行在相册中删除")
    }
    emit("importSummary", [
        "ok": ok, "mismatch": mismatch, "failed": failed, "seconds": elapsed,
        "pendingAtStart": pending.count, "complete": ok + mismatch + failed >= pending.count,
    ])
}

/// 根据扩展名判断是否为视频文件
func isVideoFile(_ url: URL) -> Bool {
    let videoExts: Set<String> = ["mov", "mp4", "m4v", "avi", "mkv", "3gp", "mts", "m2ts", "webm", "mpg", "mpeg"]
    return videoExts.contains(url.pathExtension.lowercased())
}

/// 在当前 performChanges 事务内：找到或创建相册并加入资产
func addToAlbum(named name: String, placeholder: PHObjectPlaceholder) {
    if let existing = findAlbum(named: name) {
        PHAssetCollectionChangeRequest(for: existing)?.addAssets([placeholder] as NSArray)
    } else {
        let req = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name)
        req.addAssets([placeholder] as NSArray)
    }
}

// MARK: - verify 命令：核对已导入视频的日期

func cmdVerify(_ dir: URL) {
    authorize()
    let entries = loadManifest(dir)
    let log = loadImportedLog(dir)
    // 同一视频可能被删除后重新导入多次；核对应以最后一次导入的新资产为准。
    let byUUID = Dictionary(log.map { ($0.uuid, $0) }, uniquingKeysWith: { _, latest in latest })

    var checked = 0, good = 0, bad = 0
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm:ss"

    for e in entries {
        guard let rec = byUUID[e.uuid], let creation = parseISO(e.creationDate) else { continue }
        let asset = PHAsset.fetchAssets(withLocalIdentifiers: [rec.localIdentifier], options: nil).firstObject
        checked += 1
        if let shown = asset?.creationDate, abs(shown.timeIntervalSince(creation)) < 1.0 {
            good += 1
            emit("verifyItem", ["file": e.exportedFile, "status": "ok",
                                "expected": isoString(creation), "shown": isoString(shown)])
        } else {
            bad += 1
            let shown = asset?.creationDate.map { df.string(from: $0) } ?? "（已删除）"
            say("✗ \(e.exportedFile): 清单 \(df.string(from: creation)) / 相册 \(shown)")
            var fields: [String: Any] = ["file": e.exportedFile, "status": "bad",
                                         "expected": isoString(creation),
                                         "shownText": shown,
                                         "missing": asset == nil]
            if let s = asset?.creationDate { fields["shown"] = isoString(s) }
            emit("verifyItem", fields)
        }
    }
    say("\n核对完成: \(checked) 个中日期正确 \(good) 个，异常 \(bad) 个")
    emit("verifySummary", ["checked": checked, "good": good, "bad": bad])
}

// MARK: - delete 命令：清理通过 import 导入的测试/重复视频

func cmdDelete(_ dir: URL, confirm: Bool) {
    authorize()
    let log = loadImportedLog(dir)
    if log.isEmpty {
        say("imported.log.jsonl 为空，没有可删除的导入记录")
        emit("deletePreview", ["count": 0])
        return
    }

    let ids = log.map { $0.localIdentifier }
    let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm"
    say("以下 \(fetch.count) 个视频是通过本工具导入的（删除后可在相册\"最近删除\"恢复）:")
    fetch.enumerateObjects { a, _, _ in
        let d = a.creationDate.map { df.string(from: $0) } ?? "?"
        let name = PHAssetResource.assetResources(for: a).first?.filename ?? "?"
        say("  \(name)  拍摄时间 \(d)")
    }
    emit("deletePreview", ["count": fetch.count, "confirm": confirm])

    guard confirm else {
        say("\n预览模式，未删除。确认执行请加 --confirm")
        return
    }
    var assets: [PHAsset] = []
    fetch.enumerateObjects { a, _, _ in assets.append(a) }
    do {
        try PHPhotoLibrary.shared().performChangesAndWait {
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }
        say("已删除 \(assets.count) 个视频（可在\"最近删除\"中找回）")
        emit("deleteSummary", ["deleted": assets.count])
    } catch {
        fail("删除失败: \(error.localizedDescription)")
    }
}
