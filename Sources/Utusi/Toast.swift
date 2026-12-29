import AppKit
import UtusiCore

/// 画面下に短く出すお知らせ。操作の邪魔をしない
enum Toast {
    private static var panel: NSPanel?

    static func show(_ message: String) {
        panel?.orderOut(nil)
        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.sizeToFit()
        let size = NSSize(width: label.frame.width + 40, height: label.frame.height + 24)
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = size.height / 2
        label.setFrameOrigin(NSPoint(x: 20, y: 12))
        background.addSubview(label)
        p.contentView = background
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let f = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + 80))
        }
        p.orderFrontRegardless()
        panel = p
        NSAccessibility.post(element: p, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            p.orderOut(nil)
            if panel === p { panel = nil }
        }
    }
}

extension Toast {
    /// ペーストできなかった時だけ知らせる
    static func show(_ outcome: Paster.Outcome) {
        switch outcome {
        case .pasted: break
        case .notAllowed: show("コピーしました（自動でペーストするには、アクセシビリティの許可が必要です）")
        case .clipboardChanged: show("クリップボードが書き換えられたため、ペーストしませんでした")
        case .callerUnavailable: show("コピーしました")
        }
    }
}
