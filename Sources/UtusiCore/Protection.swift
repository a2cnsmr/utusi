import CommonCrypto
import CryptoKit
import Foundation

/// 「パスワードで保護」の状態（SPEC 4.9）
public enum ProtectionState: Sendable {
    case off
    /// パスワードの入力待ち。内容は読み書きできない
    case locked
    case unlocked
}

public enum PasswordRule {
    public static let minimumLength = 12
    public static func accepts(_ password: String) -> Bool { password.count >= minimumLength }
}

/// データの鍵から、用途ごとに分けた鍵
struct Keys {
    let content: SymmetricKey
    let hash: SymmetricKey

    init(dataKey: SymmetricKey) {
        func derive(_ use: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: dataKey, info: Data("utusi.\(use).v1".utf8), outputByteCount: 32)
        }
        content = derive("content")
        hash = derive("hash")
    }
}

/// パスワードで包んだデータの鍵。パスワードそのものは、どこにも保存しない
struct Vault {
    static let iterations = 600_000
    private static let label = Data("utusi.vault.v1".utf8)

    let salt: Data
    let iterations: Int
    let wrappedKey: Data

    static func create(password: String) throws -> (vault: Vault, keys: Keys) {
        let dataKey = SymmetricKey(size: .bits256)
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let box = try AES.GCM.seal(dataKey.withUnsafeBytes { Data($0) },
                                   using: passwordKey(password, salt: salt, iterations: iterations), authenticating: label)
        return (Vault(salt: salt, iterations: iterations, wrappedKey: box.combined!), Keys(dataKey: dataKey))
    }

    /// パスワードが違う時は nil
    func open(password: String) throws -> Keys? {
        guard salt.count >= 16, (100_000...10_000_000).contains(iterations),
              let box = try? AES.GCM.SealedBox(combined: wrappedKey) else { throw StoreError.damaged }
        let key = try Self.passwordKey(password, salt: salt, iterations: iterations)
        return (try? AES.GCM.open(box, using: key, authenticating: Self.label)).map { Keys(dataKey: SymmetricKey(data: $0)) }
    }

    /// 総当たりに時間がかかるよう、計算を繰り返して鍵を作る
    private static func passwordKey(_ password: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        // 入力方法による文字の表し方の違いをなくす
        let bytes = Array(password.precomposedStringWithCompatibilityMapping.utf8)
        var out = [UInt8](repeating: 0, count: 32)
        defer { out.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
        let status = bytes.withUnsafeBytes { p in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), p.bindMemory(to: CChar.self).baseAddress, p.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, s.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations), &out, out.count)
            }
        }
        guard status == kCCSuccess else { throw StoreError.damaged }
        return SymmetricKey(data: out)
    }
}

/// 保存する値の変換。保護がオフなら、そのまま通す。
/// `place`（列名と行の番号、またはファイル名）も認証に含め、別の場所の値と入れ替えられたら読めないようにする
struct Codec {
    let keys: Keys?
    /// 0.3.0 の形式（user_version 2）は行の番号を含まない。読み込んで新しい形式に移す時だけ false
    var bindsRow = true

    private func place(_ column: String, _ row: Int64) -> String { bindsRow ? "\(column)#\(row)" : column }

    func seal(_ data: Data, _ place: String) throws -> Data {
        guard let keys else { return data }
        return try AES.GCM.seal(data, using: keys.content, authenticating: Data(place.utf8)).combined!
    }

    func open(_ data: Data, _ place: String) throws -> Data {
        guard let keys else { return data }
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: keys.content, authenticating: Data(place.utf8))
        } catch {
            throw StoreError.damaged
        }
    }

    func value(_ text: String?, _ column: String, row: Int64) throws -> SQLValue {
        guard let text else { return .null }
        return keys == nil ? .text(text) : .blob(try seal(Data(text.utf8), place(column, row)))
    }

    func value(_ data: Data?, _ column: String, row: Int64) throws -> SQLValue {
        guard let data else { return .null }
        return .blob(try seal(data, place(column, row)))
    }

    func text(_ data: Data?, _ column: String, row: Int64) throws -> String? {
        try data.map { String(decoding: try open($0, place(column, row)), as: UTF8.self) }
    }

    func data(_ data: Data?, _ column: String, row: Int64) throws -> Data? {
        try data.map { try open($0, place(column, row)) }
    }

    /// 同じ内容を見つけるための値。保護中は鍵がないと計算できず、内容を推測して確かめることもできない
    func hash(_ kind: String, _ data: Data) -> String {
        let bytes: any Sequence<UInt8> = if let keys {
            HMAC<SHA256>.authenticationCode(for: Data((kind + ":").utf8) + data, using: keys.hash)
        } else {
            SHA256.hash(data: data)
        }
        return kind + ":" + bytes.map { String(format: "%02x", $0) }.joined()
    }
}
