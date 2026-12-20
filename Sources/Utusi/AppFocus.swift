import AppKit

/// 設定などを出す時に utusi を前面にし、閉じたら直前のアプリに戻す
final class AppFocus {
    private var previous = NSWorkspace.shared.frontmostApplication
    private var observer: NSObjectProtocol?

    init() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if let app, app != .current { self?.previous = app }
        }
    }

    /// パネルは他のアプリを前面にしたまま開くので、引数のない activate() では macOS に断られる（SPEC 8）
    static func take() { NSApp.activate(ignoringOtherApps: true) }

    /// 他のアプリに切り替えた後なら、何もしない
    func giveBack() {
        guard NSApp.isActive, let previous, previous != .current, !previous.isTerminated else { return }
        previous.activate()
    }
}
