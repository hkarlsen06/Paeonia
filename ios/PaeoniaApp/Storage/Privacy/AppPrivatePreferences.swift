import CryptoKit
import Foundation

/// Defaults are backed up independently of the app's file protection policy.
/// Bind each record to its existing key, including its owner where present.
nonisolated enum AppPrivatePreferences {
    private static let format = Data("paeonia.preferences.v1\0".utf8)
    private static let migrated = "paeonia.protectedPreferences.migrated.v1"

    private static let fixed: Set<String> = [
        "auth.cachedSession.v2", "paeonia.pairing.pendingJoinInviteCode",
        "paeonia.welcome.carriedDoodle", "paeonia.welcome.startDate", "paeonia.welcome.inviterSetup",
    ]
    private static let scoped = [
        "paeonia.firstDay.answerDrafts.", "paeonia.dailyChallenge.drafts.v2.",
        "paeonia.memories.draft.v2.", "paeonia.pairing.invite.",
    ]

    static func migrate(in defaults: UserDefaults) throws {
        guard !defaults.bool(forKey: migrated) else { return }
        var failure: (any Error)?
        for key in defaults.dictionaryRepresentation().keys where fixed.contains(key) || scoped.contains(where: {
            key.hasPrefix($0)
        }) {
            // One damaged record cannot prevent protection of unrelated preferences.
            do {
                _ = try read(key, in: defaults)
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
        defaults.set(true, forKey: migrated)
    }

    static func read(_ key: String, in defaults: UserDefaults) throws -> Data? {
        guard let stored = defaults.object(forKey: key) else { return nil }
        if let bytes = stored as? Data, bytes.starts(with: format) {
            return try open(bytes, key: key)
        }
        guard !defaults.bool(forKey: migrated) else { throw CocoaError(.fileReadCorruptFile) }
        // The previous builds stored JSON, a first-day dictionary or a pairing code.
        let clear: Data
        switch stored {
        case let data as Data: clear = data
        case let text as String: clear = Data(text.utf8)
        case let answers as [String: String]: clear = try JSONEncoder().encode(answers)
        default: throw CocoaError(.fileReadCorruptFile)
        }
        defaults.set(try seal(clear, key: key), forKey: key)
        return clear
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
