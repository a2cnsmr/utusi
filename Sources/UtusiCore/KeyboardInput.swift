import AppKit
import Carbon.HIToolbox

/// キーボード配列を考慮した、文字とキーコードの対応
public enum KeyLayout {
    /// 今の英数配列で、そのキーが出す文字
    public static func character(for keyCode: UInt16, command: Bool = false) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes {
            UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, keyCode, UInt16(kUCKeyActionDown),
                           command ? UInt32(cmdKey >> 8) : 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: chars, count: length)
    }

    /// ⌘V として働くキー。Dvorak などの配列でも正しく送るために探す
    public static var pasteKeyCode: CGKeyCode {
        (0..<UInt16(128)).first { character(for: $0, command: true)?.lowercased() == "v" } ?? CGKeyCode(kVK_ANSI_V)
    }
}

/// 機能検索の間だけ英数入力にする
public final class InputSourceSwitcher {
    private var saved: TISInputSource?

    public init() {}

    public func useASCII() {
        guard saved == nil, let ascii = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue() else { return }
        saved = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        TISSelectInputSource(ascii)
    }

    public func restore() {
        if let saved { TISSelectInputSource(saved) }
        saved = nil
    }
}
