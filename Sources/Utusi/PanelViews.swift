import AppKit

/// 他のアプリを最前面にしたまま、キー入力を受けるパネル
final class KeyPanel: NSPanel {
    /// true を返すと、そのキーはここで処理済みになる
    var onKeyDown: (NSEvent) -> Bool = { _ in false }
    var onCommandKey: (NSEvent) -> Bool = { _ in false }

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown(event) { return }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, onCommandKey(event) { return true }
        // 最前面のアプリではないので、編集のショートカットは自分で割り当てる
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let action: String? = switch (flags, event.charactersIgnoringModifiers?.lowercased()) {
        case (.command, "x"): "cut:"
        case (.command, "c"): "copy:"
        case (.command, "v"): "paste:"
        case (.command, "a"): "selectAll:"
        case (.command, "z"): "undo:"
        case ([.command, .shift], "z"): "redo:"
        default: nil
        }
        if let action, NSApp.sendAction(Selector((action)), to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// 一覧の1行
struct PanelRow {
    enum Icon {
        case symbol(String)
        /// 一覧に出す時に読み込む
        case image(() -> Data?)
    }
    let id: Int64
    let icon: Icon
    let title: String
    let detail: String
    let action: () -> Void
}

/// 入力欄にカーソルを置いたままでも、選択中の行をはっきり見せる
final class SelectionRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { isSelected ? .emphasized : .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.selectedContentBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
}

final class RowView: NSTableCellView {
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 14)
        title.lineBreakMode = .byTruncatingTail
        title.maximumNumberOfLines = 1
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.maximumNumberOfLines = 1
        detail.setContentHuggingPriority(.required, for: .horizontal)
        detail.setContentCompressionResistancePriority(.init(400), for: .horizontal)
        icon.contentTintColor = .secondaryLabelColor
        icon.imageScaling = .scaleProportionallyUpOrDown
        for v in [icon, title, detail] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        textField = title
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 48),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 12),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
            detail.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.45),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            let selected = backgroundStyle == .emphasized
            title.textColor = selected ? .alternateSelectedControlTextColor : .labelColor
            let sub: NSColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : .secondaryLabelColor
            detail.textColor = sub
            icon.contentTintColor = sub
        }
    }

    func show(_ row: PanelRow) {
        title.stringValue = row.title
        detail.stringValue = row.detail
        switch row.icon {
        case .symbol(let name):
            icon.imageScaling = .scaleNone
            icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        case .image(let load):
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.image = load().flatMap(NSImage.init(data:))
        }
    }
}

/// スニペットの登録・編集欄
final class SnippetEditor: NSView, NSTextFieldDelegate, NSTextViewDelegate {
    var onCancel: () -> Void = {}
    let name = NSTextField()
    let body: NSTextView
    private let scroll: NSScrollView

    init() {
        scroll = NSTextView.scrollableTextView()
        body = scroll.documentView as! NSTextView
        super.init(frame: .zero)
        name.placeholderString = "名前"
        name.font = .systemFont(ofSize: 18)
        name.delegate = self
        body.delegate = self
        body.isRichText = false
        body.allowsUndo = true
        body.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        body.textContainerInset = NSSize(width: 6, height: 8)
        // 定型文が勝手に書き換わらないようにする
        body.isAutomaticQuoteSubstitutionEnabled = false
        body.isAutomaticDashSubstitutionEnabled = false
        body.isAutomaticTextReplacementEnabled = false
        body.isAutomaticSpellingCorrectionEnabled = false
        body.setAccessibilityLabel("本文")
        scroll.borderType = .bezelBorder
        let label = NSTextField(labelWithString: "本文")
        label.textColor = .secondaryLabelColor
        for v in [name, label, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            name.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            label.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func fill(name: String, body: String) {
        self.name.stringValue = name
        self.body.string = body
        self.body.undoManager?.removeAllActions()
    }

    // 変換中の Enter / Esc は入力メソッドが処理するので、ここには来ない
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            window?.makeFirstResponder(body)
        case #selector(NSResponder.cancelOperation(_:)): onCancel()
        default: return false
        }
        return true
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertBacktab(_:)): window?.makeFirstResponder(name)
        case #selector(NSResponder.cancelOperation(_:)), #selector(NSStandardKeyBindingResponding.complete(_:)): onCancel()
        default: return false
        }
        return true
    }
}
