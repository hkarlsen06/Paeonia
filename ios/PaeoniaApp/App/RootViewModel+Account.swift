import AuthenticationServices
import Foundation
#if DEBUG
import OSLog
#endif

/// Account lifecycle: sign-in, profile setup, profile edits, sign-out, and
/// account deletion. Each runs as one guarded action so a second tap cannot
/// start an overlapping one.
extension RootViewModel {
    func signInWithApple(using appleSignInProvider: any AppleSignInProviding) async {
        await performSignIn(with: .apple) {
            let credential = try await appleSignInProvider.signIn()
            return try await authService.signInWithApple(credential)
        }
    }

    func signInWithGoogle() async {
        await performSignIn(with: .google) {
            try await authService.signInWithGoogle()
        }
    }

    /// Emails a sign-in code. Returns nil once the code is on its way, or what
    /// the email sheet should say instead.
    func sendEmailSignInCode(to emailAddress: String) async -> EmailSignInError? {
        do {
            try await authService.sendEmailCode(to: emailAddress)
            return nil
        } catch {
            logAuthError(error, notice: nil)
            return EmailSignInError(error)
        }
    }

    /// Signs in with the emailed code. Returns nil once signed in, or what the
    /// email sheet should say instead. The sheet shows the failure, so no banner.
    func signInWithEmailCode(_ code: String) async -> EmailSignInError? {
        // Stays set when another account action is running and this one never starts.
        var failure: EmailSignInError? = .failed(.other)
        await performSignIn(with: .email, failureNotice: { _ in nil }) {
            do {
                let session = try await authService.signInWithEmailCode(code)
                failure = nil
                return session
            } catch {
                failure = EmailSignInError(error)
                throw error
            }
        }
        return failure
    }

    /// Runs one sign-in. The sign-in screen stays up with a spinner on the
    /// tapped button until the next screen is ready (see `RootRoute.resolvingAccess`).
    private func performSignIn(
        with provider: AuthProvider,
        failureNotice: (PaeoniaFailure) -> RootNotice? = RootNotice.signInFailed,
        signIn: () async throws -> AuthSession
    ) async {
        guard !isWorking else {
            return
        }

        signingInWith = provider
        defer { signingInWith = nil }
        await performAuthAction(failureNotice: failureNotice) {
            let session = try await signIn()
            PaeoniaHaptics.signedIn()
            await apply(AuthRoute(session: session))
            await startSyncIfNeeded()
        }
    }

    func completeOnboarding(
        displayName: String,
        timeZoneID: String,
        profilePhotoData: Data?
    ) async {
        await performAuthAction(failureNotice: { _ in .onboardingFailed }) {
            let session = try await authService.completeOnboarding(
                displayName: displayName,
                timeZoneID: timeZoneID,
                profilePhotoData: profilePhotoData
            )
            welcomeFlow.profileCompleted(ownerUserID: session.id)
            await apply(AuthRoute(session: session))
            await startSyncIfNeeded()
        }
    }

    func signOut() async {
        await performAuthAction(failureNotice: { _ in .signOutFailed }) {
            // Send what still can go while requests carry the account's token.
            // The purge below removes whatever is left, as the log-out alert says.
            await syncService.flushPendingWrites(timeout: .seconds(4))
            await systemSideEffects.endCall()
            await systemSideEffects.leaveAppPresence()
            try await authService.signOut()
            await endSession(purgingLocalData: true)
        }
    }

    /// The sign-in ended while the app ran: it expired, or was ended on another
    /// device. Writes would now fail, so the person goes back to sign-in with a
    /// banner. Data saved on this phone stays, including writes waiting to be
    /// sent, so signing in again picks up where they left off. If someone else
    /// signs in instead, `apply` clears it first. Only when the server says the
    /// account was deleted, as from the person's other phone, does the data go.
    func authSessionEnded() async {
        guard !isWorking, currentSession != nil else {
            return
        }

        // Set before `endSession`, which switches to sign-in before its first
        // await, so the banner and the sign-in screen appear together.
        notice = .sessionEnded
        await endSession(purgingLocalData: false)
        let epoch = sessionEpoch
        guard await authService.accountWasDeleted(), sessionEpoch == epoch, currentSession == nil, !isWorking else {
            return
        }
        await removeDeletedAccount()
    }

    /// The server says this person's account was deleted somewhere else, such as on
    /// their other phone. Their data leaves this phone the way it does after deleting
    /// the account here, and the next person starts at welcome. Nobody is signed in
    /// when this runs, and sign-in waits until it is done, so the sign-out at the end
    /// can't end someone else's new session.
    func removeDeletedAccount() async {
        isWorking = true
        defer { isWorking = false }
        welcomeFlow.sessionEnded()
        if let owner = deviceOwnerStore.ownerUserID, let ownerUserID = UUID(uuidString: owner) {
            await purgeLocalData(of: ownerUserID)
            deviceOwnerStore.ownerUserID = nil
        }
        // Clerk may still hold the deleted account's session on this phone.
        try? await authService.signOut()
    }

    /// Deletes the account after the user confirmed it. Accounts with Apple linked
    /// sign in to Apple once more so the server can revoke Sign in with Apple. Cancelling
    /// that Apple sheet keeps the account; if Apple fails for another reason,
    /// deletion continues and the user gets the manual Apple step afterwards.
    func deleteAccount(reauthenticatingWith appleSignInProvider: any AppleSignInProviding) async {
        guard !isWorking else {
            return
        }

        // Block a second delete while the Apple sheet is up.
        isWorking = true
        var hasApple = currentSession?.provider == .apple
        if !hasApple, let appleIsLinked {
            hasApple = await appleIsLinked()
        }

        var authorizationCode: String?
        if hasApple {
            do {
                authorizationCode = try await appleSignInProvider.signIn().authorizationCode
            } catch where Self.isUserCancelledAuthError(error) {
                isWorking = false
                return
            } catch {
                authorizationCode = nil
            }
        }
        isWorking = false

        await deleteAccount(appleAuthorizationCode: authorizationCode)
    }

    func deleteAccount(appleAuthorizationCode: String? = nil) async {
        guard !isWorking else {
            return
        }

        let previousRoute = route
        isWorking = true
        notice = nil
        requiresManualAppleRevocation = false
        invalidateAccessResolution()
        leaveRelationshipSurfaces()
        route = .deletingAccount(previousRoute.session)
        // Right away, because RootView sees the new route only after this
        // request has gone out.
        PaeoniaAnalytics.stopSharingAndDeleteQueued()
        await systemSideEffects.endCall()

        do {
            let outcome = try await authService.requestAccountDeletion(
                appleAuthorizationCode: appleAuthorizationCode
            )
            requiresManualAppleRevocation = outcome == .manualAppleRevocationRequired
            await endSession(purgingLocalData: true)
        } catch {
            route = previousRoute
            notice = .deleteAccountFailed(PaeoniaFailure(error))
        }

        isWorking = false
    }

    /// Shared tail of sign-out, account deletion, and a session that ended on
    /// its own. The route changes first so the welcome screen shows while sync
    /// shuts down. `purgingLocalData` removes everything this person had on the
    /// phone; without it their data and queued writes stay for their return.
    func endSession(purgingLocalData: Bool) async {
        let owner = localOwnerUserID
        if authService is ClerkAuthService { EncryptionAccess.shared.close() }
        privacyLifecycle.cancelRecovery()
        sessionEpoch &+= 1
        // Keep queued statistics and diagnostics out of the next account.
        PaeoniaAnalytics.stopSharingAndDeleteQueued()
        stopObservingAccessChanges()
        invalidateAccessResolution()
        leaveRelationshipSurfaces()
        welcomeFlow.sessionEnded()
        route = .signedOut
        // A session that ended elsewhere still has its call running here.
        await systemSideEffects.endCall()
        await liveSync?.stop()
        if purgingLocalData {
            await resetSyncForDeparture(of: owner)
            deviceOwnerStore.ownerUserID = nil
        } else {
            await syncService.stop()
        }
        systemSideEffects.resetPushRegistrationState()
        systemSideEffects.endLiveActivitySession()
        hasStartedSync = false
        configuredSyncSession = nil
    }

    /// Nobody is signed in. A session that ended while the app was closed
    /// still has its Live Activity install on the phone, so that ends here.
    func showSignedOut() {
        if authService is ClerkAuthService { EncryptionAccess.shared.close() }
        systemSideEffects.endLiveActivitySession()
        stopObservingAccessChanges()
        invalidateAccessResolution()
        leaveRelationshipSurfaces()
        route = .signedOut
    }

    /// Before a session is used, clears what another account left on this
    /// phone (its widget drawing, partner photo, caches, and rows), exactly as
    /// signing out would have. The same person signing back in keeps it all.
    func clearDataFromAnotherAccount(before session: AuthSession) async {
        defer { deviceOwnerStore.ownerUserID = session.id }
        guard let previousOwner = localOwnerUserID,
              !AuthUserIdentity.matches(previousOwner.uuidString, session.id)
        else {
            return
        }

        if currentSession != nil {
            // A restore can change accounts without an intervening signed-out route.
            if authService is ClerkAuthService { EncryptionAccess.shared.close() }
            privacyLifecycle.cancelRecovery()
            stopObservingAccessChanges()
            invalidateAccessResolution()
            leaveRelationshipSurfaces()
            route = .launching
        }
        await purgeLocalData(of: previousOwner)
    }

    private var localOwnerUserID: UUID? {
        deviceOwnerStore.ownerUserID.flatMap(UUID.init(uuidString:))
            ?? currentSession.flatMap { UUID(uuidString: $0.id) }
    }

    /// A person can sign out at the encryption gate, before sync ever starts.
    /// The sync service purges its configured owner, even when it has no feeds.
    private func resetSyncForDeparture(of owner: UUID?) async {
        if let pending = inFlightAccessPrivacyPurge { _ = await pending.task.value }
        if let owner, configuredSyncSession?.userID != owner {
            await syncService.configure(session: SyncSession(userID: owner))
        }
        await syncService.resetForUserChange()
    }

    /// Removes everything `ownerUserID` left on this phone while nobody of theirs is
    /// signed in, exactly as signing out would have.
    private func purgeLocalData(of ownerUserID: UUID) async {
        sessionEpoch &+= 1
        // Clear their statistics and diagnostics before the next account starts.
        PaeoniaAnalytics.stopSharingAndDeleteQueued()
        await liveSync?.stop()
        await resetSyncForDeparture(of: ownerUserID)
        systemSideEffects.resetPushRegistrationState()
        systemSideEffects.endLiveActivitySession()
        hasStartedSync = false
        configuredSyncSession = nil
    }

    func dismissManualAppleRevocation() {
        requiresManualAppleRevocation = false
    }

    /// Saves the paired user's canonical profile. It reports success as soon as
    /// the profile itself is saved; sending other local changes and checking
    /// access again run afterwards without holding up the editor. It does not
    /// wait for, or refuse because of, other account work that is running.
    func updateCurrentProfile(
        displayName: String,
        profilePhotoUpdate: AuthProfilePhotoUpdate
    ) async -> Bool {
        guard !isSavingProfile, state == .paired, route.isAccessSettled else {
            return false
        }

        isSavingProfile = true
        defer { isSavingProfile = false }

        let session: AuthSession
        do {
            session = try await authService.updateProfile(
                displayName: displayName,
                profilePhotoUpdate: profilePhotoUpdate
            )
        } catch {
            logAuthError(error, notice: nil)
            return false
        }

        // The save suspended. A live access change may have moved the route on,
        // and the user may have signed out. Only refresh the session on whatever
        // route is current now; never restore the old one.
        guard let currentSession, AuthUserIdentity.matches(currentSession.id, session.id) else {
            return true
        }

        route = route.replacingSession(session)
        let epoch = sessionEpoch
        Task { [weak self] in
            guard let self else { return }
            await self.startSyncIfNeeded()
            _ = await self.syncService.runOnce(reason: .localChange)
            // Never resolve access for a session that ended in the meantime.
            guard epoch == self.sessionEpoch else { return }
            await self.resolveAccessRoute(for: session)
        }
        return true
    }

    /// `failureNotice` returns nil when the screen shows the failure itself.
    private func performAuthAction(
        failureNotice: (PaeoniaFailure) -> RootNotice?,
        action: () async throws -> Void
    ) async {
        guard !isWorking else {
            return
        }

        isWorking = true
        notice = nil

        do {
            try await action()
        } catch where Self.isUserCancelledAuthError(error) {
            logAuthError(error, notice: nil)
        } catch {
            let failureNotice = failureNotice(PaeoniaFailure(error))
            logAuthError(error, notice: failureNotice)
            notice = failureNotice
        }

        isWorking = false
    }

    private static func isUserCancelledAuthError(_ error: Error) -> Bool {
        let nsError = error as NSError
        // Apple's sheet and the Google web sheet (Clerk) report a dismissal differently.
        return (nsError.domain == ASAuthorizationError.errorDomain
            && nsError.code == ASAuthorizationError.canceled.rawValue)
            || (nsError.domain == ASWebAuthenticationSessionError.errorDomain
                && nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue)
    }

    func logAuthError(_ error: Error, notice: RootNotice?) {
        #if DEBUG
        logger.error("Auth action failed (notice shown: \(notice != nil)): \(error.logDescription, privacy: .public)")
        #endif
    }
}
