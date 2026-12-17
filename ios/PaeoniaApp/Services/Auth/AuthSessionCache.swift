import Foundation

/// Keeps the last profile Convex returned, keyed by the Clerk account that owns
/// it, so the app can open offline.
protocol AuthSessionCaching: Actor {
    func load(accountID: String) -> AuthSession?
    func save(_ session: AuthSession, accountID: String)
    func clear()
}

/// User ids cross JSON and the Convex client. UUID text is case-insensitive, so
/// identity checks must compare parsed UUID values rather than their transport
/// spelling. The exact fallback keeps local development
/// identities usable without making two different opaque ids equivalent.
nonisolated enum AuthUserIdentity {
    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        if let lhsUUID = UUID(uuidString: lhs),
           let rhsUUID = UUID(uuidString: rhs) {
            return lhsUUID == rhsUUID
        }

        return lhs == rhs
    }
}

nonisolated enum AuthSessionFallbackPolicy {
    /// Only failures that say nothing about the session may use the last
    /// server-verified profile, such as transport failures. A
    /// backend authorization, missing-row, or decoding error must fail closed
    /// instead of reviving cached access after the backend rejected the profile.
    /// A server that is restarting or overloaded (5xx, 408, 429) did not reject
    /// anything, so it counts as a transport failure. Without this, a deploy
    /// during a cold launch signs the person out. Neither did a function that
    /// timed out or crashed: the backend refuses only with a coded `ConvexError`,
    /// so an error without a code is the server failing, not a refusal.
    /// A `ContentProtectionError` is not a refusal either. The server answered,
    /// and this phone threw the reply away. Either its keys changed while the call
    /// was open, which happens when the first key check at launch finishes first,
    /// or a sealed name in the reply did not open. The cached profile is one this
    /// phone already checked, so a forged name in the reply is never shown.
    static func allowsCachedSession(for error: any Error) -> Bool {
        if error is ContentProtectionError {
            return true
        }
        if case let PaeoniaConvexError.http(status, _) = error {
            return status >= 500 || status == 408 || status == 429
        }
        if case PaeoniaConvexError.server(code: nil, _) = error {
            return true
        }
        guard let urlError = error as? URLError else {
            // ClerkKit and Foundation can wrap a URLError inside an outer error.
            // Unwrap so an offline token fetch never wipes the cached session.
            if let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? any Error {
                return allowsCachedSession(for: underlying)
            }
            return false
        }

        return switch urlError.code {
        case .notConnectedToInternet,
             .networkConnectionLost,
             .timedOut,
             .cannotFindHost,
             .cannotConnectToHost,
             .dnsLookupFailed,
             .internationalRoamingOff,
             .dataNotAllowed,
             .secureConnectionFailed,
             .cannotLoadFromNetwork:
            true
        default:
            false
        }
    }
}

actor TransientAuthSessionCache: AuthSessionCaching {
    private var stored: (session: AuthSession, accountID: String)?

    func load(accountID: String) -> AuthSession? {
        guard let stored, stored.accountID == accountID else {
            return nil
        }
        return stored.session
    }

    func save(_ session: AuthSession, accountID: String) {
        stored = (session, accountID)
    }

    func clear() {
        stored = nil
    }
}

actor UserDefaultsAuthSessionCache: AuthSessionCaching {
    static let shared = UserDefaultsAuthSessionCache()

    private struct StoredSession: Codable {
        let accountID: String
        let id: String
        let provider: AuthProvider
        let displayName: String?
        let timeZoneID: String?
        let customProfilePhotoAssetID: UUID?
        let providerProfilePhotoAssetID: UUID?
        let profileStatus: AuthProfileStatus

        init(_ session: AuthSession, accountID: String) {
            self.accountID = accountID
            id = session.id
            provider = session.provider
            displayName = session.displayName
            timeZoneID = session.timeZoneID
            customProfilePhotoAssetID = session.customProfilePhotoAssetID
            providerProfilePhotoAssetID = session.providerProfilePhotoAssetID
            profileStatus = session.profileStatus
        }

        var session: AuthSession {
            AuthSession(
                id: id,
                provider: provider,
                displayName: displayName,
                timeZoneID: timeZoneID,
                profilePhotoAssetID: nil,
                profileStatus: profileStatus,
                customProfilePhotoAssetID: customProfilePhotoAssetID,
                providerProfilePhotoAssetID: providerProfilePhotoAssetID
            )
        }
    }

    private let defaults: UserDefaults
    private let key: String

    init(
        defaults: UserDefaults = .standard,
        key: String = "auth.cachedSession.v2"
    ) {
        self.defaults = defaults
        self.key = key
    }

    func load(accountID: String) -> AuthSession? {
        guard let data = try? defaults.privateData(forKey: key),
              let storedSession = try? JSONDecoder().decode(StoredSession.self, from: data),
              storedSession.accountID == accountID
        else {
            return nil
        }

        return storedSession.session
    }

    func save(_ session: AuthSession, accountID: String) {
        guard let data = try? JSONEncoder().encode(StoredSession(session, accountID: accountID)) else {
            return
        }

        try? defaults.setPrivateData(data, forKey: key)
    }

    /// A late sign-out purge must not clear a different account that just signed in.
    func clear(ownerUserID: UUID) {
        guard let data = try? defaults.privateData(forKey: key),
              let session = try? JSONDecoder().decode(StoredSession.self, from: data),
              AuthUserIdentity.matches(session.id, ownerUserID.uuidString) else { return }
        clear()
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }
}
