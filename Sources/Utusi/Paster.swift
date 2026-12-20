import AppKit
import ApplicationServices

/// 呼び出し元のアプリへ ⌘V を送る（SPEC 4.5）
enum Paster {
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// macOS の許可の案内を出す
    static func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openSystemSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    /// 内容は先にクリップボードへ書き込んでおく。送れない時はコピーだけになる。
    /// `change` は書き込んだ時の番号。変わっていたら、別の内容をペーストしないよう送らない
    static func paste(into caller: NSRunningApplication?, change: Int) {
        guard isAllowed else {
            Toast.show("コピーしました（自動でペーストするには、アクセシビリティの許可が必要です）")
            return
        }
        // パネルが閉じて、呼び出し元の入力欄にキー入力が戻るのを待つ
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard NSPasteboard.general.changeCount == change else {
                Toast.show("クリップボードが書き換えられたため、ペーストしませんでした")
                return
            }
            guard let caller, !caller.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == caller.processIdentifier else {
                Toast.show("コピーしました")
                return
            }
            let source = CGEventSource(stateID: .combinedSessionState)
            let key = KeyLayout.pasteKeyCode
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
        }
    }
}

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
