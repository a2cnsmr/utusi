import Foundation

/// スニペットの読み込み・書き出しに使う JSON（SPEC 4.8）。Raycast と同じ、name と text を持つ項目の配列
public enum SnippetFile {
    public struct Entry: Hashable, Sendable {
        public let name: String
        public let body: String

        public init(name: String, body: String) {
            self.name = name
            self.body = body
        }
    }

    public struct Contents: Equatable, Sendable {
        /// 登録できる項目。ファイルの中での重複は除いてある
        public var entries: [Entry] = []
        /// 名前か本文がなく、読み込めない項目の数
        public var invalidCount = 0
        /// キーワードがあった項目の数（キーワードは読み込まない）
        public var keywordCount = 0
    }

    public enum ReadError: Error { case invalidFormat }

    public static func read(_ data: Data) throws -> Contents {
        guard let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw ReadError.invalidFormat }
        var result = Contents()
        var seen = Set<Entry>()
        for item in items {
            // 登録画面と同じく、名前の前後の空白は除き、空の名前や本文は受け付けない
            let name = (item["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let body = item["text"] as? String ?? ""
            guard !name.isEmpty, !body.allSatisfy(\.isWhitespace) else {
                result.invalidCount += 1
                continue
            }
            let entry = Entry(name: name, body: body)
            guard seen.insert(entry).inserted else { continue }
            result.entries.append(entry)
            if let keyword = item["keyword"] as? String, !keyword.isEmpty { result.keywordCount += 1 }
        }
        return result
    }

    public static func write(_ snippets: [Snippet]) throws -> Data {
        struct Item: Encodable {
            let name: String
            let text: String
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(snippets.map { Item(name: $0.name, text: $0.body) })
    }

    /// Raycast の変数（{date} や {argument name="x"} など）を含むか。utusi ではただの文字になる
    public static func hasPlaceholder(_ body: String) -> Bool {
        body.range(of: #"\{(clipboard|cursor|date|time|datetime|day|uuid|random|argument|selection|calculator|browser-tab|snippet)\b[^{}]*\}"#,
                   options: .regularExpression) != nil
    }
}
