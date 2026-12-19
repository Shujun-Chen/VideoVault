import AppKit

/// 拦截窗口关闭：有后台任务时把窗口最小化而不是销毁，
/// 这样 App、CLI 子进程和界面状态都还在，用户随时能从 Dock 恢复。
///
/// 实现上给 NSWindow 装一个转发代理：只接管 windowShouldClose，
/// 其他所有窗口事件继续转发给 SwiftUI 原来的 delegate，避免破坏系统行为。
final class WindowCloseGuard: NSObject, NSWindowDelegate {
    private weak var original: NSWindowDelegate?
    weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func attach(to window: NSWindow) {
        guard !(window.delegate is WindowCloseGuard) else { return }
        original = window.delegate
        window.delegate = self
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let model = model, model.isBusy else {
            return original?.windowShouldClose?(sender) ?? true
        }
        sender.miniaturize(nil)
        model.showBanner("任务仍在运行，窗口已最小化（不是退出）。点击 Dock 图标可回到界面，或随时在界面上取消任务。",
                         kind: .warning)
        return false
    }

    // MARK: 其余窗口事件继续交给原 delegate

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return original?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if original?.responds(to: aSelector) ?? false { return original }
        return super.forwardingTarget(for: aSelector)
    }
}
