import Foundation
import CryptoKit
import Photos

// MARK: - 清单条目（manifest.jsonl 中的一行）

struct ManifestEntry: Codable {
    var uuid: String              // 照片图库中的资产 localIdentifier
    var filename: String          // 原始文件名
    var exportedFile: String      // 导出后的实际文件名
    var creationDate: String      // 拍摄日期（ISO8601，含时区）
    var modificationDate: String? // 修改日期
    var duration: Double          // 时长（秒）
    var favorite: Bool            // 是否收藏
    var latitude: Double?
    var longitude: Double?
    var altitude: Double?
    var version: String           // "original"（原片）或 "edited"（编辑后的当前版本）
    var fileSize: Int64?
    var sha256: String?
    var albums: [String]          // 所属个人相册
}

struct ImportedRecord: Codable {
    var uuid: String              // manifest 里的 uuid（导出时的资产 id）
    var localIdentifier: String   // 导入后新资产的 id
    var importedAt: String
    var filename: String
}

// MARK: - 日期工具

private let isoFmt: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
}()

private let isoFmtFrac: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

func isoString(_ d: Date) -> String { isoFmt.string(from: d) }

func parseISO(_ s: String) -> Date? {
    isoFmtFrac.date(from: s) ?? isoFmt.date(from: s)
}

/// 解析 YYYY-MM-DD 日期，isEnd 为 true 时取当天 23:59:59
func parseDay(_ s: String, isEnd: Bool = false) -> Date? {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    f.timeZone = .current
    guard let d = f.date(from: s) else { return nil }
    guard isEnd else { return d }
    // 用 Calendar 推进一天再减 1 秒，跨夏令时切换日也不会算成 23:59:58 或次日 00:59:58
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    let start = cal.startOfDay(for: d)
    guard let nextDay = cal.date(byAdding: .day, value: 1, to: start) else { return nil }
    return nextDay.addingTimeInterval(-1)
}

// MARK: - 文件工具

func setFileDates(_ url: URL, creation: Date, modified: Date?) -> Bool {
    let fm = FileManager.default
    do {
        let attrs: [FileAttributeKey: Any] = [
            .creationDate: creation,
            .modificationDate: modified ?? creation,
        ]
        try fm.setAttributes(attrs, ofItemAtPath: url.path)
        return true
    } catch {
        return false
    }
}

func sha256(of url: URL) -> String? {
    guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? fh.close() }
    var hasher = SHA256()
    while true {
        guard let chunk = try? fh.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
        hasher.update(data: chunk)
    }
    return hasher.finalize().compactMap { String(format: "%02x", $0) }.joined()
}

func humanSize(_ bytes: Int64) -> String {
    let kb = Double(bytes) / 1024
    if kb < 1024 { return String(format: "%.1f KB", kb) }
    let mb = kb / 1024
    if mb < 1024 { return String(format: "%.1f MB", mb) }
    return String(format: "%.2f GB", mb / 1024)
}

func sanitizeFilename(_ name: String) -> String {
    let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
    let cleaned = name.components(separatedBy: bad).joined(separator: "_")
    return cleaned.isEmpty ? "video.mov" : cleaned
}

/// PHAssetResource 的文件大小（未公开属性，经 KVC 读取，失败返回 nil）
func resourceFileSize(_ r: PHAssetResource) -> Int64? {
    (r.value(forKey: "fileSize") as? NSNumber)?.int64Value
}

// MARK: - 通用输出

func errPrint(_ msg: String) {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
}

func fail(_ msg: String) -> Never {
    errPrint("错误: \(msg)")
    emitError(msg)
    exit(1)
}

// MARK: - 照片访问授权

func authorize() {
    var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    emit("auth", ["status": statusString(status)])
    if status == .authorized || status == .limited { return }
    say("当前授权状态: \(statusString(status))")
    if status != .notDetermined {
        fail("照片访问已被拒绝。请到 系统设置 > 隐私与安全性 > 照片，为运行本程序的应用勾选\"允许完整访问\"，然后重新运行")
    }
    say("等待照片访问授权…（请在弹窗中点\"允许\"）")
    let sem = DispatchSemaphore(value: 0)
    PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in sem.signal() }
    sem.wait()
    status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard status == .authorized || status == .limited else {
        emit("auth", ["status": statusString(status)])
        fail("未获得照片访问权限（\(statusString(status))）。可到 系统设置 > 隐私与安全性 > 照片 中开启，或运行 `tccutil reset Photos` 后重试")
    }
    emit("auth", ["status": statusString(status)])
}

func statusString(_ s: PHAuthorizationStatus) -> String {
    switch s {
    case .notDetermined: return "未询问(notDetermined)"
    case .denied: return "已拒绝(denied)"
    case .restricted: return "受系统限制(restricted)"
    case .limited: return "有限访问(limited)"
    case .authorized: return "已授权(authorized)"
    @unknown default: return "未知(\(s.rawValue))"
    }
}

// MARK: - 资产查询

/// 拉取全部视频（含 iCloud 已卸载的），按拍摄日期升序
func fetchVideos(album: String?) -> PHFetchResult<PHAsset> {
    let opts = PHFetchOptions()
    opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
    opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
    opts.includeHiddenAssets = true

    if let album = album {
        guard let col = findAlbum(named: album) else {
            fail("找不到相册「\(album)」，现有相册:\n\(allAlbumNames().joined(separator: "、"))")
        }
        return PHAsset.fetchAssets(in: col, options: opts)
    }
    return PHAsset.fetchAssets(with: PHAssetMediaType.video, options: opts)
}

func allAlbumNames() -> [String] {
    let cols = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
    var names: [String] = []
    cols.enumerateObjects { c, _, _ in
        if let t = c.localizedTitle { names.append(t) }
    }
    return names
}

func findAlbum(named name: String) -> PHAssetCollection? {
    let cols = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
    var found: PHAssetCollection?
    cols.enumerateObjects { c, _, stop in
        if c.localizedTitle?.lowercased() == name.lowercased() {
            found = c
            stop.pointee = true
        }
    }
    return found
}

/// 预加载「资产 id -> 所属相册名」映射（导出时记录到清单）
func albumMembershipMap() -> [String: [String]] {
    var map: [String: [String]] = [:]
    let cols = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .any, options: nil)
    let opts = PHFetchOptions()
    opts.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
    cols.enumerateObjects { col, _, _ in
        autoreleasepool {
            let assets = PHAsset.fetchAssets(in: col, options: opts)
            let title = col.localizedTitle ?? ""
            assets.enumerateObjects { a, _, _ in
                map[a.localIdentifier, default: []].append(title)
            }
        }
    }
    return map
}
