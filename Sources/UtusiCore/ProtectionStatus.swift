import Combine
import Foundation

/// 「パスワードで保護」の状態を画面に伝える（SPEC 4.9）。時間のかかる処理は裏で行う
public final class Protection: ObservableObject {
    @Published public private(set) var state: ProtectionState
    @Published public private(set) var isBusy = false
    private let store: Store

    public init(store: Store) {
        self.store = store
        state = store.protection
    }

    /// 終わったらメインスレッドで結果を渡す
    public func run<T>(_ work: @escaping (Store) throws -> T, then done: @escaping (Result<T, Error>) -> Void) {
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
