import Foundation
import Photos
import AppKit

/// GUI 自己申请照片权限：它作为 CLI 的父进程时，CLI 会继承这份 TCC 授权，
/// 从而不必再依赖「终端 App」的授权记录。
enum PhotoAccess {
    enum State: Equatable {
        case unknown
        case notDetermined
        case denied
        case restricted
        case limited
        case authorized(stateString: String)

        var isUsable: Bool {
            switch self {
            case .limited, .authorized: return true
            default: return false
            }
        }

        var title: String {
            switch self {
            case .unknown: return "未检查"
            case .notDetermined: return "尚未授权"
            case .denied: return "已被拒绝"
            case .restricted: return "受系统限制"
            case .limited: return "仅限选中的照片"
            case .authorized: return "已授权完整访问"
            }
        }
    }

    static func current() -> State {
        state(from: PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    static func request() async -> State {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: state(from: status))
            }
        }
    }

    private static func state(from status: PHAuthorizationStatus) -> State {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .limited: return .limited
        case .authorized: return .authorized(stateString: "authorized")
        @unknown default: return .unknown
        }
    }

    /// 打开 系统设置 › 隐私与安全性 › 照片
    static func openSystemSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Photos",
        ]
        for raw in urls {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) { return }
        }
    }
}
