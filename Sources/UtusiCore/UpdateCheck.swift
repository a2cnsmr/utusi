import Foundation

/// 「1.2.3」「v1.2.3」の形のバージョン。数字の並びで比べる（SPEC 4.7）
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ string: String) {
        var s = string.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("v") || s.hasPrefix("V") { s.removeFirst() }
        let parts = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        self.parts = parts.compactMap { $0 }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    /// 足りない桁は 0 とみなす（1.2 と 1.2.0 は同じ）
    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0, y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}

/// GitHub の最新の正式版（試用版・下書きは含まない）
public struct LatestRelease: Sendable {
    public let version: AppVersion
    public let pageURL: URL

    /// 公開リポジトリなのでログインは不要（1時間に60回まで）
    public static let apiURL = URL(string: "https://api.github.com/repos/a2cnsmr/utusi/releases/latest")!

    /// `releases/latest` の応答を読む。この API は試用版と下書きを返さないが、念のためここでも除く
    public static func parse(_ data: Data) -> LatestRelease? {
        struct Body: Decodable {
            let tag_name: String
            let html_url: URL
            let prerelease: Bool?
            let draft: Bool?
        }
        guard let b = try? JSONDecoder().decode(Body.self, from: data),
              b.prerelease != true, b.draft != true,
              let v = AppVersion(b.tag_name) else { return nil }
        return LatestRelease(version: v, pageURL: b.html_url)
    }
}

public enum UpdateCheckResult: Sendable {
    case newer(LatestRelease)
    case upToDate(LatestRelease)
    /// 正式版がまだ公開されていない
    case noRelease
}

public enum UpdateCheckError: Error, Sendable {
    case unknownCurrentVersion
    case badResponse(status: Int)
}

public enum UpdateChecker {
    /// 今のバージョンと、GitHub の最新の正式版を比べる
    public static func check(current: String?, session: URLSession = .shared) async throws -> UpdateCheckResult {
        guard let current = current.flatMap(AppVersion.init) else { throw UpdateCheckError.unknownCurrentVersion }
        var req = URLRequest(url: LatestRelease.apiURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("utusi/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return .noRelease } // 正式版が1つもない
        guard status == 200 else { throw UpdateCheckError.badResponse(status: status) }
        guard let latest = LatestRelease.parse(data) else { return .noRelease }
        return current < latest.version ? .newer(latest) : .upToDate(latest)
    }
}
