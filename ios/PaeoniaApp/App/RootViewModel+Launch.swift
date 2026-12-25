import Foundation

/// The launch path: the session restore that starts before the scene exists,
/// and the route it produces. The saved Home preview that covers the wait is in
/// `RootViewModel+AccessResolution.swift`.
extension RootViewModel {
    /// Starts the session restore, which is the one server call a signed-in
    /// launch needs, before the scene and `RootView` exist. `start` then awaits
    /// it. Also reads the state saved on this phone, so Home can open the moment
    /// `start` runs. Call once, as early as the app can.
    ///
    /// Does nothing while the saved sign-in cannot be read. The restore would find
    /// no session, clear the saved profile and later send the person to sign-in.
    /// A screen shows only on an unlocked phone, so `start` restores it then.
    func beginLaunch() {
        guard launchRestore == nil, storedSessionIsReadable() else {
            return
        }

        launchRestore = startRestore()
        savedLaunchState = Task { await loadSavedLaunchState() }
    }

    private func startRestore() -> Task<Result<RestoredSession?, any Error>, Never> {
        let authService = authService
        return Task {
            do {
                return .success(try await authService.restoreSession())
            } catch {
                return .failure(error)
            }
        }
    }

    /// The keys changed while the call ran, such as after a partner ended the relationship,
    /// which cut it off. They settle within a moment, and this is how the route learns.
    private func restoreRetryingKeyChange() async -> Result<RestoredSession?, any Error> {
        let restore = launchRestore ?? startRestore()
        launchRestore = nil
        var result = await restore.value
        for delay in [Duration.milliseconds(500), .seconds(2)] {
            guard case let .failure(error) = result, error is ContentProtectionError,
                  (try? await Task.sleep(for: delay)) != nil else { break }
            result = await startRestore().value
        }
        return result
    }

    /// Restores the session at launch, or when no session is on screen.
    func refreshAuthRoute() async {
        let asked = (accessResolutionGeneration, route)
        let result = await restoreRetryingKeyChange()
        // A key change also cancels the unlock that asked, and the one that replaces it asks
        // again. A failure cut off that way says nothing about the session.
        if case .failure = result, Task.isCancelled { return }
        do {
            let restored = try result.get()
            // Another answer came in meanwhile, and this one can be from before it, such as from before
            // a pairing. Without `launchAccess` the server is asked again.
            let isLatest = asked == (accessResolutionGeneration, route)
            await apply(AuthRoute(session: restored?.session), launchAccess: isLatest ? restored?.access : nil)
            if restored == nil { await removeDataOfEndedSession() }
            // Clerk may have dropped the session of an account deleted elsewhere before this launch.
            if restored == nil, !isWorking, await authService.accountWasDeleted(), currentSession == nil, !isWorking {
                await removeDeletedAccount()
            }
        } catch where AccountDeletedSignal.matches(error) {
            // The account was deleted elsewhere while this phone was away.
            if currentSession != nil {
                await endSession(purgingLocalData: false)
            } else {
                showSignedOut()
            }
            await removeDeletedAccount()
        } catch {
            // A saved preview of Home counts as no session here. The restore
            // that should have confirmed it failed, so it must not stay up.
            guard currentSession == nil || route.isResolvingAccess else {
                // Never sign someone out because a check failed. The live
                // session watch notices a session that really ended.
                logAuthError(error, notice: nil)
                return
            }
            stopObservingAccessChanges()
            invalidateAccessResolution()
            leaveRelationshipSurfaces()
            route = .signedOut
            notice = .sessionLoadFailed
        }
    }
}
