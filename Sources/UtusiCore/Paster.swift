import AppKit
import ApplicationServices

/// 呼び出し元のアプリへ ⌘V を送る（SPEC 4.5）
public enum Paster {
    public enum Outcome: Equatable, Sendable {
        /// ⌘V を送った。相手が受け取ったかは分からない
        case pasted
        /// アクセシビリティの許可がないので、コピーだけにした
        case notAllowed
        /// 書き込んだ後に、他のアプリがクリップボードを書き換えた
        case clipboardChanged
        /// 呼び出し元が終了したか、最前面にないので、コピーだけにした
        case callerUnavailable
    }

    public static var isAllowed: Bool { AXIsProcessTrusted() }

    /// macOS の許可の案内を出す
    public static func requestPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    public static func openSystemSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }

    /// 内容は先にクリップボードへ書き込んでおく。送れない時はコピーだけになる。
    /// `change` は書き込んだ時の番号。変わっていたら、別の内容をペーストしないよう送らない。
    /// 結果はメインスレッドで渡す
    public static func paste(into caller: NSRunningApplication?, change: Int, done: @escaping (Outcome) -> Void) {
        guard isAllowed else {
            done(.notAllowed)
            return
        }
        // パネルが閉じて、呼び出し元の入力欄にキー入力が戻るのを待つ
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            guard NSPasteboard.general.changeCount == change else {
                done(.clipboardChanged)
                return
            }
            guard let caller, !caller.isTerminated,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == caller.processIdentifier else {
                done(.callerUnavailable)
                return
            }
            let source = CGEventSource(stateID: .combinedSessionState)
            let key = KeyLayout.pasteKeyCode
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
            done(.pasted)
        }
    }
}
