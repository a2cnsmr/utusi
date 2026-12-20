import Foundation

/// UserDefaults に保存する設定
final class Settings: ObservableObject {
    private let defaults: UserDefaults

    @Published var hotKey: HotKey {
        didSet { defaults.set(try? JSONEncoder().encode(hotKey), forKey: "hotKey") }
    }
    /// 記録しないアプリの Bundle ID
    @Published var excludedApps: [String] {
        didSet { defaults.set(excludedApps, forKey: "excludedApps") }
    }
    @Published var isPaused: Bool {
        didSet { defaults.set(isPaused, forKey: "isPaused") }
    }
    var didExplainAccessibility: Bool {
        get { defaults.bool(forKey: "didExplainAccessibility") }
        set { defaults.set(newValue, forKey: "didExplainAccessibility") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hotKey = defaults.data(forKey: "hotKey").flatMap { try? JSONDecoder().decode(HotKey.self, from: $0) } ?? .initial
        excludedApps = defaults.stringArray(forKey: "excludedApps") ?? []
        isPaused = defaults.bool(forKey: "isPaused")
    }
}
