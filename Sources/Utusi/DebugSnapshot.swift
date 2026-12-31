#if DEBUG
import AppKit
import SwiftUI
import UtusiCore

/// 開発用: `Utusi --snapshot <フォルダ>` で、見本のデータを入れた各画面を PNG にする。
/// 実際の保存先とクリップボードには触らない
enum DebugSnapshot {
    static func run(to directory: URL) throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("utusi-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try Store(directory: temp)
        let defaults = UserDefaults(suiteName: "utusi-snapshot")!
        let settings = Settings(defaults: defaults)
        let monitor = ClipboardMonitor(store: store, isPaused: { [settings] in settings.isPaused }, excludedApps: { [settings] in settings.excludedApps })
        let panel = PanelController(store: store, monitor: monitor)

        func save(_ view: NSView, _ name: String) throws {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent(name + ".png"))
        }
        let content = panel.panel.contentView!
        panel.show(.snippets)
        try save(content, "snippets-empty")
        try store.addSnippet(name: "メールの書き出し", body: "お世話になっております。\n先日の件について、ご連絡いたします。よろしくお願いいたします。")
        try store.addSnippet(name: "git: 直前のコミットを修正", body: "git commit --amend --no-edit")
        try store.addSnippet(name: "とても長い名前のスニペットがどのように省略されるかを確かめるための見本です", body: "短い本文")
        let image = NSImage(size: NSSize(width: 320, height: 120), flipped: false) { r in
            NSGradient(starting: .systemTeal, ending: .systemPink)!.draw(in: r, angle: 20)
            return true
        }
        _ = try store.addText(TextClip(plain: "1行目\n  2行目\n\t3行目"))
        _ = try store.addImage(image.tiffRepresentation!)
        _ = try store.addText(TextClip(plain: String(repeating: "長いテキストの見本 ", count: 40)))
        _ = try store.addText(TextClip(plain: "https://example.com/"))

        panel.show(.root)
        try save(content, "root")
        panel.show(.snippets)
        try save(content, "snippets")
        panel.deleteForSnapshot()
        try save(content, "snippets-delete")
        panel.show(.history)
        try save(content, "history")
        panel.editForSnapshot(name: "挨拶", body: "こんにちは。\n\"引用符\" -- そのまま")
        try save(content, "editor")
        panel.close()
        try checkKeys(panel, store, monitor, save)

        let protection = Protection(store: store)
        let host = NSHostingView(rootView: SettingsView(settings: settings, changeHotKey: { _ in true },
                                                        suspendHotKey: { _ in }, deleteAllHistory: {}, store: store, protection: protection))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 660), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        try save(host, "settings")
        for (name, view) in [
            ("unlock", AnyView(UnlockView(protection: protection, onUnlock: {}, onLater: {}))),
            ("password-on", AnyView(PasswordSheet(purpose: .turnOn, protection: protection, onDone: {}, onCancel: {}))),
            ("password-change", AnyView(PasswordSheet(purpose: .change, protection: protection, onDone: {}, onCancel: {}))),
            ("password-export", AnyView(PasswordSheet(purpose: .export, protection: protection, onDone: {}, onCancel: {}))),
        ] {
            let host = NSHostingView(rootView: view)
            window.setContentSize(host.fittingSize)
            window.contentView = host
            try save(host, name)
        }
    }

    /// キー操作の流れを確かめる。ペーストは実際のクリップボードに触るので行わない
    private static func checkKeys(_ controller: PanelController, _ store: Store, _ monitor: ClipboardMonitor,
                                  _ save: (NSView, String) throws -> Void) throws {
        let window = controller.panel
        func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: chars,
                                     charactersIgnoringModifiers: chars, isARepeat: isRepeat, keyCode: code)!
            if !(flags.contains(.command) && window.performKeyEquivalent(with: e)) { window.sendEvent(e) }
        }
        func type(_ text: String) { (window.firstResponder as! NSTextView).insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        let enter = { key(36, "\r") }, esc = { key(53, "\u{1b}") }, commandEnter = { key(36, "\r", .command) }
        let commandDelete = { key(51, "\u{7f}", .command) }
        func check(_ ok: Bool, _ what: String) {
            print(ok ? "ok   \(what)" : "FAIL \(what)")
            if !ok { exit(1) }
        }

        controller.show(.root)
        type("create")
        enter()
        check(controller.screen == .editor, "機能検索で絞り込み、Enter で登録画面を開く")
        commandEnter()
        check(controller.screen == .editor, "空のままでは保存しない")
        type("key check")
        enter()
        type("line 1")
        enter()
        type("line 2")
        esc()
        check(controller.screen == .editor && controller.confirmation != nil, "変更がある時の Esc は確認を出す")
        esc()
        check(controller.screen == .editor && controller.confirmation == nil, "確認をやめると編集に戻る")
        commandEnter()
        let saved = try store.snippets(matching: "key check")
        check(controller.screen == .root && saved.map(\.body) == ["line 1\nline 2"], "⌘Enter で改行を含めて保存する")

        enter()
        check(controller.screen == .snippets, "先頭の項目でスニペット検索を開く")
        type("key check")
        key(14, "e", .command)
        check(controller.screen == .editor, "⌘E で編集する")
        type("renamed")
        commandEnter()
        check(try controller.screen == .snippets && store.snippets(matching: "renamed").map(\.id) == saved.map(\.id), "同じスニペットを更新する")
        type("renamed")
        commandDelete()
        check(try store.snippets(matching: "renamed").count == 1, "⌘⌫ は確認するまで削除しない")
        enter()
        check(try store.snippets(matching: "renamed").isEmpty, "確認の Enter で削除する")
        esc()
        check(controller.screen == .root, "Esc で最初の画面に戻る")

        // 名前順では最後になるものを使ったことにして、一覧の先頭に出るかを見る
        let recent = try store.addSnippet(name: "んん recent", body: "x")
        check(try store.snippets().last?.id == recent, "使っていないスニペットは名前順に並ぶ")
        try store.markSnippetUsed(id: recent)
        controller.show(.snippets)
        commandDelete()
        enter()
        check(try !store.snippets().contains { $0.id == recent }, "最近使ったスニペットが一覧の先頭に出る")
        controller.show(.root)

        key(125, "\u{F701}", [.function, .numericPad])
        key(125, "\u{F701}", [.function, .numericPad])
        enter()
        check(controller.screen == .history, "↓ と Enter で履歴を開く")
        key(1, "s", .command)
        check(controller.screen == .editor, "⌘S で履歴からスニペットの登録に進む")
        esc()
        check(controller.screen == .history, "変更がなければ確認なしで履歴に戻る")
        let count = try store.history().count
        commandDelete()
        check(try store.history().count == count - 1, "⌘⌫ で履歴を1件削除する")
        for _ in 1...3 { key(51, "\u{7f}", .command, isRepeat: true) }
        check(try store.history().count == count - 1, "⌘⌫ を押し続けても、続けて削除しない")

        // 操作していない間に、選んでいた履歴が消える
        let down = { key(125, "\u{F701}", [.function, .numericPad]) }
        for i in 1...50 { _ = try store.addText(TextClip(plain: "item \(i)")) }
        controller.open()
        controller.show(.history)
        for _ in 1..<50 { down() }
        check(try controller.selectedRow?.id == store.history().last?.id, "一番古い履歴を選ぶ")
        _ = try store.addText(TextClip(plain: "item 51"))
        monitor.onChange()
        check(controller.selectedRow == nil, "選んでいた履歴が押し出されたら、別の履歴を選ばない")
        monitor.onChange()
        check(controller.selectedRow == nil, "選び直すまで、選択を外したままにする")
        try save(controller.panel.contentView!, "history-selection-lost")
        enter()
        check(controller.panel.isVisible, "選択がない時の Enter は無視する")
        down()
        let first = try store.history().first?.id
        check(controller.selectedRow?.id == first, "↓ で選び直せる")
        _ = try store.addText(TextClip(plain: "item 52"))
        monitor.onChange()
        check(controller.selectedRow?.id == first, "新しいコピーが入っても、選んでいた履歴を選び続ける")
        controller.close()

        var opened = 0
        controller.onOpenSettings = { opened += 1 }
        let comma = { key(43, ",", .command) }
        for screen in [PanelController.Screen.root, .snippets, .history] {
            controller.show(screen)
            comma()
        }
        check(opened == 3, "⌘, でどの画面からも設定を開く")
        controller.editForSnapshot(name: "", body: "")
        type("unsaved")
        comma()
        check(opened == 3 && controller.confirmation != nil, "編集中の ⌘, は、変更があれば確認を出す")
        esc()
        check(opened == 3 && controller.screen == .editor, "確認をやめると編集に戻り、設定は開かない")
        comma()
        enter()
        check(opened == 4, "破棄を選ぶと設定を開く")
        controller.close()

        // 読み込み前の確認に出す文
        let contents = try SnippetFile.read(Data(#"[{"name":"a","text":"{date}","keyword":"k"},{"name":"b","text":"b"},{"name":""}]"#.utf8))
        check(SnippetTransfer.notes(contents, new: [contents.entries[0]]).count == 4, "読み込まないものを、種類ごとに知らせる")
    }
}
#endif
