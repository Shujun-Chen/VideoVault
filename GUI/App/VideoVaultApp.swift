import SwiftUI
import AppKit

@main
struct VideoVaultApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup("VideoVault") {
            MainWindow(model: model)
                .frame(minWidth: 940, minHeight: 640)
                .background(WindowAccessor { window in
                    delegate.model = model
                    delegate.guard.attach(to: window)
                })
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appInfo) {
                Button("检查照片权限") {
                    Task { await model.checkPhotoAccess(requestIfNeeded: true) }
                }
            }
        }
    }
}

/// 拿到承载 SwiftUI 内容的 NSWindow，用于安装关闭拦截
struct WindowAccessor: NSViewRepresentable {
    var onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            if let window = view.window { onResolve(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window { onResolve(window) }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    lazy var `guard` = WindowCloseGuard(model: AppModel.shared)

    /// 关掉最后一个窗口并不自动退出：有任务时窗口只是最小化，
    /// 任务结束后用户再关窗口才真正退出。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = model, model.isBusy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "\(model.runningKind?.rawValue ?? "任务")仍在运行"
        alert.informativeText = "现在退出会中断当前任务。已完成的条目都已写入清单，下次重新开始会自动续传。要退出吗？"
        alert.addButton(withTitle: "继续运行")
        alert.addButton(withTitle: "中断并退出")
        alert.alertStyle = .warning
        if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        model.cancelCurrentTask()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 兜底：确保 GUI 退出时不会把 CLI 子进程留成孤儿
        model?.cancelCurrentTask()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    /// 从 Dock 或 Cmd-Tab 回到 App 时，把最小化的窗口带回来
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.canBecomeMain {
                window.deminiaturize(nil)
                window.makeKeyAndOrderFront(nil)
                break
            }
        }
        return true
    }
}
