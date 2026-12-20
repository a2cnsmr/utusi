import CryptoKit
import Foundation

/// 履歴とスニペットの保存先。どのスレッドから呼んでもよい
public final class Store: @unchecked Sendable {
    public enum AddResult: Equatable, Sendable {
        case added
        /// 同じ内容があったので先頭へ移した
        case movedToTop
        case tooLarge(bytes: Int, limit: Int)
    }

    private static let schemaVersion = 1
    private static let previewLength = 300

    private let db: Database
    private let images: URL
    private let thumbnails: URL
    private let lock = NSRecursiveLock()

    public init(directory: URL) throws {
        images = directory.appendingPathComponent("clipboard/images", isDirectory: true)
        thumbnails = directory.appendingPathComponent("clipboard/thumbnails", isDirectory: true)
        let fm = FileManager.default
        let onlyOwner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        for d in [directory, images, thumbnails] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: onlyOwner)
        }
        try fm.setAttributes(onlyOwner, ofItemAtPath: directory.path)
        let path = directory.appendingPathComponent("utusi.sqlite3").path
        db = try Database(path: path)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        // 削除した内容をファイルに残さない
        try db.run("PRAGMA secure_delete = ON")
        try migrate()
        try removeOrphanFiles()
    }

    private func migrate() throws {
        var version = 0
        try db.query("PRAGMA user_version") { version = Int($0.int(0)) }
        guard version <= Self.schemaVersion else { throw StoreError.newerSchema(version) }
        guard version < 1 else { return }
        try db.transaction {
            try db.run("""
                CREATE TABLE snippets (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL, body TEXT NOT NULL,
                    created_at REAL NOT NULL, updated_at REAL NOT NULL)
                """)
            // seq が大きいほど新しい。時計が戻っても順序が崩れないよう、日時では並べない
            try db.run("""
                CREATE TABLE history (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    seq INTEGER NOT NULL, hash TEXT NOT NULL UNIQUE, used_at REAL NOT NULL,
                    text TEXT, rtf BLOB, html BLOB,
                    image TEXT, width INTEGER, height INTEGER)
                """)
            try db.run("CREATE INDEX history_seq ON history(seq)")
            try db.run("PRAGMA user_version = 1")
        }
    }

    // MARK: スニペット

    /// 名前順
    public func snippets(matching query: String = "") throws -> [Snippet] {
        try locked {
            var result: [Snippet] = []
            try db.query("SELECT id, name, body FROM snippets") {
                let s = Snippet(id: $0.int(0), name: $0.text(1) ?? "", body: $0.text(2) ?? "")
                if matches(query, in: s.name) || matches(query, in: s.body) { result.append(s) }
            }
            return result.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
    }

    @discardableResult
    public func addSnippet(name: String, body: String) throws -> Int64 {
        try locked {
            let now = SQLValue.real(Date().timeIntervalSince1970)
            try db.run("INSERT INTO snippets (name, body, created_at, updated_at) VALUES (?, ?, ?, ?)",
                       [.text(name), .text(body), now, now])
            return db.lastInsertID
        }
    }

    public func updateSnippet(_ snippet: Snippet) throws {
        try locked {
            var found = false
            try db.query("UPDATE snippets SET name = ?, body = ?, updated_at = ? WHERE id = ? RETURNING id",
                         [.text(snippet.name), .text(snippet.body), .real(Date().timeIntervalSince1970),
                          .int(snippet.id)]) { _ in found = true }
            guard found else { throw StoreError.notFound }
        }
    }

    public func deleteSnippet(id: Int64) throws {
        try locked { try db.run("DELETE FROM snippets WHERE id = ?", [.int(id)]) }
    }

    /// 名前と本文が両方同じスニペットがまだないものだけを返す
    public func unregistered(_ entries: [SnippetFile.Entry]) throws -> [SnippetFile.Entry] {
        let existing = Set(try snippets().map { SnippetFile.Entry(name: $0.name, body: $0.body) })
        return entries.filter { !existing.contains($0) }
    }

    /// まだないものだけを登録し、登録した数を返す。途中で失敗したら、1件も登録しない
    @discardableResult
    public func importSnippets(_ entries: [SnippetFile.Entry]) throws -> Int {
        try locked {
            try db.transaction {
                let new = try unregistered(entries)
                for entry in new { try addSnippet(name: entry.name, body: entry.body) }
                return new.count
            }
        }
    }

    // MARK: 履歴

    /// 新しい順。検索中は画像を含めない
    public func history(matching query: String = "") throws -> [HistoryItem] {
        try locked {
            var result: [HistoryItem] = []
            try db.query("SELECT id, used_at, text, image, width, height FROM history ORDER BY seq DESC") { row in
                let kind: HistoryItem.Kind
                if let image = row.text(3) {
                    guard query.isEmpty else { return }
                    kind = .image(width: Int(row.int(4)), height: Int(row.int(5)),
                                  thumbnail: thumbnails.appendingPathComponent(image))
                } else {
                    let text = row.text(2) ?? ""
                    guard matches(query, in: text) else { return }
                    kind = .text(preview: String(text.prefix(Self.previewLength)))
                }
                result.append(HistoryItem(id: row.int(0), kind: kind, date: Date(timeIntervalSince1970: row.real(1))))
            }
            return result
        }
    }

    public func content(ofHistory id: Int64) throws -> ClipContent {
        try locked {
            var found: ClipContent?
            try db.query("SELECT text, rtf, html, image FROM history WHERE id = ?", [.int(id)]) { row in
                if let image = row.text(3) {
                    found = .image(png: try Data(contentsOf: images.appendingPathComponent(image)))
                } else {
                    found = .text(TextClip(plain: row.text(0) ?? "", rtf: row.data(1), html: row.data(2)))
                }
            }
            guard let found else { throw StoreError.notFound }
            return found
        }
    }

    /// 文字が同じなら同じ内容とみなし、書式は新しいほうに置き換える
    public func addText(_ clip: TextClip) throws -> AddResult {
        let bytes = clip.plain.utf8.count
        guard bytes <= Limits.textBytes else { return .tooLarge(bytes: bytes, limit: Limits.textBytes) }
        var clip = clip
        // 書式が大きすぎる時は、文字だけを残す
        if (clip.rtf?.count ?? 0) > Limits.textBytes { clip.rtf = nil }
        if (clip.html?.count ?? 0) > Limits.textBytes { clip.html = nil }
        let hash = Self.hash("text", Data(clip.plain.utf8))
        return try locked {
            if let id = try historyID(hash: hash) {
                try db.transaction {
                    try db.run("UPDATE history SET rtf = ?, html = ? WHERE id = ?",
                               [SQLValue(clip.rtf), SQLValue(clip.html), .int(id)])
                    try touch(id)
                }
                return .movedToTop
            }
            try insert("text, rtf, html", [.text(clip.plain), SQLValue(clip.rtf), SQLValue(clip.html)], hash: hash)
            return .added
        }
    }

    /// PNG または TIFF を受け取り、PNG で保存する
    public func addImage(_ data: Data) throws -> AddResult {
        // 変換は時間がかかるので、ロックの外で行う
        guard let png = ImageData.png(from: data), let size = ImageData.size(of: png) else { throw StoreError.invalidImage }
        guard png.count <= Limits.imageBytes else { return .tooLarge(bytes: png.count, limit: Limits.imageBytes) }
        let hash = Self.hash("image", png)
        if let id = try locked({ try historyID(hash: hash) }) {
            try moveToTop(historyID: id)
            return .movedToTop
        }
        guard let thumbnail = ImageData.thumbnail(from: png) else { throw StoreError.invalidImage }
        let name = UUID().uuidString + ".png"
        return try locked {
            do {
                try png.write(to: images.appendingPathComponent(name), options: .atomic)
                try thumbnail.write(to: thumbnails.appendingPathComponent(name), options: .atomic)
                try insert("image, width, height", [.text(name), .int(Int64(size.width)), .int(Int64(size.height))], hash: hash)
            } catch {
                removeFiles(name)
                throw error
            }
            return .added
        }
    }

    public func moveToTop(historyID id: Int64) throws {
        try locked { try touch(id) }
    }

    public func deleteHistory(id: Int64) throws {
        try locked { try delete(where: "id = ?", [.int(id)]) }
    }

    public func deleteAllHistory() throws {
        try locked { try delete(where: "1", []) }
    }

    // MARK: 内部

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private static func hash(_ kind: String, _ data: Data) -> String {
        kind + ":" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func historyID(hash: String) throws -> Int64? {
        var id: Int64?
        try db.query("SELECT id FROM history WHERE hash = ?", [.text(hash)]) { id = $0.int(0) }
        return id
    }

    private func touch(_ id: Int64) throws {
        try db.run("UPDATE history SET seq = (SELECT MAX(seq) + 1 FROM history), used_at = ? WHERE id = ?",
                   [.real(Date().timeIntervalSince1970), .int(id)])
    }

    private func insert(_ columns: String, _ values: [SQLValue], hash: String) throws {
        let marks = Array(repeating: "?", count: values.count).joined(separator: ", ")
        let dropped = try db.transaction {
            try db.run("""
                INSERT INTO history (seq, hash, used_at, \(columns))
                VALUES ((SELECT COALESCE(MAX(seq), 0) + 1 FROM history), ?, ?, \(marks))
                """, [.text(hash), .real(Date().timeIntervalSince1970)] + values)
            return try deleteRows(where: """
                id IN (SELECT id FROM history ORDER BY seq DESC LIMIT -1 OFFSET \(Limits.historyCount))
                """, [])
        }
        dropped.forEach(removeFiles)
    }

    private func delete(where condition: String, _ values: [SQLValue]) throws {
        try deleteRows(where: condition, values).forEach(removeFiles)
    }

    /// 行を消し、不要になった画像のファイル名を返す
    private func deleteRows(where condition: String, _ values: [SQLValue]) throws -> [String] {
        var names: [String] = []
        try db.query("DELETE FROM history WHERE \(condition) RETURNING image", values) { row in
            if let name = row.text(0) { names.append(name) }
        }
        return names
    }

    private func removeFiles(_ name: String) {
        for d in [images, thumbnails] { try? FileManager.default.removeItem(at: d.appendingPathComponent(name)) }
    }

    /// 途中で終了した時などに残った、履歴にない画像を消す
    private func removeOrphanFiles() throws {
        var known = Set<String>()
        try db.query("SELECT image FROM history WHERE image IS NOT NULL") { known.insert($0.text(0) ?? "") }
        for d in [images, thumbnails] {
            for name in try FileManager.default.contentsOfDirectory(atPath: d.path)
            where name.hasSuffix(".png") && !known.contains(name) {
                try? FileManager.default.removeItem(at: d.appendingPathComponent(name))
            }
        }
    }
}
