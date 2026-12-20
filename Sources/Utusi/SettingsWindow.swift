import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import UtusiCore

struct SettingsView: View {
    @ObservedObject var settings: Settings
    /// 登録できたら true
    let changeHotKey: (HotKey) -> Bool
    /// 入力の受付中は、今のショートカットを止める
    let suspendHotKey: (Bool) -> Void
    let deleteAllHistory: () throws -> Void
    let store: Store
    @ObservedObject var protection: Protection

    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var hotKeyMessage: String?
    @State private var loginMessage: String?
    @State private var historyMessage: String?
    @State private var snippetMessage: String?
    @State private var passwordPurpose: PasswordSheet.Purpose?
    @State private var protectionMessage: String?
    @State private var asksToDelete = false

    var body: some View {
        Form {
            Section {
                LabeledContent("呼び出しショートカット") {
                    HotKeyRecorder(hotKey: settings.hotKey, onStart: { suspendHotKey(true) },
                                   onEnd: { suspendHotKey(false) }, onRecord: record)
                        .frame(width: 180, height: 24)
                }
                if let hotKeyMessage { note(hotKeyMessage) }
                Toggle("ログイン時に起動", isOn: Binding(get: { opensAtLogin }, set: setLogin))
                if let loginMessage { note(loginMessage) }
            }
            Section("記録しないアプリ") {
                ForEach(settings.excludedApps, id: \.self) { id in
                    HStack {
                        Image(nsImage: Self.icon(id)).resizable().frame(width: 20, height: 20)
                        Text(Self.name(id))
                        Spacer()
                        Button("外す") { settings.excludedApps.removeAll { $0 == id } }
                    }
                }
                Button("アプリを追加…", action: addApps)
            }
            Section("保護") {
                Toggle("パスワードで保護", isOn: Binding(
                    get: { protection.state != .off },
                    set: { passwordPurpose = $0 ? .turnOn : .turnOff }))
                if protection.state != .off { Button("パスワードを変更…") { passwordPurpose = .change } }
                note(protectionMessage ?? "スニペットと履歴を暗号化し、起動した時にパスワードを求めます")
            }
            Section("スニペット") {
                HStack {
                    Button("読み込む…") { run(SnippetTransfer.importFile) }
                    Button("書き出す…") {
                        // 席を外した間に、他の人が書き出すのを防ぐ
                        if protection.state == .off { run(SnippetTransfer.exportFile) } else { passwordPurpose = .export }
                    }
                }
                note(snippetMessage ?? "name と text を持つ JSON 形式に対応しています")
            }
            Section("クリップボード履歴") {
                Button("履歴をすべて削除…", role: .destructive) { asksToDelete = true }
                if let historyMessage { note(historyMessage) }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 660)
        .sheet(item: $passwordPurpose) { purpose in
            PasswordSheet(purpose: purpose, protection: protection, onDone: { finish(purpose) }, onCancel: { passwordPurpose = nil })
        }
        .confirmationDialog("クリップボード履歴をすべて削除しますか？", isPresented: $asksToDelete) {
            Button("すべて削除", role: .destructive) {
                do {
                    try deleteAllHistory()
                    historyMessage = "削除しました"
                } catch {
                    historyMessage = "削除できませんでした"
                }
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("取り消せません。スニペットは削除されません。")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    private func finish(_ purpose: PasswordSheet.Purpose) {
        passwordPurpose = nil
        switch purpose {
        case .turnOn: protectionMessage = "保護をオンにしました"
        case .change: protectionMessage = "パスワードを変更しました"
        case .turnOff: protectionMessage = "保護をオフにしました"
        case .export:
            // 入力画面が閉じてから、保存先を選ぶ画面を出す
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { run(SnippetTransfer.exportFile) }
        }
    }

    /// 途中でやめた時は、前の表示のままにする
    private func run(_ transfer: (Store) -> String?) {
        if let result = transfer(store) { snippetMessage = result }
    }

    private func record(_ key: HotKey) {
        if key.isUsedBySystem {
            hotKeyMessage = "\(key.label) は macOS のショートカットで使われています。別のキーを選んでください"
        } else if changeHotKey(key) {
            hotKeyMessage = nil
        } else {
            hotKeyMessage = "\(key.label) は登録できませんでした。別のキーを選んでください"
        }
    }

    private func setLogin(_ on: Bool) {
        do {
            try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
            loginMessage = nil
        } catch {
            loginMessage = "変更できませんでした。システム設定の「ログイン項目」を確認してください"
        }
        let status = SMAppService.mainApp.status
        opensAtLogin = status == .enabled
        if status == .requiresApproval { loginMessage = "システム設定の「ログイン項目」で許可してください" }
    }

    private func addApps() {
        let open = NSOpenPanel()
        open.directoryURL = URL(fileURLWithPath: "/Applications")
        open.allowedContentTypes = [.application]
        open.allowsMultipleSelection = true
        guard open.runModal() == .OK else { return }
        let ids = open.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        settings.excludedApps += ids.filter { !settings.excludedApps.contains($0) }
    }

    private static func url(_ id: String) -> URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) }
    private static func name(_ id: String) -> String {
        url(id).map { FileManager.default.displayName(atPath: $0.path) } ?? id
    }
    private static func icon(_ id: String) -> NSImage {
        url(id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSWorkspace.shared.icon(for: .application)
    }
}

/// 押したキーをそのまま受け取るボタン
struct HotKeyRecorder: NSViewRepresentable {
    let hotKey: HotKey
    let onStart: () -> Void
    let onEnd: () -> Void
    let onRecord: (HotKey) -> Void

    func makeNSView(context: Context) -> RecorderButton { RecorderButton() }

    func updateNSView(_ view: RecorderButton, context: Context) {
        view.hotKey = hotKey
        view.onStart = onStart
        view.onEnd = onEnd
        view.onRecord = onRecord
        view.refresh()
    }

    final class RecorderButton: NSButton {
        var hotKey = HotKey.initial
        var onStart: () -> Void = {}
        var onEnd: () -> Void = {}
        var onRecord: (HotKey) -> Void = { _ in }
        private var isRecording = false

        init() {
            super.init(frame: .zero)
            bezelStyle = .rounded
            target = self
            action = #selector(start)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override var acceptsFirstResponder: Bool { true }

        func refresh() { title = isRecording ? "キーを押す（esc でやめる）" : hotKey.label }

        @objc private func start() {
            guard !isRecording, window?.makeFirstResponder(self) == true else { return }
            isRecording = true
            onStart()
            refresh()
        }

        private func stop() {
            guard isRecording else { return }
            isRecording = false
            onEnd()
            refresh()
        }

        override func resignFirstResponder() -> Bool {
            stop()
            return super.resignFirstResponder()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { stop() }
        }

        override func keyDown(with event: NSEvent) {
            if !handle(event) { super.keyDown(with: event) }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            handle(event) || super.performKeyEquivalent(with: event)
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard isRecording, event.type == .keyDown else { return false }
            if let key = HotKey(event: event) {
                stop()
                onRecord(key)
            } else if event.keyCode == 53 { // esc
                stop()
            } else {
                NSSound.beep()
            }
            return true
        }
    }
}
