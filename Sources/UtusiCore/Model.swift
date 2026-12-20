import Foundation

public struct Snippet: Equatable, Identifiable, Sendable {
    public let id: Int64
    public var name: String
    public var body: String

    public init(id: Int64, name: String, body: String) {
        self.id = id
        self.name = name
        self.body = body
    }
}

/// 書式付きのテキスト
public struct TextClip: Equatable, Sendable {
    public var plain: String
    public var rtf: Data?
    public var html: Data?

    public init(plain: String, rtf: Data? = nil, html: Data? = nil) {
        self.plain = plain
        self.rtf = rtf
        self.html = html
    }
}

/// クリップボードへ書き戻せる内容
public enum ClipContent: Equatable, Sendable {
    case text(TextClip)
    case image(png: Data)
}

/// 一覧に出す履歴1件。本文は先頭だけを持つ
public struct HistoryItem: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case text(preview: String)
        case image(width: Int, height: Int, thumbnail: URL)
    }
    public let id: Int64
    public let kind: Kind
    public let date: Date
}

public enum Limits {
    public static let historyCount = 50
    public static let textBytes = 5 * 1024 * 1024
    public static let imageBytes = 50 * 1024 * 1024
}

/// 一覧の検索。大文字・小文字と、全角・半角は区別しない
public func matches(_ query: String, in text: String) -> Bool {
    query.isEmpty || text.range(of: query, options: [.caseInsensitive, .widthInsensitive]) != nil
}
