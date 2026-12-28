import Foundation

/// 履歴とスニペットの保存先。どのスレッドから呼んでもよい
public final class Store: @unchecked Sendable {
    public enum AddResult: Equatable, Sendable {
        case added
        /// 同じ内容があったので先頭へ移した
        case movedToTop
        case tooLarge(bytes: Int, limit: Int)
    }

    public enum SnippetOrder: Sendable {
        /// 最近使った順。使っていないものは、その下に名前順
        case recentlyUsed
        case name
    }

    /// 保護がオフなら 1、オンなら 3（vault がある）。古い版のアプリは、知らない番号のデータを開かない。
    /// 2 は 0.3.0 の保護の形式で、ロックを解除した時に 3 へ移す
    private static let plainVersion = 1
    private static let unboundVersion = 2
    private static let protectedVersion = 3
    private static let previewLength = 300

    private let directory: URL
    private let databaseName: String
    private let images: URL
    private let thumbnails: URL
    private var databaseURL: URL { directory.appendingPathComponent(databaseName) }
    private var pendingURL: URL { directory.appendingPathComponent(databaseName + ".new") }

    private var db: Database
    /// 入力待ちの間は nil
    private var codec: Codec?
    private let lock = NSRecursiveLock()

    /// テスト用: 切り替えの直前と直後に呼ぶ
    var willSwitch: () throws -> Void = {}
    var didSwitch: () -> Void = {}

    /// - Parameter databaseName: データベースのファイル名。他のアプリから使う時に変えられる
    public init(directory: URL, databaseName: String = "utusi.sqlite3") throws {
        self.directory = directory
        self.databaseName = databaseName
        images = directory.appendingPathComponent("clipboard/images", isDirectory: true)
        thumbnails = directory.appendingPathComponent("clipboard/thumbnails", isDirectory: true)
        let fm = FileManager.default
        let onlyOwner: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        for d in [directory, images, thumbnails] {
            try fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: onlyOwner)
        }
        try fm.setAttributes(onlyOwner, ofItemAtPath: directory.path)
        db = try Self.open(directory.appendingPathComponent(databaseName))
        let version = try Self.version(of: db)
        guard version <= Self.protectedVersion else { throw StoreError.newerSchema(version) }
        if version == 0 { try Self.createTables(in: db, vault: nil) } else { try Self.addMissingColumns(in: db) }
        codec = version >= Self.unboundVersion ? nil : Codec(keys: nil)
        // 変換の途中で終了した時の残り。切り替え前なら元のデータが、切り替え後なら新しいデータが使われる
        removePending()
        try removeOrphanFiles()
    }

    private static func open(_ url: URL) throws -> Database {
        let db = try Database(path: url.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        // 削除した内容をファイルに残さない
        try db.run("PRAGMA secure_delete = ON")
        return db
    }

    private static func version(of db: Database) throws -> Int {
        var version = 0
        try db.query("PRAGMA user_version") { version = Int($0.int(0)) }
        return version
    }

    private static func createTables(in db: Database, vault: Vault?) throws {
        try db.transaction {
            try db.run("""
                CREATE TABLE snippets (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    name TEXT NOT NULL, body TEXT NOT NULL,
                    created_at REAL NOT NULL, updated_at REAL NOT NULL, used_at REAL)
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
            if let vault {
                try db.run("CREATE TABLE vault (salt BLOB NOT NULL, iterations INTEGER NOT NULL, wrapped_key BLOB NOT NULL)")
                try db.run("INSERT INTO vault VALUES (?, ?, ?)",
                           [.blob(vault.salt), .int(Int64(vault.iterations)), .blob(vault.wrappedKey)])
            }
            try db.run("PRAGMA user_version = \(vault == nil ? plainVersion : protectedVersion)")
        }
    }

    /// 0.3.2 までのデータには、使用日時の列がない。
    /// 前の版は列名を指定して読み書きするので、足した後も開ける。そのため user_version は変えない
    private static func addMissingColumns(in db: Database) throws {
        var columns = Set<String>()
        try db.query("PRAGMA table_info(snippets)") { columns.insert($0.text(1) ?? "") }
        if !columns.contains("used_at") { try db.run("ALTER TABLE snippets ADD COLUMN used_at REAL") }
    }

    // MARK: スニペット

    public func snippets(matching query: String = "", order: SnippetOrder = .recentlyUsed) throws -> [Snippet] {
        try unlocked { codec in
            var result: [Snippet] = []
            var usedAt: [Int64: Double] = [:]
            try db.query("SELECT id, name, body, used_at FROM snippets") {
                let s = Snippet(id: $0.int(0), name: try codec.text($0.data(1), "snippets.name", row: $0.int(0)) ?? "",
                                body: try codec.text($0.data(2), "snippets.body", row: $0.int(0)) ?? "")
                if matches(query, in: s.name) || matches(query, in: s.body) { result.append(s) }
                if order == .recentlyUsed { usedAt[s.id] = $0.optionalReal(3) }
            }
            return result.sorted {
                let a = usedAt[$0.id] ?? -.infinity, b = usedAt[$1.id] ?? -.infinity
                if a != b { return a > b }
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
    }

    @discardableResult
    public func addSnippet(name: String, body: String) throws -> Int64 {
        try unlocked { codec in
            let now = SQLValue.real(Date().timeIntervalSince1970)
            let id = try nextID("snippets")
            try db.run("INSERT INTO snippets (id, name, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
                       [.int(id), codec.value(name, "snippets.name", row: id), codec.value(body, "snippets.body", row: id), now, now])
            return id
        }
    }

    public func updateSnippet(_ snippet: Snippet) throws {
        try unlocked { codec in
            var found = false
            try db.query("UPDATE snippets SET name = ?, body = ?, updated_at = ? WHERE id = ? RETURNING id",
                         [codec.value(snippet.name, "snippets.name", row: snippet.id),
                          codec.value(snippet.body, "snippets.body", row: snippet.id),
                          .real(Date().timeIntervalSince1970), .int(snippet.id)]) { _ in found = true }
            guard found else { throw StoreError.notFound }
        }
    }

    /// ペーストした時に呼ぶ
    public func markSnippetUsed(id: Int64, at date: Date = Date()) throws {
        try unlocked { _ in
            try db.run("UPDATE snippets SET used_at = ? WHERE id = ?", [.real(date.timeIntervalSince1970), .int(id)])
        }
    }

    public func deleteSnippet(id: Int64) throws {
        try unlocked { _ in try db.run("DELETE FROM snippets WHERE id = ?", [.int(id)]) }
    }

    /// 名前と本文が両方同じスニペットがまだないものだけを返す
    public func unregistered(_ entries: [SnippetFile.Entry]) throws -> [SnippetFile.Entry] {
        let existing = Set(try snippets().map { SnippetFile.Entry(name: $0.name, body: $0.body) })
        return entries.filter { !existing.contains($0) }
    }

    /// まだないものだけを登録し、登録した数を返す。途中で失敗したら、1件も登録しない
    @discardableResult
    public func importSnippets(_ entries: [SnippetFile.Entry]) throws -> Int {
        try unlocked { _ in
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
        try unlocked { codec in
            var result: [HistoryItem] = []
            try db.query("SELECT id, used_at, text, image, width, height FROM history ORDER BY seq DESC") { row in
                let kind: HistoryItem.Kind
                if row.text(3) != nil {
                    guard query.isEmpty else { return }
                    kind = .image(width: Int(row.int(4)), height: Int(row.int(5)))
                } else {
                    let text = try codec.text(row.data(2), "history.text", row: row.int(0)) ?? ""
                    guard matches(query, in: text) else { return }
                    kind = .text(preview: String(text.prefix(Self.previewLength)))
                }
                result.append(HistoryItem(id: row.int(0), kind: kind, date: Date(timeIntervalSince1970: row.real(1))))
            }
            return result
        }
    }

    public func content(ofHistory id: Int64) throws -> ClipContent {
        try unlocked { codec in
            var found: ClipContent?
            try db.query("SELECT text, rtf, html, image FROM history WHERE id = ?", [.int(id)]) { row in
                if let image = row.text(3) {
                    found = .image(png: try readFile(image, in: images, codec))
                } else {
                    found = .text(TextClip(plain: try codec.text(row.data(0), "history.text", row: id) ?? "",
                                           rtf: try codec.data(row.data(1), "history.rtf", row: id),
                                           html: try codec.data(row.data(2), "history.html", row: id)))
                }
            }
            guard let found else { throw StoreError.notFound }
            return found
        }
    }

    /// 一覧に出す小さい画像（PNG）
    public func thumbnail(ofHistory id: Int64) throws -> Data {
        try unlocked { codec in
            var name: String?
            try db.query("SELECT image FROM history WHERE id = ?", [.int(id)]) { name = $0.text(0) }
            guard let name else { throw StoreError.notFound }
            return try readFile(name, in: thumbnails, codec)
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
        return try unlocked { codec in
            let hash = codec.hash("text", Data(clip.plain.utf8))
            let format = { (id: Int64) in
                [try codec.value(clip.rtf, "history.rtf", row: id), try codec.value(clip.html, "history.html", row: id)]
            }
            if let id = try historyID(hash: hash) {
                try db.transaction {
                    try db.run("UPDATE history SET rtf = ?, html = ? WHERE id = ?", format(id) + [.int(id)])
                    try touch(id)
                }
                return .movedToTop
            }
            try insert("text, rtf, html", hash: hash) { id in
                [try codec.value(clip.plain, "history.text", row: id)] + (try format(id))
            }
            return .added
        }
    }

    /// PNG または TIFF を受け取り、PNG で保存する
    public func addImage(_ data: Data) throws -> AddResult {
        // 変換は時間がかかるので、ロックの外で行う
        guard let png = ImageData.png(from: data), let size = ImageData.size(of: png) else { throw StoreError.invalidImage }
        guard png.count <= Limits.imageBytes else { return .tooLarge(bytes: png.count, limit: Limits.imageBytes) }
        guard let thumbnail = ImageData.thumbnail(from: png) else { throw StoreError.invalidImage }
        return try unlocked { codec in
            let hash = codec.hash("image", png)
            if let id = try historyID(hash: hash) {
                try touch(id)
                return .movedToTop
            }
            let name = UUID().uuidString + ".png"
            do {
                try writeFile(png, name, in: images, codec)
                try writeFile(thumbnail, name, in: thumbnails, codec)
                try insert("image, width, height", hash: hash) { _ in
                    [.text(name), .int(Int64(size.width)), .int(Int64(size.height))]
                }
            } catch {
                removeFiles(name)
                throw error
            }
            return .added
        }
    }

    public func moveToTop(historyID id: Int64) throws {
        try unlocked { _ in try touch(id) }
    }

    public func deleteHistory(id: Int64) throws {
        try unlocked { _ in try delete(where: "id = ?", [.int(id)]) }
    }

    public func deleteAllHistory() throws {
        try unlocked { _ in try delete(where: "1", []) }
    }

    // MARK: パスワードで保護

    public var protection: ProtectionState {
        locked { codec.map { $0.keys == nil ? .off : .unlocked } ?? .locked }
    }

    /// パスワードが違う時は false
    public func unlock(password: String) throws -> Bool {
        try locked {
            guard codec == nil else { return true }
            guard let keys = try Self.vault(in: db)?.open(password: password) else { return false }
            let opened = Codec(keys: keys, bindsRow: try Self.version(of: db) >= Self.protectedVersion)
            codec = opened
            // 移せなくても元のデータは残るので、そのまま使い、次にロックを解除した時にもう一度試す
            if !opened.bindsRow { try? convert(from: opened, password: password) }
            return true
        }
    }

    /// 保護をオンにしたまま、パスワードが合っているかを確かめる
    public func verify(password: String) throws -> Bool {
        try locked { try Self.vault(in: db)?.open(password: password) != nil }
    }

    /// すべてを暗号化する。すでにオンの時は、データの鍵から作り直してパスワードを変える
    public func protect(password: String) throws {
        try unlocked { try convert(from: $0, password: password) }
    }

    /// すべてを元の形に戻す
    public func removeProtection() throws {
        try unlocked { try convert(from: $0, password: nil) }
    }

    /// パスワードを忘れた時に、すべてのデータを消して新しく始める
    public func eraseEverything() throws {
        try locked {
            db.close()
            let result = Result { try FileManager.default.removeItem(at: databaseURL) }
            db = try Self.open(databaseURL)
            try result.get()
            try Self.createTables(in: db, vault: nil)
            codec = Codec(keys: nil)
            try removeOrphanFiles()
        }
    }

    private static func vault(in db: Database) throws -> Vault? {
        guard try version(of: db) >= unboundVersion else { return nil }
        var vault: Vault?
        try db.query("SELECT salt, iterations, wrapped_key FROM vault") {
            vault = Vault(salt: $0.data(0) ?? Data(), iterations: Int($0.int(1)), wrappedKey: $0.data(2) ?? Data())
        }
        guard let vault else { throw StoreError.damaged }
        return vault
    }

    /// 新しいデータを別に作り、元と一致するか確かめてから切り替える。
    /// 画像も新しい名前で作るので、切り替えはデータベースのファイル名の変更1回で済む。
    /// それより前に止まれば元のデータが、後なら新しいデータがそのまま使える
    private func convert(from old: Codec, password: String?) throws {
        removePending()
        var written: [String] = []
        let new: Codec
        do {
            let created = try password.map(Vault.create)
            new = Codec(keys: created?.keys)
            try build(from: old, to: new, vault: created?.vault, written: &written)
            try check(old, password: password)
            try willSwitch()
            db.close()
            guard rename(pendingURL.path, databaseURL.path) == 0 else {
                let code = errno
                db = try Self.open(databaseURL)
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        } catch {
            removePending()
            written.forEach(removeFiles)
            throw error
        }
        db = try Self.open(databaseURL)
        codec = new
        didSwitch()
        // 切り替えがディスクに書かれてから、元の画像を消す。失敗しても次の起動時に消える
        if (try? Self.flush(directory)) != nil { try? removeOrphanFiles() }
    }

    private func build(from old: Codec, to new: Codec, vault: Vault?, written: inout [String]) throws {
        let target = try Self.open(pendingURL)
        defer { target.close() }
        try target.run("PRAGMA fullfsync = ON")
        try Self.createTables(in: target, vault: vault)
        try target.transaction {
            for s in try snippetRows(db, old) {
                try target.run("INSERT INTO snippets (id, name, body, created_at, updated_at, used_at) VALUES (?, ?, ?, ?, ?, ?)",
                               [.int(s.id), new.value(s.name, "snippets.name", row: s.id), new.value(s.body, "snippets.body", row: s.id),
                                .real(s.created), .real(s.updated), s.used.map(SQLValue.real) ?? .null])
            }
            for id in try historyIDs(db) {
                guard let h = try historyRow(id, db, old) else { continue }
                var name: String?
                if let png = h.png {
                    let file = UUID().uuidString + ".png"
                    written.append(file)
                    try writeFile(png, file, in: images, new, flush: true)
                    if let thumbnail = h.thumbnail { try writeFile(thumbnail, file, in: thumbnails, new, flush: true) }
                    name = file
                }
                try target.run("""
                    INSERT INTO history (id, seq, hash, used_at, text, rtf, html, image, width, height)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.int(h.id), .int(h.seq),
                          .text(h.png.map { new.hash("image", $0) } ?? new.hash("text", Data((h.text ?? "").utf8))),
                          .real(h.usedAt), new.value(h.text, "history.text", row: h.id),
                          new.value(h.rtf, "history.rtf", row: h.id), new.value(h.html, "history.html", row: h.id), SQLValue(name),
                          name == nil ? .null : .int(h.width), name == nil ? .null : .int(h.height)])
            }
        }
    }

    /// 作ったデータを、パスワードから開き直して、元のデータと1件ずつ比べる
    private func check(_ old: Codec, password: String?) throws {
        let target = try Self.open(pendingURL)
        defer { target.close() }
        let new: Codec
        if let password {
            guard let keys = try Self.vault(in: target)?.open(password: password) else { throw StoreError.verificationFailed }
            new = Codec(keys: keys)
        } else {
            new = Codec(keys: nil)
        }
        guard try snippetRows(db, old) == snippetRows(target, new) else { throw StoreError.verificationFailed }
        var rest = Set(try historyIDs(target))
        for id in try historyIDs(db) {
            guard let before = try historyRow(id, db, old) else { continue }
            guard rest.remove(id) != nil, try historyRow(id, target, new) == before else { throw StoreError.verificationFailed }
        }
        guard rest.isEmpty else { throw StoreError.verificationFailed }
    }

    private struct SnippetRow: Equatable {
        let id: Int64, name: String?, body: String?, created: Double, updated: Double, used: Double?
    }

    private struct HistoryRow: Equatable {
        let id: Int64, seq: Int64, usedAt: Double, text: String?, rtf: Data?, html: Data?
        let png: Data?, thumbnail: Data?, width: Int64, height: Int64
    }

    private func snippetRows(_ db: Database, _ codec: Codec) throws -> [SnippetRow] {
        var rows: [SnippetRow] = []
        try db.query("SELECT id, name, body, created_at, updated_at, used_at FROM snippets ORDER BY id") {
            rows.append(SnippetRow(id: $0.int(0), name: try codec.text($0.data(1), "snippets.name", row: $0.int(0)),
                                   body: try codec.text($0.data(2), "snippets.body", row: $0.int(0)), created: $0.real(3), updated: $0.real(4),
                                   used: $0.optionalReal(5)))
        }
        return rows
    }

    private func historyIDs(_ db: Database) throws -> [Int64] {
        var ids: [Int64] = []
        try db.query("SELECT id FROM history ORDER BY id") { ids.append($0.int(0)) }
        return ids
    }

    /// 画像のファイルがなくなっている履歴は、もう使えないので nil
    private func historyRow(_ id: Int64, _ db: Database, _ codec: Codec) throws -> HistoryRow? {
        var result: HistoryRow?
        try db.query("SELECT seq, used_at, text, rtf, html, image, width, height FROM history WHERE id = ?", [.int(id)]) { row in
            var png: Data?, thumbnail: Data?
            if let name = row.text(5) {
                let exists = { (d: URL) in FileManager.default.fileExists(atPath: d.appendingPathComponent(name).path) }
                guard exists(images) else { return }
                png = try readFile(name, in: images, codec)
                if exists(thumbnails) { thumbnail = try readFile(name, in: thumbnails, codec) }
            }
            result = HistoryRow(id: id, seq: row.int(0), usedAt: row.real(1),
                                text: try codec.text(row.data(2), "history.text", row: id),
                                rtf: try codec.data(row.data(3), "history.rtf", row: id),
                                html: try codec.data(row.data(4), "history.html", row: id),
                                png: png, thumbnail: thumbnail, width: row.int(6), height: row.int(7))
        }
        return result
    }

    // MARK: 内部

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func unlocked<T>(_ body: (Codec) throws -> T) throws -> T {
        try locked {
            guard let codec else { throw StoreError.locked }
            return try body(codec)
        }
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

    /// 次に追加する行の番号。暗号化に番号が要るので、追加する前に決める。消した行の番号は使い回さない
    private func nextID(_ table: String) throws -> Int64 {
        var id: Int64 = 1
        try db.query("SELECT seq + 1 FROM sqlite_sequence WHERE name = ?", [.text(table)]) { id = $0.int(0) }
        return id
    }

    private func insert(_ columns: String, hash: String, _ makeValues: (Int64) throws -> [SQLValue]) throws {
        let id = try nextID("history")
        let values = try makeValues(id)
        let marks = Array(repeating: "?", count: values.count).joined(separator: ", ")
        let dropped = try db.transaction {
            try db.run("""
                INSERT INTO history (id, seq, hash, used_at, \(columns))
                VALUES (?, (SELECT COALESCE(MAX(seq), 0) + 1 FROM history), ?, ?, \(marks))
                """, [.int(id), .text(hash), .real(Date().timeIntervalSince1970)] + values)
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

    private func readFile(_ name: String, in folder: URL, _ codec: Codec) throws -> Data {
        try codec.open(Data(contentsOf: folder.appendingPathComponent(name)), "\(folder.lastPathComponent)/\(name)")
    }

    private func writeFile(_ data: Data, _ name: String, in folder: URL, _ codec: Codec, flush: Bool = false) throws {
        let url = folder.appendingPathComponent(name)
        try codec.seal(data, "\(folder.lastPathComponent)/\(name)").write(to: url, options: .atomic)
        if flush { try Self.flush(url) }
    }

    /// ディスクに書き終わるのを待つ
    private static func flush(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { Darwin.close(fd) }
        guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw POSIXError(.EIO) }
    }

    private func removeFiles(_ name: String) {
        for d in [images, thumbnails] { try? FileManager.default.removeItem(at: d.appendingPathComponent(name)) }
    }

    private func removePending() {
        for suffix in ["", "-journal"] { try? FileManager.default.removeItem(atPath: pendingURL.path + suffix) }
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
