import CryptoKit
import Foundation

/// Defaults are backed up independently of the app's file protection policy.
/// Bind each record to its existing key, including its owner where present.
nonisolated enum AppPrivatePreferences {
    private static let format = Data("paeonia.preferences.v1\0".utf8)

    static func read(_ key: String, in defaults: UserDefaults) throws -> Data? {
        guard let stored = defaults.object(forKey: key) else { return nil }
        guard let bytes = stored as? Data, bytes.starts(with: format) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try open(bytes, key: key)
    }

    /// Opens what `seal` made for the same `key`.
    static func open(_ sealed: Data, key: String) throws -> Data {
        guard sealed.starts(with: format) else { throw CryptoKitError.incorrectParameterSize }
        return try AES.GCM.open(
            AES.GCM.SealedBox(combined: sealed.dropFirst(format.count)),
            using: AppPreferenceKey.load(create: false), authenticating: format + Data(key.utf8)
        )
    }

    static func seal(_ clear: Data, key: String) throws -> Data {
        let box = try AES.GCM.seal(
            clear, using: AppPreferenceKey.load(create: true), authenticating: format + Data(key.utf8)
        )
        guard let combined = box.combined else { throw CocoaError(.fileWriteUnknown) }
        return format + combined
    }
}

nonisolated extension UserDefaults {
    func privateData(forKey key: String) throws -> Data? {
        try AppPrivatePreferences.read(key, in: self)
    }

    func privateString(forKey key: String) -> String? {
        guard let bytes = try? privateData(forKey: key) else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    func setPrivateData(_ clear: Data?, forKey key: String) throws {
        guard let clear else { return removeObject(forKey: key) }
        set(try AppPrivatePreferences.seal(clear, key: key), forKey: key)
    }
}
