import AppKit
import SwiftUI
import UtusiCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let settings = Settings()
    private let hotKeys = HotKeyCenter()
    private let focus = AppFocus()
    private var store: Store!
    private var monitor: ClipboardMonitor!
    private var panel: PanelController!
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var unlockWindow: NSWindow?
    private var protection: Protection!
    private var checkingForUpdates = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            store = try Store(directory: Self.dataDirectory())
        } catch {
            return failToOpen(error)
        }
        protection = Protection(store: store)
        monitor = ClipboardMonitor(store: store, isPaused: { [settings] in settings.isPaused }, excludedApps: { [settings] in settings.excludedApps })
        panel = PanelController(store: store, monitor: monitor)
        panel.onOpenSettings = { [weak self] in self?.openSettings(nil) }
        NSApp.mainMenu = Self.mainMenu()
        setUpStatusItem()
        hotKeys.onPress = { [weak self] in
            guard let self, canUseData() else { return }
            panel.toggle()
        }
        if !isLocked { monitor.start() }
        if !settings.didExplainAccessibility, !Paster.isAllowed { explainAccessibility() }
        settings.didExplainAccessibility = true
        if !hotKeys.register(settings.hotKey) { warnHotKey() }
        if isLocked { showUnlock() }
    }

    // MARK: ロック

    private var isLocked: Bool { protection.state == .locked }

    /// ロック中なら入力画面を出す。暗号化の処理中は何もしない
    private func canUseData() -> Bool {
        guard store != nil else { return false }
        if isLocked {
            showUnlock()
            return false
        }
        return !protection.isBusy
    }

    private func showUnlock() {
        if unlockWindow == nil {
            let view = UnlockView(protection: protection, onUnlock: { [weak self] in
                guard let self else { return }
                monitor.start()
                updateStatusIcon()
                unlockWindow?.close()
            }, onLater: { [weak self] in self?.unlockWindow?.close() })
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "utusi"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            unlockWindow = window
        }
        AppFocus.take()
        unlockWindow?.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard panel?.isEditing == true else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "編集中のスニペットがあります"
        alert.informativeText = "終了すると、保存していない変更は失われます。"
        alert.addButton(withTitle: "編集に戻る")
        alert.addButton(withTitle: "破棄して終了")
        AppFocus.take()
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { panel?.close() }

    /// もう一度開いた時は、設定を出す
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(nil)
        return false
    }

    /// 開発版は別の場所に保存し、配布版のデータと混ざらないようにする
    private static func dataDirectory() throws -> URL {
        let name = Bundle.main.bundleIdentifier == "local.utusi.app" ? "utusi" : "utusi-dev"
        return try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    // MARK: メニュー

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        updateStatusIcon()
    }

    private func updateStatusIcon() {
        statusItem.button?.image = isLocked
            ? NSImage(systemSymbolName: "lock.doc", accessibilityDescription: "utusi（ロック中）")
            : NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "utusi")
        statusItem.button?.appearsDisabled = settings.isPaused
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, key: String = "") {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
        }
        if isLocked { add("ロックを解除…", #selector(openPanel(_:))) }
        else { add("パネルを開く（\(settings.hotKey.label)）", #selector(openPanel(_:))) }
        add(settings.isPaused ? "記録を再開" : "記録を一時停止", #selector(togglePause(_:)))
        if !Paster.isAllowed { add("自動ペーストを許可…", #selector(allowPaste(_:))) }
        menu.addItem(.separator())
        add("設定…", #selector(openSettings(_:)), key: ",")
        add("アップデートを確認…", #selector(checkForUpdates(_:)))
        menu.items.last?.isEnabled = !checkingForUpdates
        menu.addItem(.separator())
        menu.addItem(withTitle: "utusi を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    /// 設定画面などで、編集のショートカットを使えるようにする
    private static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let edit = NSMenu(title: "編集")
        edit.addItem(withTitle: "カット", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "ペースト", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "すべてを選択", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenu(title: "ウィンドウ")
        window.addItem(withTitle: "閉じる", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for menu in [NSMenu(title: "utusi"), edit, window] {
            let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            item.submenu = menu
            main.addItem(item)
        }
        return main
    }

    @objc private func openPanel(_ sender: Any?) {
        if canUseData() { panel.open() }
    }

    @objc private func togglePause(_ sender: Any?) {
        settings.isPaused.toggle()
        updateStatusIcon()
    }

    @objc private func allowPaste(_ sender: Any?) { explainAccessibility() }

    // MARK: 設定

    @objc private func openSettings(_ sender: Any?) {
        guard canUseData() || protection?.isBusy == true else { return }
        if settingsWindow == nil {
            let view = SettingsView(
                settings: settings,
                changeHotKey: { [weak self] in self?.changeHotKey($0) ?? false },
                suspendHotKey: { [weak self] suspend in
                    guard let self else { return }
                    if suspend { hotKeys.unregister() } else { _ = hotKeys.register(settings.hotKey) }
                },
                deleteAllHistory: { [weak self] in try self?.monitor.deleteAllHistory() },
                store: store, protection: protection)
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "utusi の設定"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settingsWindow = window
        }
        AppFocus.take()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // 次に開いた時に、入力の途中の内容を残さない
        if notification.object as? NSWindow === unlockWindow { unlockWindow = nil }
        // キーの入力待ちのまま閉じても、ショートカットを元に戻す
        settingsWindow?.makeFirstResponder(nil)
        focus.giveBack()
    }

    private func changeHotKey(_ key: HotKey) -> Bool {
        guard hotKeys.register(key) else {
            _ = hotKeys.register(settings.hotKey)
            return false
        }
        settings.hotKey = key
        return true
    }

    // MARK: お知らせ

    private func explainAccessibility() {
        let alert = NSAlert()
        alert.messageText = "自動でペーストするには、許可が必要です"
        alert.informativeText = """
            utusi は、選んだ内容を作業中のアプリへペーストするために ⌘V を送ります。\
            これには「アクセシビリティ」の許可が必要です。

            許可しない場合も、内容はコピーされるので、自分で ⌘V を押してペーストできます。
            """
        alert.addButton(withTitle: "許可に進む")
        alert.addButton(withTitle: "あとで")
        AppFocus.take()
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Paster.requestPermission()
        Paster.openSystemSettings()
    }

    private func warnHotKey() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "\(settings.hotKey.label) を登録できませんでした"
        alert.informativeText = "ほかのアプリが使っている可能性があります。設定で別のキーを選んでください。"
        alert.addButton(withTitle: "設定を開く")
        alert.addButton(withTitle: "閉じる")
        AppFocus.take()
        if alert.runModal() == .alertFirstButtonReturn { openSettings(nil) }
    }

    private func failToOpen(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "データを開けませんでした"
        if case StoreError.newerSchema = error {
            alert.informativeText = "新しいバージョンの utusi で作られたデータです。最新の utusi をお使いください。"
        } else {
            alert.informativeText = "保存されているデータは変更していません。utusi を終了します。"
        }
        AppFocus.take()
        alert.runModal()
        NSApp.terminate(nil)
    }

    @objc private func checkForUpdates(_ sender: Any?) {
        guard !checkingForUpdates else { return }
        checkingForUpdates = true
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        Task { @MainActor in
            defer { checkingForUpdates = false }
            let alert = NSAlert()
            do {
                switch try await UpdateChecker.check(current: current) {
                case .newer(let latest):
                    alert.messageText = "新しいバージョン \(latest.version) があります"
                    alert.informativeText = "今のバージョンは \(current ?? "?") です。リリースのページからダウンロードできます。"
                    alert.addButton(withTitle: "リリースのページを開く")
                    alert.addButton(withTitle: "閉じる")
                    AppFocus.take()
                    if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(latest.pageURL) }
                    return
                case .upToDate:
                    alert.messageText = "最新のバージョンです"
                    alert.informativeText = "今のバージョンは \(current ?? "?") です。"
                case .noRelease:
                    alert.messageText = "公開中の正式版はまだありません"
                    alert.informativeText = "今のバージョンは \(current ?? "?") です。"
                }
            } catch {
                alert.alertStyle = .warning
                alert.messageText = "アップデートを確認できませんでした"
                alert.informativeText = "ネットワークの接続を確かめて、もう一度お試しください。"
            }
            AppFocus.take()
            alert.runModal()
        }
    }
}
