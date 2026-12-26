import ClerkKit
import Foundation

/// Configures Clerk for the app and the widget extension.
///
/// Both processes use the same keychain service and access group, so the
/// widget reads the session the app created. The publishable key comes from the
/// `PaeoniaClerkPublishableKey` Info.plist entry, which `PAEONIA_CLERK_PUBLISHABLE_KEY`
/// fills in from the xcconfig files.
nonisolated enum PaeoniaClerk {
    static let keychainService = "no.paeonia.clerk"
    static let keychainAccessGroup = "48ZSLD4RMP.no.paeonia.shared"

    /// The Clerk JWT template that Convex trusts, with a 15-minute lifetime. See
    /// `scripts/ensure-clerk-jwt-template`.
    static let convexTokenTemplate = "convex"

    @MainActor private static var isConfigured = false
    /// Coalesces concurrent template token fetches for the same Clerk session so
    /// a launch burst after >15 minutes idle makes one network call to Clerk.
    @MainActor private static var inFlightTokenFetches: [String: Task<String?, Error>] = [:]

    /// A query may reuse the bearer token after a ten-second first attempt.
    private static let httpTokenMinimumLifetime = PaeoniaConvexClient.timeoutInterval(forKind: "query")

    /// The configured key, or `nil` when the build has no Clerk key yet.
    static func publishableKey(in bundle: Bundle = .main) -> String? {
        guard
            let raw = bundle.object(forInfoDictionaryKey: "PaeoniaClerkPublishableKey") as? String,
            !raw.hasPrefix("$(")
        else {
            return nil
        }
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    /// Configures Clerk once and points the Convex client at its session.
    /// Returns `false` when no publishable key is set, so callers can fall back
    /// to the unavailable-auth path instead of touching `Clerk.shared`.
    @MainActor
    @discardableResult
    static func configureIfPossible(bundle: Bundle = .main) -> Bool {
        guard loadClerk(bundle: bundle) else {
            return false
        }
        // Again on every call, because a widget refresh may have pointed the client at a saved token.
        useToken(ofSession: nil)
        PaeoniaConvexClientProvider.shared.setSignedInCheck {
            await currentAccountID() != nil
        }
        return true
    }

    @MainActor
    private static func loadClerk(bundle: Bundle = .main) -> Bool {
        guard let key = publishableKey(in: bundle) else {
            return false
        }
        if !isConfigured {
            Clerk.configure(
                publishableKey: key,
                options: Clerk.Options(
                    keychainConfig: .init(service: keychainService, accessGroup: keychainAccessGroup)
                )
            )
            isConfigured = true
        }
        return true
    }

    /// Points the Convex client at a token from the `convex` template. The 15-minute template
    /// token is the one the live socket uses, so the two share one fetch, and a request shortly
    /// after the last one needs no new token. With `sessionID`, only a token of that session is
    /// used: the saved one while it lasts, then Clerk's. Fails locally with `notAuthenticated`
    /// when there is no such session, so a signed-out device never sends an anonymous request.
    @MainActor
    private static func useToken(ofSession sessionID: String?) {
        PaeoniaConvexClientProvider.shared.setTokenProvider {
            if let sessionID {
                if let saved = ConvexTokenStore.token(sessionID: sessionID, minimumLifetime: httpTokenMinimumLifetime) {
                    return saved
                }
                guard await loadClerk() else {
                    throw PaeoniaConvexError.notAuthenticated
                }
            }
            guard let session = await activeSession(),
                  sessionID == nil || session.id == sessionID
            else {
                throw PaeoniaConvexError.notAuthenticated
            }
            let token = try await convexToken(for: session, minimumLifetime: httpTokenMinimumLifetime)
            // Every waiter must still belong to this session when the shared fetch completes.
            guard await activeSession()?.id == session.id else {
                throw PaeoniaConvexError.notAuthenticated
            }
            // A missing token for the same active session can be an offline launch.
            guard let token else { throw URLError(.cannotLoadFromNetwork) }
            return token
        }
    }

    /// Who a widget refresh runs as.
    enum RefreshSignIn: Equatable {
        /// The session whose saved token the refresh uses. Clerk is not loaded.
        case savedToken(sessionID: String)
        /// Clerk's session, loaded from the keychain.
        case clerk

        /// A refresh signs in with the saved token while this much of it is left. It makes up
        /// to two calls, and each gives up after 20 seconds.
        private static let savedTokenMinimumLifetime: TimeInterval = 60

        /// The session a refresh can sign in as without loading Clerk: the one of `saved` while
        /// enough of its token is left.
        static func sessionWithTimeLeft(in saved: ConvexTokenStore.Entry?, now: Date) -> String? {
            guard let saved,
                  let expiresAt = ConvexTokenSchedule.expiry(ofJWT: saved.token),
                  expiresAt.timeIntervalSince(now) > savedTokenMinimumLifetime
            else {
                return nil
            }
            return saved.sessionID
        }

        /// Whether the same person is still signed in, checked again before the refresh shows
        /// anything. Signing out clears the saved token, and a new sign-in saves another session's.
        @MainActor var isCurrent: Bool {
            switch self {
            case let .savedToken(sessionID): ConvexTokenStore.reloaded()?.sessionID == sessionID
            case .clerk: PaeoniaClerk.currentAccountID() != nil
            }
        }
    }

    /// Clerk could not say who is signed in, for example offline or before the first unlock.
    struct ClerkNotLoaded: Error {}

    /// Signs a widget refresh in, or returns nil when nobody is signed in. Loading Clerk reads
    /// its keychain items and calls Clerk for its environment and client, so a saved token with
    /// time left goes first. Throws `ClerkNotLoaded` when neither says who is signed in: before the
    /// first unlock after a restart, when neither can be read, and when Clerk has not heard from its
    /// server within `loadedAccountID`'s wait.
    @MainActor
    static func signInForRefresh(now: Date = .now) async throws -> RefreshSignIn? {
        if let sessionID = RefreshSignIn.sessionWithTimeLeft(in: ConvexTokenStore.reloaded(), now: now) {
            useToken(ofSession: sessionID)
            return .savedToken(sessionID: sessionID)
        }
        // Clerk would load without a session now, and say later too that nobody is signed in.
        guard ClerkKeychainState.current() != .locked else {
            throw ClerkNotLoaded()
        }
        guard configureIfPossible() else {
            return nil
        }
        // Clerk shares only its device token between the app and the widget. Each process keeps
        // its own copy of the session, so a widget process may have none until Clerk answers
        // `GET client`, and then only waiting tells signed out from not loaded yet.
        if currentAccountID() == nil, await loadedAccountID() == nil {
            guard hasLoaded else {
                throw ClerkNotLoaded()
            }
            return nil
        }
        return .clerk
    }

    /// A token from the `convex` template for `session` with more than
    /// `minimumLifetime` seconds left. The saved one when it is still good,
    /// otherwise a new one from Clerk, which is then saved.
    @MainActor
    static func convexToken(
        for session: Session,
        minimumLifetime: TimeInterval,
        skipSaved: Bool = false
    ) async throws -> String? {
        if !skipSaved,
           let saved = ConvexTokenStore.token(sessionID: session.id, minimumLifetime: minimumLifetime) {
            return saved
        }
        if !skipSaved, let inFlight = inFlightTokenFetches[session.id] {
            return try await inFlight.value
        }
        let sessionID = session.id
        let options = Session.GetTokenOptions(
            template: convexTokenTemplate,
            // A live login may join this HTTP fetch and needs the full refresh lead.
            expirationBuffer: max(minimumLifetime, ConvexTokenSchedule.refreshLead),
            skipCache: skipSaved
        )
        let fetchTask = Task<String?, Error> { @MainActor in
            let token = try await session.getToken(options)
            // Clerk's session may have changed while the token was on its way.
            if let token, activeSession()?.id == sessionID {
                ConvexTokenStore.save(token, sessionID: sessionID)
            }
            return token
        }
        if !skipSaved {
            inFlightTokenFetches[sessionID] = fetchTask
        }
        defer {
            if !skipSaved, inFlightTokenFetches[sessionID] == fetchTask {
                inFlightTokenFetches[sessionID] = nil
            }
        }
        return try await fetchTask.value
    }

    @MainActor
    private static func activeSession() -> Session? {
        guard isConfigured, let session = Clerk.shared.session, session.status == .active else {
            return nil
        }
        return session
    }

    /// The Clerk user id when an active session is stored on this device. It
    /// needs no network call. Returns `nil` before `configureIfPossible()`.
    @MainActor
    static func currentAccountID() -> String? {
        guard isConfigured,
              let session = Clerk.shared.session,
              session.status == .active
        else {
            return nil
        }
        return Clerk.shared.user?.id
    }

    /// Whether Clerk has read its saved session, so a nil `currentAccountID()` means nobody is signed in.
    @MainActor
    static var hasLoaded: Bool {
        isConfigured && Clerk.shared.isLoaded
    }

    /// The Clerk user id once Clerk has read its saved session, waiting up to
    /// `timeout`. Work started by a launch in the background can run before
    /// Clerk has loaded.
    @MainActor
    static func loadedAccountID(timeout: Duration = .seconds(3)) async -> String? {
        guard isConfigured else {
            return nil
        }
        let deadline = ContinuousClock.now + timeout
        // Clerk has no load callback to await here, so check every 100 ms.
        while !Clerk.shared.isLoaded, ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return currentAccountID()
    }
}
