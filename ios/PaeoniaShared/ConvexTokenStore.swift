import Foundation
import Security
import Synchronization

/// The last token from Clerk's `convex` template, kept in the keychain with the
/// Clerk session it belongs to. Clerk keeps template tokens in memory only, so
/// without this every launch fetched a new one first, and on a phone that took
/// 260 to 410 ms with every launch call waiting on it. A launch within the
/// token's 15 minutes now skips that fetch.
///
/// The app and its extensions share the item through Clerk's access group. It is
/// readable after the first unlock, like Clerk's own session.
nonisolated enum ConvexTokenStore {
    struct Entry: Codable, Equatable {
        let sessionID: String
        let token: String
    }

    private static let service = "no.paeonia.convex-token"
    private static let account = "convex"
    /// The keychain is read once per process. Later reads and every save go through this copy.
    private static let memory = Mutex<Entry??>(nil)
    /// The entry Clerk's logout cleared last, in memory only, until the next save. The logout
    /// can run before the app asks whether the account behind the ended session was deleted.
    private static let ended = Mutex<Entry?>(nil)

    /// The saved token for `sessionID` while more than `minimumLifetime` seconds of it are left.
    static func token(sessionID: String, minimumLifetime: TimeInterval, now: Date = .now) -> String? {
        guard currentEntry()?.sessionID == sessionID else {
            return nil
        }
        return lastToken(minimumLifetime: minimumLifetime, now: now)
    }

    /// The token of the session that ended last while more than `minimumLifetime` seconds of it
    /// are left, even after Clerk's logout cleared it. Only for asking the server whether the
    /// account behind that session was deleted (`ClerkAuthService.accountWasDeleted`).
    static func endedSessionToken(minimumLifetime: TimeInterval, now: Date = .now) -> String? {
        guard let entry = ended.withLock({ $0 }) ?? currentEntry(),
              let expiresAt = ConvexTokenSchedule.expiry(ofJWT: entry.token),
              expiresAt.timeIntervalSince(now) > minimumLifetime
        else {
            return nil
        }
        return entry.token
    }

    /// The saved token, read from the keychain again, because another process, such as the app
    /// signing out, may have replaced or cleared it since this one last read it. Nil when nothing
    /// is saved or the phone has not been unlocked since it restarted.
    static func reloaded() -> Entry? {
        let entry = readKeychain()
        if entry != nil {
            memory.withLock { $0 = .some(entry) }
        }
        return entry
    }

    private static func lastToken(minimumLifetime: TimeInterval, now: Date) -> String? {
        guard let entry = currentEntry(),
              let expiresAt = ConvexTokenSchedule.expiry(ofJWT: entry.token),
              expiresAt.timeIntervalSince(now) > minimumLifetime
        else {
            return nil
        }
        return entry.token
    }

    static func save(_ token: String, sessionID: String) {
        let entry = Entry(sessionID: sessionID, token: token)
        ended.withLock { $0 = nil }
        let changed = memory.withLock { cached in
            defer { cached = .some(entry) }
            return cached != .some(entry)
        }
        guard changed, let data = try? JSONEncoder().encode(entry) else {
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(baseQuery.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    /// Called when the account leaves this phone, so the next person never sends with it.
    /// Clerk's logout keeps the token for `endedSessionToken`, and the privacy purge does not.
    static func clear(keepingEndedSession: Bool = false) {
        let removed = keepingEndedSession ? currentEntry() : nil
        ended.withLock { $0 = keepingEndedSession ? (removed ?? $0) : nil }
        memory.withLock { $0 = .some(nil) }
        SecItemDelete(baseQuery as CFDictionary)
    }

    private static func currentEntry() -> Entry? {
        if let cached = memory.withLock({ $0 }) {
            return cached
        }
        let entry = readKeychain()
        // A locked phone reads nothing. Keep asking until a read succeeds.
        if entry != nil {
            memory.withLock { $0 = .some(entry) }
        }
        return entry
    }

    private static func readKeychain() -> Entry? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else {
            return nil
        }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: PaeoniaClerk.keychainAccessGroup,
        ]
    }
}
