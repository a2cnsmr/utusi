import SwiftUI
import UtusiCore

/// 「パスワードで保護」の状態を画面に伝える（SPEC 4.9）。時間のかかる処理は裏で行う
final class Protection: ObservableObject {
    @Published private(set) var state: ProtectionState
    @Published private(set) var isBusy = false
    private let store: Store

    init(store: Store) {
        self.store = store
        state = store.protection
    }

    /// 終わったらメインスレッドで結果を渡す
    func run<T>(_ work: @escaping (Store) throws -> T, then done: @escaping (Result<T, Error>) -> Void) {
        guard !isBusy else { return }
        isBusy = true
        DispatchQueue.global(qos: .userInitiated).async { [store] in
            let result = Result { try work(store) }
            DispatchQueue.main.async {
                self.isBusy = false
                self.state = store.protection
                done(result)
            }
        }
    }
}

/// 起動した時の、パスワードの入力
struct UnlockView: View {
    @ObservedObject var protection: Protection
    let onUnlock: () -> Void
    let onLater: () -> Void

    @State private var password = ""
    @State private var message: String?
    @State private var asksToErase = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("utusi はロックされています", systemImage: "lock.fill").font(.headline)
            Text("パスワードを入力するまで、スニペットと履歴は使えず、コピーした内容も記録しません。")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("パスワード", text: $password)
                .focused($isFocused)
                .onSubmit(unlock)
                .disabled(protection.isBusy)
            Text(message ?? " ").font(.callout).foregroundStyle(.red)
            HStack {
                Button("パスワードを忘れた場合…") { asksToErase = true }.buttonStyle(.link)
                Spacer()
                if protection.isBusy { ProgressView().controlSize(.small) }
                Button("あとで", action: onLater).keyboardShortcut(.cancelAction)
                Button("ロックを解除", action: unlock).keyboardShortcut(.defaultAction).disabled(password.isEmpty)
            }
            .disabled(protection.isBusy)
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { isFocused = true }
        .confirmationDialog("すべてのデータを消して、新しく始めますか？", isPresented: $asksToErase) {
            Button("すべて消して始める", role: .destructive, action: erase)
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("パスワードを忘れると、保存したデータは復元できません。スニペットと履歴をすべて削除し、保護をオフにします。取り消せません。")
        }
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        let entered = password
        protection.run({ try $0.unlock(password: entered) }) { result in
            password = ""
            switch result {
            case .success(true):
                message = nil
                onUnlock()
            case .success(false): message = "パスワードが違います"
            case .failure: message = "データを開けませんでした。データは変更していません"
            }
            isFocused = true
        }
    }

    private func erase() {
        password = ""
        protection.run({ try $0.eraseEverything() }) { result in
            if case .success = result { onUnlock() } else { message = "削除できませんでした" }
        }
    }
}

/// 設定から開く、パスワードの入力
struct PasswordSheet: View {
    enum Purpose: String, Identifiable {
        case turnOn, change, turnOff, export
        var id: String { rawValue }

        var title: String {
            switch self {
            case .turnOn: "パスワードで保護"
            case .change: "パスワードを変更"
            case .turnOff: "保護をオフにする"
            case .export: "スニペットを書き出す"
            }
        }
        var button: String {
            switch self {
            case .turnOn: "保護する"
            case .change: "変更する"
            case .turnOff: "オフにする"
            case .export: "続ける"
            }
        }
        var asksCurrent: Bool { self != .turnOn }
        var asksNew: Bool { self == .turnOn || self == .change }
    }

    let purpose: Purpose
    @ObservedObject var protection: Protection
    let onDone: () -> Void
    let onCancel: () -> Void

    @State private var current = ""
    @State private var new = ""
    @State private var again = ""
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(purpose.title).font(.headline)
            ForEach(notes, id: \.self) { note in
                Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if purpose.asksCurrent { SecureField("今のパスワード", text: $current) }
            if purpose.asksNew {
                SecureField("新しいパスワード（\(PasswordRule.minimumLength)文字以上）", text: $new)
                SecureField("新しいパスワード（確認）", text: $again)
            }
            Text(message ?? " ").font(.callout).foregroundStyle(.red)
            HStack {
                if protection.isBusy {
                    ProgressView().controlSize(.small)
                    Text("処理しています…").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("キャンセル", action: onCancel).keyboardShortcut(.cancelAction)
                Button(purpose.button, action: submit).keyboardShortcut(.defaultAction).disabled(!isFilled)
            }
        }
        .disabled(protection.isBusy)
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled(protection.isBusy)
    }

    private var notes: [String] {
        switch purpose {
        case .turnOn: [
            "スニペットと履歴をすべて暗号化します。utusi を起動するたびに、パスワードの入力が必要になります。",
            "⚠️ パスワードを忘れると、データは復元できません。パスワードマネージャーなどに保管してください。",
            "オンにする前のバックアップや、書き出したファイルは暗号化されません。",
        ]
        case .change: ["⚠️ 新しいパスワードを忘れると、データは復元できません。"]
        case .turnOff: ["スニペットと履歴を、暗号化していない形に戻します。"]
        case .export: ["書き出すファイルは暗号化されません。確認のため、パスワードを入力してください。"]
        }
    }

    private var isFilled: Bool { (!purpose.asksCurrent || !current.isEmpty) && (!purpose.asksNew || !new.isEmpty && !again.isEmpty) }

    private func submit() {
        guard isFilled else { return }
        if purpose.asksNew {
            guard PasswordRule.accepts(new) else { return message = "新しいパスワードは\(PasswordRule.minimumLength)文字以上にしてください" }
            guard new == again else { return message = "新しいパスワードが一致しません" }
        }
        message = nil
        let (purpose, current, new) = (purpose, current, new)
        protection.run({ store in
            if purpose.asksCurrent, try !store.verify(password: current) { return false }
            switch purpose {
            case .turnOn, .change: try store.protect(password: new)
            case .turnOff: try store.removeProtection()
            case .export: break
            }
            return true
        }) { result in
            switch result {
            case .success(true): onDone()
            case .success(false):
                self.current = ""
                message = "今のパスワードが違います"
            case .failure: message = "変更できませんでした。データは元のままです"
            }
        }
    }
}
