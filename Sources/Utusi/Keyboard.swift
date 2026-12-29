import AppKit
import Carbon.HIToolbox
import UtusiCore

/// 呼び出しショートカット
struct HotKey: Codable, Equatable {
    var keyCode: UInt32
    /// Carbon の修飾キー
    var modifiers: UInt32

    static let initial = HotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(shiftKey | optionKey))

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// 文字入力の邪魔にならないよう、⌘ ⌃ ⌥ のどれかを含む組み合わせだけを受け付ける
    init?(event: NSEvent) {
        let flags = event.modifierFlags
        guard !flags.intersection([.command, .control, .option]).isEmpty else { return nil }
        var m = 0
        if flags.contains(.command) { m |= cmdKey }
        if flags.contains(.control) { m |= controlKey }
        if flags.contains(.option) { m |= optionKey }
        if flags.contains(.shift) { m |= shiftKey }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(m))
    }

    var label: String {
        let m = Int(modifiers)
        let symbols = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return symbols.filter { m & $0.0 != 0 }.map(\.1).joined() + keyName
    }

    private static let names: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    ]
    private var keyName: String {
        Self.names[Int(keyCode)] ?? KeyLayout.character(for: UInt16(keyCode))?.uppercased() ?? "Key \(keyCode)"
    }

    /// macOS のショートカット（入力ソースの切り替えや Spotlight など）で使われているか
    var isUsedBySystem: Bool {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr,
              let keys = list?.takeRetainedValue() as? [[String: Any]] else { return false }
        return keys.contains {
            $0[kHISymbolicHotKeyEnabled] as? Bool == true
                && $0[kHISymbolicHotKeyCode] as? Int == Int(keyCode)
                && $0[kHISymbolicHotKeyModifiers] as? Int == Int(modifiers)
        }
    }
}

/// グローバルショートカットの登録。キー入力の監視はしない
final class HotKeyCenter {
    var onPress: () -> Void = {}
    private var ref: EventHotKeyRef?

    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, user in
            Unmanaged<HotKeyCenter>.fromOpaque(user!).takeUnretainedValue().onPress()
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    func register(_ key: HotKey) -> Bool {
        unregister()
        return RegisterEventHotKey(key.keyCode, key.modifiers, EventHotKeyID(signature: 0x5554_5553, id: 1),
                                   GetApplicationEventTarget(), 0, &ref) == noErr
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}
