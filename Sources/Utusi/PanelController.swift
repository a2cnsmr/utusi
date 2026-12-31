import AppKit
import Carbon.HIToolbox
import UtusiCore

/// ショートカットで開くパネル（SPEC 4.2〜4.4）
final class PanelController: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    enum Screen { case root, snippets, history, editor }

    /// 編集中のスニペット
    private struct Draft {
        var id: Int64?
        var name: String
        var body: String
        var returnTo: Screen
    }

    let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 420),
                         styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
    /// ⌘, が押された時。パネルは先に閉じる
    var onOpenSettings: () -> Void = {}
    private let store: Store
    private let monitor: ClipboardMonitor
    private let inputSource = InputSourceSwitcher()

    private let field = NSTextField()
    private let table = NSTableView()
    private let list = NSView()
    private let empty = NSTextField(labelWithString: "")
    private let footer = NSTextField(labelWithString: "")
    private let editor = SnippetEditor()

    private(set) var screen = Screen.root
    private var rows: [PanelRow] = []
    private var draft: Draft?
    /// 下端に出している確認。Enter で実行、Esc でやめる
    private(set) var confirmation: (() -> Void)?
    private var message: String?
    private var caller: NSRunningApplication?

    init(store: Store, monitor: ClipboardMonitor) {
        self.store = store
        self.monitor = monitor
        super.init()
        setUpPanel()
        setUpViews()
        editor.onCancel = { [weak self] in self?.cancelEditing() }
        monitor.onChange = { [weak self] in
            guard let self, panel.isVisible, screen == .history else { return }
            reload(keepSelection: true)
        }
    }

    // MARK: 開閉

    var isEditing: Bool { panel.isVisible && screen == .editor && isDirty }

    /// ショートカットが押された時
    func toggle() {
        if !panel.isVisible { open() }
        else if screen == .editor { panel.isKeyWindow ? cancelEditing() : focusEditor() }
        else { close() }
    }

    func open() {
        if panel.isVisible {
            if screen == .editor { focusEditor() }
            return
        }
        let front = NSWorkspace.shared.frontmostApplication
        caller = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        show(.root)
        place()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func close() {
        inputSource.restore()
        confirmation = nil
        draft = nil
        panel.orderOut(nil)
    }

    /// 外をクリックしたら閉じる。編集中は入力内容を失わないよう残す
    func windowDidResignKey(_ notification: Notification) {
        if panel.isVisible, screen != .editor { close() }
    }

    /// マウスのある画面の、中央より少し上に出す
    private func place() {
        let mouse = NSEvent.mouseLocation
        guard let f = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + (f.height - size.height) * 0.62))
    }

    // MARK: 画面

    func show(_ next: Screen) {
        screen = next
        confirmation = nil
        message = nil
        next == .root ? inputSource.useASCII() : inputSource.restore()
        field.isHidden = next == .editor
        list.isHidden = next == .editor
        editor.isHidden = next != .editor
        guard next != .editor else { updateFooter(); return }
        draft = nil
        field.stringValue = ""
        field.placeholderString = switch next {
        case .root: "Search commands"
        case .snippets: "Search snippets"
        case .history, .editor: "Search clipboard history"
        }
        reload()
        panel.makeFirstResponder(field)
    }

    /// `keepSelection` は、操作していない間に一覧が変わった時に使う。選んでいた項目が消えたら、選択を外す。
    /// 別の項目に移すと、続けて押した Enter で、選んでいない内容をペーストしてしまう
    private func reload(keepSelection: Bool = false) {
        let keepsSelection = keepSelection && !rows.isEmpty
        let selected = selectedRow?.id
        let query = field.stringValue
        do {
            switch screen {
            case .root: rows = commands.filter { matches(query, in: $0.title) }
            case .snippets: rows = try store.snippets(matching: query).map(row)
            case .history: rows = try store.history(matching: query).map(row)
            case .editor: return
            }
        } catch {
            rows = []
            message = "データを読み込めませんでした"
        }
        table.reloadData()
        if let i = keepsSelection ? rows.firstIndex(where: { $0.id == selected }) : rows.indices.first {
            table.selectRowIndexes([i], byExtendingSelection: false)
            table.scrollRowToVisible(i)
        } else {
            table.deselectAll(nil)
        }
        empty.isHidden = !rows.isEmpty
        empty.stringValue = if !query.isEmpty { "見つかりません" }
            else if screen == .snippets { "スニペットはまだありません" }
            else { "履歴はまだありません" }
        updateFooter()
    }

    private var commands: [PanelRow] {
        [
            PanelRow(id: 1, icon: .symbol("text.magnifyingglass"), title: "Search Snippets", detail: "スニペットを検索") { [weak self] in
                self?.show(.snippets)
            },
            PanelRow(id: 2, icon: .symbol("square.and.pencil"), title: "Create Snippet", detail: "スニペットを登録") { [weak self] in
                self?.edit(Draft(id: nil, name: "", body: "", returnTo: .root))
            },
            PanelRow(id: 3, icon: .symbol("clock.arrow.circlepath"), title: "Clipboard History", detail: "クリップボードの履歴") { [weak self] in
                self?.show(.history)
            },
        ]
    }

    private func row(_ s: Snippet) -> PanelRow {
        PanelRow(id: s.id, icon: .symbol("text.quote"), title: s.name, detail: Self.oneLine(s.body)) { [weak self] in
            self?.pasteSnippet(s)
        }
    }

    private func row(_ h: HistoryItem) -> PanelRow {
        let date = h.date.formatted(.relative(presentation: .named))
        let action: () -> Void = { [weak self] in self?.pasteHistory(h.id) }
        switch h.kind {
        case .text(let preview):
            return PanelRow(id: h.id, icon: .symbol("doc.plaintext"), title: Self.oneLine(preview), detail: date, action: action)
        case .image(let w, let hgt):
            return PanelRow(id: h.id, icon: .image { [store] in try? store.thumbnail(ofHistory: h.id) }, title: "画像 \(w) × \(hgt)", detail: date, action: action)
        }
    }

    private static func oneLine(_ s: String) -> String {
        s.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    var selectedRow: PanelRow? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    private func updateFooter() {
        footer.textColor = confirmation == nil ? .secondaryLabelColor : .systemRed
        if let message { footer.stringValue = message; return }
        if screen != .editor, selectedRow == nil, !rows.isEmpty {
            footer.stringValue = "選んでいた項目がなくなりました。↑↓ で選び直してください　esc 戻る"
            return
        }
        footer.stringValue = switch screen {
        case .root: "↑↓ 選択　↩ 決定　⌘, 設定　esc 閉じる"
        case .snippets: "↩ ペースト　⌘E 編集　⌘⌫ 削除　esc 戻る"
        case .history: monitor.notice ?? "↩ ペースト　⌘S スニペットに登録　⌘⌫ 削除　esc 戻る"
        case .editor: "⌘↩ 保存　esc 取り消し"
        }
    }

    private func say(_ text: String) {
        message = text
        updateFooter()
    }

    private func confirm(_ text: String, _ action: @escaping () -> Void) {
        confirmation = action
        say(text)
    }

    private func dismissConfirmation() {
        guard confirmation != nil else { return }
        confirmation = nil
        message = nil
        updateFooter()
    }

    // MARK: ペースト

    private func pasteHistory(_ id: Int64) {
        do {
            let content = try store.content(ofHistory: id)
            try store.moveToTop(historyID: id)
            paste(content)
        } catch {
            reload(keepSelection: true)
            say("この履歴は利用できません")
        }
    }

    private func pasteSnippet(_ s: Snippet) {
        paste(.text(TextClip(plain: s.body))) { [store] in
            // 並び順のためだけの記録なので、失敗してもペーストは続ける
            try? store.markSnippetUsed(id: s.id)
        }
    }

    private func paste(_ content: ClipContent, onWritten: () -> Void = {}) {
        let written = monitor.write(content)
        guard written.isComplete else {
            say("クリップボードに書き込めませんでした。もう一度お試しください")
            return
        }
        onWritten()
        let target = caller
        close()
        Paster.paste(into: target, change: written.changeCount) { Toast.show($0) }
    }

    // MARK: 削除

    private func deleteSelected() {
        guard let row = selectedRow else { return }
        switch screen {
        case .snippets:
            confirm("「\(row.title.prefix(20))」を削除しますか？　↩ 削除　esc やめる") { [weak self] in
                self?.delete { try self?.store.deleteSnippet(id: row.id) }
            }
        case .history: delete { try store.deleteHistory(id: row.id) }
        case .root, .editor: break
        }
    }

    private func delete(_ body: () throws -> Void) {
        let index = table.selectedRow
        do {
            try body()
            message = nil
            reload()
            let next = min(index, rows.count - 1)
            if next >= 0 {
                table.selectRowIndexes([next], byExtendingSelection: false)
                table.scrollRowToVisible(next)
            }
        } catch {
            say("削除できませんでした")
        }
    }

    // MARK: 編集

    private func edit(_ new: Draft) {
        show(.editor)
        draft = new
        editor.fill(name: new.name, body: new.body)
        panel.makeFirstResponder(editor.name)
    }

    private func editSelectedSnippet() {
        guard let id = selectedRow?.id, let s = try? store.snippets().first(where: { $0.id == id }) else { return }
        edit(Draft(id: s.id, name: s.name, body: s.body, returnTo: .snippets))
    }

    private func createFromSelectedHistory() {
        guard let id = selectedRow?.id else { return }
        guard case .text(let clip)? = try? store.content(ofHistory: id) else {
            say("スニペットに登録できるのはテキストだけです")
            return
        }
        edit(Draft(id: nil, name: "", body: clip.plain, returnTo: .history))
    }

    private var isDirty: Bool {
        guard let draft else { return false }
        return editor.name.stringValue != draft.name || editor.body.string != draft.body
    }

    private func focusEditor() { panel.makeKeyAndOrderFront(nil) }

    private func save() {
        guard let draft else { return }
        let name = editor.name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = editor.body.string
        guard !name.isEmpty else {
            panel.makeFirstResponder(editor.name)
            return say("名前を入力してください")
        }
        guard !body.allSatisfy(\.isWhitespace) else {
            panel.makeFirstResponder(editor.body)
            return say("本文を入力してください")
        }
        do {
            if let id = draft.id { try store.updateSnippet(Snippet(id: id, name: name, body: body)) }
            else { try store.addSnippet(name: name, body: body) }
            show(draft.returnTo)
            say("「\(name.prefix(20))」を保存しました")
        } catch {
            say("保存できませんでした")
        }
    }

    private func cancelEditing() {
        let back = draft?.returnTo ?? .root
        discardChanges { [weak self] in self?.show(back) }
    }

    private func openSettings() {
        discardChanges { [weak self] in
            self?.close()
            self?.onOpenSettings()
        }
    }

    /// 保存していない変更があれば、確認してから進む
    private func discardChanges(then action: @escaping () -> Void) {
        guard screen == .editor, isDirty else { return action() }
        confirm("変更を破棄しますか？　↩ 破棄　esc 編集に戻る", action)
    }

    // MARK: キー操作

    /// 確認を出している間は、Enter と Esc だけを受け付ける
    private func handleConfirmation(_ event: NSEvent) -> Bool {
        guard let action = confirmation else { return false }
        switch Int(event.keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if event.isARepeat { break }
            dismissConfirmation()
            action()
        case kVK_Escape: dismissConfirmation()
        default: break
        }
        return true
    }

    private func handleCommandKey(_ event: NSEvent) -> Bool {
        if confirmation != nil { return true }
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return false }
        // 日本語変換中は、入力メソッドに任せる
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        // 押し続けた時に、確認のない履歴が続けて消えないようにする
        if event.isARepeat, screen != .editor, Int(event.keyCode) == kVK_Delete { return true }
        let key = event.charactersIgnoringModifiers?.lowercased()
        switch (screen, Int(event.keyCode), key) {
        case (_, _, ","): openSettings()
        case (.editor, kVK_Return, _), (.editor, kVK_ANSI_KeypadEnter, _): save()
        case (.snippets, kVK_Delete, _), (.history, kVK_Delete, _): deleteSelected()
        case (.snippets, _, "e"): editSelectedSnippet()
        case (.history, _, "s"): createFromSelectedHistory()
        default: return false
        }
        return true
    }

    func controlTextDidChange(_ obj: Notification) {
        message = nil
        reload()
    }

    // 変換中の Enter / Esc は入力メソッドが処理するので、ここには来ない
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.insertNewline(_:)): selectedRow?.action()
        case #selector(NSResponder.cancelOperation(_:)): screen == .root ? close() : show(.root)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
        default: return false
        }
        return true
    }

    private func move(_ step: Int) {
        guard !rows.isEmpty else { return }
        let i = min(max(table.selectedRow + step, 0), rows.count - 1)
        table.selectRowIndexes([i], byExtendingSelection: false)
        table.scrollRowToVisible(i)
    }

    @objc private func doubleClicked() {
        dismissConfirmation()
        if rows.indices.contains(table.clickedRow) { rows[table.clickedRow].action() }
    }

    // MARK: 一覧

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let view = tableView.makeView(withIdentifier: id, owner: nil) as? RowView ?? RowView()
        view.identifier = id
        view.show(rows[row])
        return view
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SelectionRowView() }

    func tableViewSelectionDidChange(_ notification: Notification) {
        dismissConfirmation()
        updateFooter()
    }

    // MARK: 組み立て

    private func setUpPanel() {
        panel.title = "utusi"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self
        panel.onKeyDown = { [weak self] in self?.handleConfirmation($0) ?? false }
        panel.onCommandKey = { [weak self] in self?.handleCommandKey($0) ?? false }
    }

    private func setUpViews() {
        field.font = .systemFont(ofSize: 22)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self

        table.addTableColumn(NSTableColumn(identifier: .init("main")))
        table.headerView = nil
        table.rowHeight = 40
        table.style = .fullWidth
        table.backgroundColor = .clear
        table.refusesFirstResponder = true
        table.allowsEmptySelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        empty.textColor = .secondaryLabelColor
        footer.font = .systemFont(ofSize: 12)
        footer.lineBreakMode = .byTruncatingTail
        footer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        panel.contentView = background
        let line = NSBox(), bottomLine = NSBox()
        line.boxType = .separator
        bottomLine.boxType = .separator
        func add(_ views: [NSView], to parent: NSView) {
            for v in views {
                v.translatesAutoresizingMaskIntoConstraints = false
                parent.addSubview(v)
            }
        }
        add([line, scroll, empty], to: list)
        add([field, list, editor, bottomLine, footer], to: background)
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: background.topAnchor, constant: 18),
            field.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20),
            field.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -20),
            list.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 14),
            list.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: bottomLine.topAnchor),
            line.topAnchor.constraint(equalTo: list.topAnchor),
            line.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: list.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: list.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: list.centerYAnchor),
            editor.topAnchor.constraint(equalTo: background.topAnchor, constant: 16),
            editor.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            editor.bottomAnchor.constraint(equalTo: bottomLine.topAnchor),
            bottomLine.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            bottomLine.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 20),
            footer.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -10),
        ])
    }

    /// 表示の確認用（DebugSnapshot）
    func editForSnapshot(name: String, body: String) {
        edit(Draft(id: nil, name: "", body: "", returnTo: .root))
        editor.name.stringValue = name
        editor.body.string = body
    }
    func deleteForSnapshot() { deleteSelected() }
}
