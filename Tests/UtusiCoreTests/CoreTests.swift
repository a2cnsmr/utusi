import AppKit
import Foundation
import Testing
@testable import UtusiCore

// MARK: - 補助

/// テストごとに別の場所を使い、終わったら消す
final class TemporaryStore {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("utusi-test-\(UUID().uuidString)")
    var store: Store

    init() throws { store = try Store(directory: directory) }
    deinit { try? FileManager.default.removeItem(at: directory) }

    func reopen() throws { store = try Store(directory: directory) }
    func files(_ kind: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("clipboard/\(kind)").path)
    }
    var previews: [String] {
        get throws {
            try store.history().map {
                switch $0.kind {
                case .text(let preview): preview
                case .image(let w, let h): "\(w)x\(h)"
                }
            }
        }
    }
}

func bitmap(_ width: Int, _ height: Int) -> NSBitmapImageRep {
    NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
}
func png(_ width: Int, _ height: Int) -> Data { bitmap(width, height).representation(using: .png, properties: [:])! }

/// SQL として解釈されると、エラーになるか、別の値が保存されるか、他の行まで変わる文字列
let sqlLikeTexts = [
    "'); DROP TABLE snippets; DROP TABLE history; --",
    "' OR '1'='1",
    "' || (SELECT COUNT(*) FROM sqlite_master) || '",
    "x' WHERE 1 --",
    "\"; DELETE FROM history; --",
    "?1 :name @name $name % _ \\ /* */",
]

/// ユーザーのクリップボードには触らない
func withPasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
    let pb = NSPasteboard.withUniqueName()
    defer { pb.releaseGlobally() }
    pb.clearContents()
    try body(pb)
}

// MARK: - スニペット

@Test func snippetLifecycle() throws {
    let t = try TemporaryStore()
    let id = try t.store.addSnippet(name: "挨拶", body: "お世話になっております。\n写しです。")
    try t.store.addSnippet(name: "Address", body: "Tokyo")
    #expect(try t.store.snippets(matching: "写し").map(\.id) == [id])
    #expect(try t.store.snippets(matching: "ADDR").map(\.name) == ["Address"])
    #expect(try t.store.snippets(matching: "ｔｏｋｙｏ").count == 1)
    #expect(try t.store.snippets(matching: "100%").isEmpty)

    try t.store.updateSnippet(Snippet(id: id, name: "挨拶2", body: "本文"))
    try t.reopen()
    #expect(try t.store.snippets(matching: "挨拶") == [Snippet(id: id, name: "挨拶2", body: "本文")])

    try t.store.deleteSnippet(id: id)
    #expect(try t.store.snippets().map(\.name) == ["Address"])
    #expect(throws: StoreError.notFound) { try t.store.updateSnippet(Snippet(id: id, name: "x", body: "y")) }
}

@Test(arguments: sqlLikeTexts)
func snippetIsNotTreatedAsSQL(text: String) throws {
    let t = try TemporaryStore()
    let other = Snippet(id: try t.store.addSnippet(name: "other", body: "そのまま"), name: "other", body: "そのまま")
    let id = try t.store.addSnippet(name: text, body: text)
    #expect(try t.store.snippets(matching: text) == [Snippet(id: id, name: text, body: text)])

    let edited = Snippet(id: id, name: text + "2", body: text + "2")
    try t.store.updateSnippet(edited)
    #expect(try t.store.importSnippets([.init(name: text, body: text)]) == 1)
    try t.reopen()
    let all = try t.store.snippets()
    #expect(all.count == 3)
    #expect(all.contains(other))
    #expect(all.contains(edited))
    #expect(all.contains { $0.name == text && $0.body == text })

    try t.store.deleteSnippet(id: id)
    #expect(try t.store.snippets().count == 2)
}

@Test func recentlyUsedSnippetsComeFirst() throws {
    let t = try TemporaryStore()
    let ids = try ["a", "b", "c", "d"].map { try t.store.addSnippet(name: $0, body: "x") }
    func names(_ order: Store.SnippetOrder = .recentlyUsed) throws -> String { try t.store.snippets(order: order).map(\.name).joined() }
    #expect(try names() == "abcd")

    // マイクロ秒の差も区別する
    let now = Date().timeIntervalSince1970
    try t.store.markSnippetUsed(id: ids[2], at: Date(timeIntervalSince1970: now))
    try t.store.markSnippetUsed(id: ids[3], at: Date(timeIntervalSince1970: now + 0.000_002))
    #expect(try names() == "dcab")
    try t.store.markSnippetUsed(id: ids[2], at: Date(timeIntervalSince1970: now + 0.000_004))
    #expect(try names() == "cdab")

    // 編集と登録では、使ったことにならない
    try t.store.updateSnippet(Snippet(id: ids[1], name: "b", body: "xy"))
    try t.store.addSnippet(name: "e", body: "z")
    try t.reopen()
    #expect(try names() == "cdabe")
    #expect(try t.store.snippets(matching: "x").map(\.name) == ["c", "d", "a", "b"])
    #expect(try names(.name) == "abcde")
}

// MARK: - スニペットの読み込みと書き出し

@Test func readsFileFromOtherApps() throws {
    let json = #"""
    [
      {"name": " 挨拶 ", "text": "1行目\n2行目", "keyword": ";hi"},
      {"name": "挨拶", "text": "1行目\n2行目"},
      {"name": "日付", "text": "{date}", "tags": ["x"]},
      {"name": "", "text": "x"}, {"name": "本文なし"}, {"name": "空白", "text": " \n"}
    ]
    """#
    let contents = try SnippetFile.read(Data(json.utf8))
    #expect(contents.entries == [.init(name: "挨拶", body: "1行目\n2行目"), .init(name: "日付", body: "{date}")])
    #expect(contents.invalidCount == 3)
    #expect(contents.keywordCount == 1)
}

@Test(arguments: ["", "{}", "[1, 2]", "not json", #"{"name": "a", "text": "b"}"#])
func rejectsOtherFiles(text: String) {
    #expect(throws: SnippetFile.ReadError.self) { try SnippetFile.read(Data(text.utf8)) }
}

@Test func exportedFileCanBeImported() throws {
    let from = try TemporaryStore(), to = try TemporaryStore()
    try from.store.addSnippet(name: "記号", body: "\"引用\" \\ / 📋\n\t改行とタブ\n")
    try from.store.addSnippet(name: "同じ名前", body: "1")
    try from.store.addSnippet(name: "同じ名前", body: "2")
    try to.store.addSnippet(name: "同じ名前", body: "1")
    let entries = try SnippetFile.read(SnippetFile.write(from.store.snippets())).entries
    #expect(try to.store.unregistered(entries).count == 2)
    #expect(try to.store.importSnippets(entries) == 2)
    #expect(try to.store.snippets().map(\.body).sorted() == from.store.snippets().map(\.body).sorted())
    #expect(try to.store.importSnippets(entries) == 0) // もう一度読み込んでも増えない
}

@Test func failedImportAddsNothing() throws {
    let t = try TemporaryStore()
    let db = try Database(path: t.directory.appendingPathComponent("utusi.sqlite3").path)
    try db.run("CREATE TRIGGER fail BEFORE INSERT ON snippets WHEN NEW.name = 'bad' BEGIN SELECT RAISE(ABORT, 'x'); END")
    #expect(throws: StoreError.self) {
        try t.store.importSnippets([.init(name: "good", body: "1"), .init(name: "bad", body: "2")])
    }
    #expect(try t.store.snippets().isEmpty)
}

@Test func findsPlaceholders() {
    for s in ["{date}", "a {cursor} b", #"{argument name="x"}"#, #"{date format="yyyy"}"#] { #expect(SnippetFile.hasPlaceholder(s)) }
    for s in ["{dated}", "{ date }", "func f() { date }", "{\"date\": 1}", "plain"] { #expect(!SnippetFile.hasPlaceholder(s)) }
}

// MARK: - 履歴

@Test func historyKeepsNewest50() throws {
    let t = try TemporaryStore()
    #expect(try t.store.addImage(png(4, 3)) == .added)
    for i in 1...49 { #expect(try t.store.addText(TextClip(plain: "item \(i)")) == .added) }
    #expect(try t.store.history().count == 50)
    #expect(try t.files("images").count == 1)

    // 51件目で、最も古い画像がファイルごと消える
    _ = try t.store.addText(TextClip(plain: "item 50"))
    #expect(try t.store.history().count == 50)
    #expect(try t.previews.first == "item 50")
    #expect(try t.previews.last == "item 1")
    #expect(try t.files("images").isEmpty)
    #expect(try t.files("thumbnails").isEmpty)
}

@Test func duplicateMovesToTop() throws {
    let t = try TemporaryStore()
    _ = try t.store.addText(TextClip(plain: "a", rtf: Data("old".utf8)))
    _ = try t.store.addImage(png(5, 5))
    _ = try t.store.addText(TextClip(plain: "b"))
    #expect(try t.store.addText(TextClip(plain: "a", html: Data("new".utf8))) == .movedToTop)
    #expect(try t.previews == ["a", "b", "5x5"])
    let id = try #require(try t.store.history().first?.id)
    #expect(try t.store.content(ofHistory: id) == .text(TextClip(plain: "a", html: Data("new".utf8))))

    #expect(try t.store.addImage(png(5, 5)) == .movedToTop)
    #expect(try t.previews == ["5x5", "a", "b"])
    #expect(try t.files("images").count == 1)
}

@Test func historySurvivesReopenAndSearches() throws {
    let t = try TemporaryStore()
    let clip = TextClip(plain: "日本語\u{0}と絵文字📋", rtf: Data([1, 2, 3]), html: Data("<b>x</b>".utf8))
    _ = try t.store.addText(clip)
    _ = try t.store.addImage(png(8, 6))
    try t.reopen()
    let items = try t.store.history()
    #expect(items.count == 2)
    #expect(try t.store.content(ofHistory: items[1].id) == .text(clip))
    #expect(try t.store.content(ofHistory: items[0].id) == .image(png: png(8, 6)))
    #expect(try t.store.history(matching: "絵文字").map(\.id) == [items[1].id]) // 検索中は画像を出さない
}

@Test func searchLooksBeyondPreview() throws {
    let t = try TemporaryStore()
    _ = try t.store.addText(TextClip(plain: String(repeating: "x", count: 1000) + "needle"))
    #expect(try t.store.history(matching: "needle").count == 1)
}

@Test(arguments: sqlLikeTexts)
func historyIsNotTreatedAsSQL(text: String) throws {
    let t = try TemporaryStore()
    _ = try t.store.addText(TextClip(plain: "other"))
    let clip = TextClip(plain: text, rtf: Data(text.utf8), html: Data(text.utf8))
    #expect(try t.store.addText(clip) == .added)
    #expect(try t.store.addText(clip) == .movedToTop)
    try t.reopen()
    #expect(try t.previews == [text, "other"])
    let found = try t.store.history(matching: text)
    #expect(found.count == 1)
    let id = try #require(found.first?.id)
    #expect(try t.store.content(ofHistory: id) == .text(clip))

    try t.store.deleteHistory(id: id)
    #expect(try t.previews == ["other"])
}

@Test func deletingHistoryRemovesFilesButKeepsSnippets() throws {
    let t = try TemporaryStore()
    try t.store.addSnippet(name: "n", body: "b")
    _ = try t.store.addImage(png(2, 2))
    _ = try t.store.addImage(png(3, 3))
    try t.store.deleteHistory(id: try #require(try t.store.history().first?.id))
    #expect(try t.previews == ["2x2"])
    #expect(try t.files("images").count == 1)
    try t.store.deleteAllHistory()
    #expect(try t.store.history().isEmpty)
    #expect(try t.files("images").isEmpty)
    #expect(try t.store.snippets().count == 1)
}

@Test func sizeLimits() throws {
    let t = try TemporaryStore()
    let max = String(repeating: "a", count: Limits.textBytes)
    #expect(try t.store.addText(TextClip(plain: max)) == .added)
    #expect(try t.store.addText(TextClip(plain: max + "a")) == .tooLarge(bytes: Limits.textBytes + 1, limit: Limits.textBytes))
    // 書式だけが大きい時は、文字を残す
    #expect(try t.store.addText(TextClip(plain: "small", html: Data(count: Limits.textBytes + 1))) == .added)
    let id = try #require(try t.store.history().first?.id)
    #expect(try t.store.content(ofHistory: id) == .text(TextClip(plain: "small")))
}

@Test func tiffIsStoredAsPNG() throws {
    let t = try TemporaryStore()
    #expect(try t.store.addImage(try #require(bitmap(7, 9).tiffRepresentation)) == .added)
    let item = try #require(try t.store.history().first)
    guard case .image(let data) = try t.store.content(ofHistory: item.id) else { Issue.record("画像でない"); return }
    #expect(data.starts(with: [0x89, 0x50, 0x4E, 0x47]))
    #expect(try t.previews == ["7x9"])
    #expect(throws: StoreError.invalidImage) { try t.store.addImage(Data("not an image".utf8)) }
}

@Test func orphanFilesAreRemovedAndDataIsPrivate() throws {
    let t = try TemporaryStore()
    _ = try t.store.addImage(png(2, 2))
    try Data().write(to: t.directory.appendingPathComponent("clipboard/images/orphan.png"))
    try t.reopen()
    #expect(try t.files("images").count == 1)
    func mode(_ path: String) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: t.directory.appendingPathComponent(path).path)[.posixPermissions] as? Int
    }
    #expect(try mode("") == 0o700)
    #expect(try mode("utusi.sqlite3") == 0o600)
}

@Test func deletedTextIsErasedFromDisk() throws {
    let t = try TemporaryStore()
    let secret = "SECRET-\(UUID().uuidString)"
    _ = try t.store.addText(TextClip(plain: secret))
    let db = t.directory.appendingPathComponent("utusi.sqlite3")
    #expect(try Data(contentsOf: db).range(of: Data(secret.utf8)) != nil)
    try t.store.deleteAllHistory()
    #expect(try Data(contentsOf: db).range(of: Data(secret.utf8)) == nil)
}

// MARK: - クリップボード

@Test func captureText() throws {
    withPasteboard { pb in
        let clip = TextClip(plain: "x", rtf: Data("r".utf8), html: Data("h".utf8))
        PasteboardIO.write(.text(clip), to: pb)
        #expect(PasteboardIO.capture(pb) == .text(clip))
        pb.setData(png(1, 1), forType: .png) // テキストと画像の両方ならテキスト
        #expect(PasteboardIO.capture(pb) == .text(clip))
    }
}

@Test func captureImage() throws {
    withPasteboard { pb in
        PasteboardIO.write(.image(png: png(2, 2)), to: pb)
        #expect(PasteboardIO.capture(pb) == .image(png(2, 2)))
    }
}

@Test(arguments: [.text(TextClip(plain: "x", rtf: Data("r".utf8), html: Data("h".utf8))), .image(png: png(2, 2))] as [ClipContent])
func writeReportsItsOwnChange(content: ClipContent) throws {
    withPasteboard { pb in
        let written = PasteboardIO.write(content, to: pb)
        #expect(written.isComplete)
        #expect(written.changeCount == pb.changeCount)
        // 書き込んだ後に他のアプリがコピーすると、番号が変わる
        pb.clearContents()
        pb.setString("other", forType: .string)
        #expect(written.changeCount != pb.changeCount)
    }
}

@Test(arguments: [.text(TextClip(plain: "mine")), .image(png: png(2, 2))] as [ClipContent])
func interruptedWriteIsDetected(content: ClipContent) throws {
    withPasteboard { pb in
        let written = PasteboardIO.write(content, to: pb, afterClear: {
            let other = NSPasteboard(name: pb.name)
            other.clearContents()
            other.setString("other", forType: .string)
        })
        #expect(!written.isComplete)
        // 割り込んだ側の番号を自分のものとせず、その内容を記録できるようにする
        #expect(written.changeCount != pb.changeCount)
    }
}

@Test(arguments: ["ConcealedType", "TransientType", "AutoGeneratedType"])
func privateContentIsSkipped(type: String) throws {
    withPasteboard { pb in
        pb.setString("password", forType: .string)
        pb.setString("", forType: .init("org.nspasteboard.\(type)"))
        #expect(PasteboardIO.capture(pb) == .skipped(.markedPrivate))
    }
}

@Test func filesAndUnknownTypesAreSkipped() throws {
    withPasteboard { pb in
        pb.writeObjects([URL(fileURLWithPath: "/tmp/a.png") as NSURL])
        #expect(PasteboardIO.capture(pb) == .skipped(.file))
        pb.clearContents()
        pb.setString("x", forType: .init("com.example.unknown"))
        #expect(PasteboardIO.capture(pb) == .skipped(.unsupported))
        pb.clearContents()
        #expect(PasteboardIO.capture(pb) == .skipped(.unsupported))
    }
}

// MARK: - アップデート

@Test func versionsAndReleases() throws {
    #expect(try #require(AppVersion("v0.9.0")) < #require(AppVersion("0.10.0")))
    #expect(AppVersion("1.2") == AppVersion("1.2.0"))
    #expect(AppVersion("1.x") == nil)
    let json = #"{"tag_name":"v1.0.0","html_url":"https://example.com/r","prerelease":%@,"draft":false}"#
    #expect(LatestRelease.parse(Data(json.replacingOccurrences(of: "%@", with: "false").utf8))?.version == AppVersion("1.0.0"))
    #expect(LatestRelease.parse(Data(json.replacingOccurrences(of: "%@", with: "true").utf8)) == nil)
}
