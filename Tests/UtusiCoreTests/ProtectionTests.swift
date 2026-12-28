import Foundation
import Testing
@testable import UtusiCore

private let password = "correct horse battery"
private let secret = "SECRET-TEXT-0123456789"

extension TemporaryStore {
    /// 保存先にあるすべてのファイルの中身
    func allBytes(in folder: URL? = nil) throws -> [String: Data] {
        let root = folder ?? directory
        var result: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let url = root.appendingPathComponent(path)
            if (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true { result[path] = try Data(contentsOf: url) }
        }
        return result
    }

    func contains(_ data: Data) throws -> Bool { try allBytes().values.contains { $0.range(of: data) != nil } }

    func fill() throws {
        try store.addSnippet(name: "名前-\(secret)", body: "本文\n\(secret)")
        // 名前順では後になるものを先頭にし、変換で使用日時が失われたら順序の違いで分かるようにする
        try store.markSnippetUsed(id: store.addSnippet(name: "b", body: "2"))
        try store.markSnippetUsed(id: store.addSnippet(name: "名前2", body: "3"))
        _ = try store.addText(TextClip(plain: secret, rtf: Data("rtf-\(secret)".utf8), html: Data("html-\(secret)".utf8)))
        _ = try store.addImage(png(9, 7))
        _ = try store.addText(TextClip(plain: "最後"))
    }

    var databasePath: String { directory.appendingPathComponent("utusi.sqlite3").path }

    func version() throws -> Int64 {
        var version: Int64 = -1
        try Database(path: databasePath).query("PRAGMA user_version") { version = $0.int(0) }
        return version
    }

    /// 保護中のデータを、行の番号を含まない 0.3.0 の形式に書き換える
    func rewriteAsVersion2() throws {
        let db = try Database(path: databasePath)
        var vault: Vault?
        try db.query("SELECT salt, iterations, wrapped_key FROM vault") {
            vault = Vault(salt: $0.data(0)!, iterations: Int($0.int(1)), wrappedKey: $0.data(2)!)
        }
        let opened = try vault?.open(password: password)
        let keys = try #require(opened)
        let new = Codec(keys: keys), old = Codec(keys: keys, bindsRow: false)
        for (table, column) in [("snippets", "name"), ("snippets", "body"), ("history", "text"), ("history", "rtf"), ("history", "html")] {
            var rows: [(Int64, SQLValue)] = []
            try db.query("SELECT id, \(column) FROM \(table)") {
                let data = try new.data($0.data(1), "\(table).\(column)", row: $0.int(0))
                rows.append(($0.int(0), try old.value(data, "\(table).\(column)", row: $0.int(0))))
            }
            for (id, value) in rows { try db.run("UPDATE \(table) SET \(column) = ? WHERE id = ?", [value, .int(id)]) }
        }
        try db.run("PRAGMA user_version = 2")
    }

    /// 比べるための、読み出せる内容すべて
    func everything() throws -> [String] {
        try store.snippets().map { "\($0)" } + store.history().map { item in
            let thumbnail = if case .image = item.kind { try store.thumbnail(ofHistory: item.id) } else { Data() }
            return "\(item) \(try store.content(ofHistory: item.id)) \(thumbnail.count)"
        }
    }
}

@Test func protectingKeepsEverythingAndHidesIt() throws {
    let t = try TemporaryStore()
    try t.fill()
    let before = try t.everything()
    let pngHeader = Data([0x89, 0x50, 0x4E, 0x47])
    #expect(try t.contains(Data(secret.utf8)))
    #expect(t.store.protection == .off)

    try t.store.protect(password: password)
    #expect(t.store.protection == .unlocked)
    #expect(try t.everything() == before)
    // どのファイルにも、平文、画像、パスワードが残っていない
    #expect(try !t.contains(Data(secret.utf8)))
    #expect(try !t.contains(pngHeader))
    #expect(try !t.contains(Data(password.utf8)))
    #expect(try t.files("images").count == 1)
    #expect(try t.files("thumbnails").count == 1)
    #expect(try !t.allBytes().keys.contains { $0.contains(".new") })
}

@Test func lockedStoreNeedsThePassword() throws {
    let t = try TemporaryStore()
    try t.fill()
    let before = try t.everything()
    try t.store.protect(password: password)
    try t.reopen()
    #expect(t.store.protection == .locked)
    #expect(throws: StoreError.locked) { try t.store.snippets() }
    #expect(throws: StoreError.locked) { try t.store.history() }
    #expect(throws: StoreError.locked) { try t.store.addText(TextClip(plain: "x")) }
    #expect(throws: StoreError.locked) { try t.store.deleteAllHistory() }
    #expect(throws: StoreError.locked) { try t.store.removeProtection() }

    #expect(try !t.store.unlock(password: "wrong password 123"))
    #expect(t.store.protection == .locked)
    #expect(try t.store.unlock(password: password))
    #expect(try t.everything() == before)
    #expect(try t.store.verify(password: password))
    #expect(try !t.store.verify(password: "wrong password 123"))
}

@Test func everythingWorksWhileProtected() throws {
    let t = try TemporaryStore()
    _ = try t.store.addText(TextClip(plain: "before"))
    try t.store.protect(password: password)
    // 変換前の内容とも重複を見分ける
    #expect(try t.store.addText(TextClip(plain: "before")) == .movedToTop)
    #expect(try t.store.addText(TextClip(plain: secret)) == .added)
    #expect(try t.store.addImage(png(4, 4)) == .added)
    #expect(try t.store.addImage(png(4, 4)) == .movedToTop)
    let id = try t.store.addSnippet(name: "n", body: secret)
    try t.store.updateSnippet(Snippet(id: id, name: "n2", body: secret))
    #expect(try t.store.snippets(matching: "secret").map(\.name) == ["n2"])
    #expect(try t.store.history(matching: "secret").count == 1)
    for i in 0..<50 { _ = try t.store.addText(TextClip(plain: "\(i)")) }
    #expect(try t.store.history().count == 50)
    #expect(try t.files("images").isEmpty)
    #expect(try !t.contains(Data(secret.utf8)))
}

@Test func changingPasswordAndTurningOff() throws {
    let t = try TemporaryStore()
    try t.fill()
    let before = try t.everything()
    try t.store.protect(password: password)
    try t.store.protect(password: "another password 1")
    try t.reopen()
    #expect(try !t.store.unlock(password: password))
    #expect(try t.store.unlock(password: "another password 1"))
    #expect(try t.everything() == before)

    try t.store.removeProtection()
    try t.reopen()
    #expect(t.store.protection == .off)
    #expect(try t.everything() == before)
    #expect(try t.store.addText(TextClip(plain: secret)) == .movedToTop)
}

@Test(arguments: [true, false])
func failureKeepsTheOriginal(turningOn: Bool) throws {
    struct Stop: Error {}
    let t = try TemporaryStore()
    try t.fill()
    if !turningOn { try t.store.protect(password: password) }
    let before = try t.everything(), files = try t.allBytes()
    t.store.willSwitch = { throw Stop() }
    #expect(throws: Stop.self) { turningOn ? try t.store.protect(password: password) : try t.store.removeProtection() }
    #expect(t.store.protection == (turningOn ? .off : .unlocked))
    #expect(try t.everything() == before)
    #expect(try t.allBytes() == files) // 途中のファイルも残さない
    #expect(try t.store.addText(TextClip(plain: "まだ使える")) == .added)
}

/// 切り替えの直前と直後に突然終了した状態を、その時点の複製で再現する
@Test func suddenStopLeavesOneCompleteVersion() throws {
    let t = try TemporaryStore()
    try t.fill()
    let before = try t.everything()
    let copies = FileManager.default.temporaryDirectory.appendingPathComponent("utusi-copies-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: copies) }
    let first = copies.appendingPathComponent("before"), second = copies.appendingPathComponent("after")
    t.store.willSwitch = { try FileManager.default.copyItem(at: t.directory, to: first) }
    t.store.didSwitch = { try? FileManager.default.copyItem(at: t.directory, to: second) }
    try t.store.protect(password: password)

    #expect(FileManager.default.fileExists(atPath: first.appendingPathComponent("utusi.sqlite3.new").path))
    t.store = try Store(directory: first)
    #expect(t.store.protection == .off)
    #expect(try t.everything() == before)
    #expect(!FileManager.default.fileExists(atPath: first.appendingPathComponent("utusi.sqlite3.new").path))

    t.store = try Store(directory: second)
    #expect(try t.store.unlock(password: password))
    #expect(try t.everything() == before)
    // 残っていた平文の画像も、起動時に消える
    #expect(try !t.allBytes(in: second).values.contains { $0.range(of: Data(secret.utf8)) != nil || $0.starts(with: [0x89, 0x50]) })
}

@Test func tamperedDataIsRejected() throws {
    let t = try TemporaryStore()
    try t.store.addSnippet(name: "a", body: "1")
    _ = try t.store.addImage(png(3, 3))
    try t.store.protect(password: password)
    let db = try Database(path: t.directory.appendingPathComponent("utusi.sqlite3").path)
    try db.run("UPDATE snippets SET body = name") // 別の場所の値との入れ替え
    #expect(throws: StoreError.damaged) { try t.store.snippets() }
    let image = t.directory.appendingPathComponent("clipboard/images/\(try #require(t.files("images").first))")
    var bytes = try Data(contentsOf: image)
    bytes[bytes.count / 2] ^= 1
    try bytes.write(to: image)
    let id = try #require(try t.store.history().first?.id)
    #expect(throws: StoreError.damaged) { try t.store.content(ofHistory: id) }
}

@Test func swappedRowsAreRejected() throws {
    let t = try TemporaryStore()
    try t.store.protect(password: password)
    // 変換で作った行ではなく、保護中に追加した行で確かめる
    let a = try t.store.addSnippet(name: "a", body: "1"), b = try t.store.addSnippet(name: "b", body: "2")
    for text in ["x", "y"] { _ = try t.store.addText(TextClip(plain: text, rtf: Data(text.utf8))) }
    let ids = try t.store.history().map(\.id)
    let db = try Database(path: t.databasePath)
    try db.run("UPDATE snippets SET body = (SELECT body FROM snippets WHERE id = ?) WHERE id = ?", [.int(a), .int(b)])
    #expect(throws: StoreError.damaged) { try t.store.snippets() }
    try db.run("UPDATE history SET rtf = (SELECT rtf FROM history WHERE id = ?) WHERE id = ?", [.int(ids[0]), .int(ids[1])])
    #expect(throws: StoreError.damaged) { try t.store.content(ofHistory: ids[1]) }
    #expect(try t.store.content(ofHistory: ids[0]) == .text(TextClip(plain: "y", rtf: Data("y".utf8))))
}

@Test func version2DataMovesToTheNewFormat() throws {
    let t = try TemporaryStore()
    try t.fill()
    let before = try t.everything()
    try t.store.protect(password: password)
    try t.rewriteAsVersion2()
    let old = try t.allBytes()

    // 移している途中で失敗しても、元のデータのまま使える
    struct Stop: Error {}
    try t.reopen()
    #expect(t.store.protection == .locked)
    t.store.willSwitch = { throw Stop() }
    #expect(try !t.store.unlock(password: "wrong password 123"))
    #expect(try t.store.unlock(password: password))
    #expect(try t.allBytes() == old)
    #expect(try t.everything() == before)
    let id = try t.store.addSnippet(name: "移す前", body: secret)
    try t.store.deleteSnippet(id: id)
    _ = try t.store.addText(TextClip(plain: "移す前"))

    // 次にロックを解除した時に移る
    let latest = try t.everything()
    try t.reopen()
    #expect(try t.store.unlock(password: password))
    #expect(try t.version() == 3)
    #expect(try t.everything() == latest)
    #expect(try !t.contains(Data(secret.utf8)))
    try t.reopen()
    #expect(try t.store.unlock(password: password))
    #expect(try t.everything() == latest)
    #expect(try t.store.addText(TextClip(plain: secret)) == .movedToTop)
}

@Test func missingImageDoesNotBlockProtection() throws {
    let t = try TemporaryStore()
    _ = try t.store.addImage(png(3, 3))
    _ = try t.store.addText(TextClip(plain: "x"))
    try FileManager.default.removeItem(at: t.directory.appendingPathComponent("clipboard/images/\(try #require(t.files("images").first))"))
    try t.store.protect(password: password)
    #expect(try t.previews == ["x"])
}

@Test func forgottenPasswordCanStartOver() throws {
    let t = try TemporaryStore()
    try t.fill()
    try t.store.protect(password: password)
    try t.reopen()
    try t.store.eraseEverything()
    #expect(t.store.protection == .off)
    #expect(try t.everything().isEmpty)
    #expect(try t.files("images").isEmpty)
    try t.store.addSnippet(name: "new", body: "1")
    try t.reopen()
    #expect(try t.store.snippets().count == 1)
}

@Test func passwordRules() {
    #expect(!PasswordRule.accepts("12345678901"))
    #expect(PasswordRule.accepts("123456789012"))
}

/// 0.3.2 までのデータ（使用日時の列がない）を開いて、そのまま使える
@Test(arguments: [false, true])
func dataWithoutUsedAtOpens(protected: Bool) throws {
    let t = try TemporaryStore()
    let a = Snippet(id: try t.store.addSnippet(name: "a", body: "1"), name: "a", body: "1")
    let b = Snippet(id: try t.store.addSnippet(name: "b", body: "2"), name: "b", body: "2")
    if protected { try t.store.protect(password: password) }
    try Database(path: t.databasePath).run("ALTER TABLE snippets DROP COLUMN used_at")
    let version = try t.version()

    try t.reopen()
    if protected { #expect(try t.store.unlock(password: password)) }
    #expect(try t.store.snippets() == [a, b])
    try t.store.markSnippetUsed(id: b.id)
    #expect(try t.store.snippets() == [b, a])
    #expect(try t.version() == version) // 前の版のアプリでも開ける
}

@Test func olderDataOpensWithoutChange() throws {
    let t = try TemporaryStore()
    #expect(try t.version() == 1) // 保護を使わなければ、前の版のアプリでも開ける
}

/// 他のアプリ（hassha）が別のファイル名で使っても、保護の切り替えまで同じように動く
@Test func databaseNameCanBeChanged() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try Store(directory: directory, databaseName: "other.sqlite3")
    try store.addSnippet(name: "名前", body: "本文")
    try store.protect(password: password)

    let reopened = try Store(directory: directory, databaseName: "other.sqlite3")
    #expect(try reopened.unlock(password: password))
    #expect(try reopened.snippets().map(\.body) == ["本文"])
    let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(files.contains("other.sqlite3"))
    #expect(!files.contains { $0.hasPrefix("utusi.sqlite3") })
}
