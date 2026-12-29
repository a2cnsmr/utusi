import AppKit

/// クリップボードの変化を見て履歴に記録する（SPEC 4.4, 6）
public final class ClipboardMonitor {
    /// 履歴が変わった時、お知らせが変わった時に呼ぶ（メインスレッド）
    public var onChange: () -> Void = {}
    /// 最後のコピーを記録できなかった理由。次に記録できたら消える
    public private(set) var notice: String?

    private let store: Store
    private let isPaused: () -> Bool
    private let excludedApps: () -> [String]
    private let pasteboard = NSPasteboard.general
    private var lastChange = NSPasteboard.general.changeCount
    private var timer: Timer?
    private var activation: NSObjectProtocol?
    /// 前回の確認以降に最前面だったアプリ。コピー直後にアプリを切り替えても除外できるようにする
    private var recentApps: Set<String> = []
    /// 画像の変換などで画面を止めないよう、記録は別のスレッドで順番に行う
    private let queue = DispatchQueue(label: "utusi.record", qos: .utility)

    /// - Parameters:
    ///   - isPaused: 記録を一時停止しているか。確認のたびに呼ぶ
    ///   - excludedApps: 記録しないアプリの Bundle ID。確認のたびに呼ぶ
    public init(store: Store, isPaused: @escaping () -> Bool, excludedApps: @escaping () -> [String]) {
        self.store = store
        self.isPaused = isPaused
        self.excludedApps = excludedApps
    }

    /// 始める前にコピーされていた内容は記録しない
    public func start() {
        guard timer == nil else { return }
        lastChange = pasteboard.changeCount
        noteFrontmost()
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.noteFrontmost() }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.poll() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 自分の書き込みは記録しない。途中で他のアプリに書き換えられたら、その内容は次の確認で記録する
    public func write(_ content: ClipContent) -> PasteboardWrite {
        poll() // 直前のコピーを取りこぼさない
        let written = PasteboardIO.write(content, to: pasteboard)
        lastChange = written.changeCount
        return written
    }

    /// 記録待ちのものも含めて消す
    public func deleteAllHistory() throws {
        try queue.sync { try store.deleteAllHistory() }
        notice = nil
        onChange()
    }

    private func noteFrontmost() {
        if let id = NSWorkspace.shared.frontmostApplication?.bundleIdentifier { recentApps.insert(id) }
    }

    private func poll() {
        let apps = recentApps
        recentApps = []
        noteFrontmost()
        guard pasteboard.changeCount != lastChange else { return }
        lastChange = pasteboard.changeCount
        guard !isPaused() else { return }
        let excluded = excludedApps()
        guard apps.union(recentApps).isDisjoint(with: excluded) else { return }
        if !excluded.isEmpty, let source = PasteboardIO.declaredSource(pasteboard), excluded.contains(source) { return }

        let capture = PasteboardIO.capture(pasteboard)
        switch capture {
        case .skipped: return
        case .unreadable: finish(notice: "前回のコピーを読み取れませんでした。システム設定でクリップボードの読み取りが許可されているか確認してください")
        case .text, .image:
            queue.async { [self] in
                let notice = record(capture)
                DispatchQueue.main.async { self.finish(notice: notice) }
            }
        }
    }

    private func record(_ capture: Capture) -> String? {
        do {
            let result: Store.AddResult
            switch capture {
            case .text(let clip): result = try store.addText(clip)
            case .image(let data): result = try store.addImage(data)
            case .skipped, .unreadable: return nil
            }
            guard case .tooLarge(let bytes, let limit) = result else { return nil }
            func mb(_ n: Int) -> String { String(format: "%.1f MB", Double(n) / 1_048_576) }
            return "前回のコピーは大きすぎるため記録していません（\(mb(bytes))、上限 \(mb(limit))）"
        } catch {
            return "前回のコピーを記録できませんでした"
        }
    }

    private func finish(notice: String?) {
        self.notice = notice
        onChange()
    }
}
