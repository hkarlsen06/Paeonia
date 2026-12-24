import UIKit

/// What the partner's phone waits for right after pairing: this person's name, profile photo,
/// first drawing, first answer and a mark drawn before pairing. Only this phone can seal them for
/// the couple. The open app shares them when its keys open. Each step is safe to resend.
@MainActor
enum PairingShares {
    /// One round of the shares. True when one failed and `isCurrent` still holds. Content
    /// whose key this phone lost can never be shared, so that is not tried again.
    static func failed(client: PaeoniaConvexClient, isCurrent: () -> Bool) async -> Bool {
        let steps: [() async throws -> Void] = [
            { try await client.shareProfileNameIfNeeded() },
            { try await client.rewrapPrePairMedia() },
            {
                try await client.grantFirstDayAnswer(
                    replaced: { UserDefaultsFirstDayAnswerDraftStore.shared.replacedRevisions(for: $0) }
                )
            },
            { _ = try await LiveBoardGamesGateway(client: client).shareMarkDrawnBeforePairing() },
        ]
        var failed = false
        for step in steps {
            guard !Task.isCancelled, isCurrent() else { return false }
            do { try await step() } catch ContentProtectionError.missingKey {} catch { failed = true }
        }
        return failed && !Task.isCancelled && isCurrent()
    }

    /// The partner joined with this phone's code while the app was in the background. The
    /// partner check ran only once the app opened, so the partner's celebration said "Partner"
    /// and their gift waited until then, often minutes. The push's wake runs the check and one
    /// round of shares instead. A locked phone keeps the invitation secret out of reach, and
    /// the check then waits for the open app as before. The open app does this on its own.
    static func afterPartnerJoined(access: EncryptionAccess = .shared) async {
        let start = ContinuousClock.now
        guard let user = access.userID, mayGoOn(access, user: user),
              let identity = await pairedIdentity(access: access, user: user, until: start + .seconds(12)),
              let client = try? PaeoniaConvexClientProvider.shared.client() else { return }
        // Opening a new relationship's keys forgets the widget's owner, which the open app saves
        // again. The widget sync after this needs it to show the partner's drawing.
        WidgetSyncIdentityStore.shared.save(
            WidgetSyncIdentity(currentUserID: user, currentDisplayName: nil, partnerDisplayName: nil)
        )
        // iOS gives the wake about 30 seconds. After a slow check, the open app shares instead.
        guard ContinuousClock.now < start + .seconds(15) else { return }
        _ = await failed(client: client) { mayGoOn(access, user: user) && access.activeIdentity == identity }
    }

    /// The check is an exchange: each phone answers the other through the directory, which the
    /// root follows while the app runs. The wake keeps the app running until the keys open for
    /// the couple, and checks again itself in case the directory feed is not connected yet.
    private static func pairedIdentity(
        access: EncryptionAccess, user: UUID, until deadline: ContinuousClock.Instant
    ) async -> EncryptionIdentity? {
        var nextCheck = ContinuousClock.now
        while ContinuousClock.now < deadline, !Task.isCancelled, mayGoOn(access, user: user) {
            if let identity = opened(access, user: user) { return identity }
            // A check takes about a second. The last one starts early enough to end in time.
            if !access.isWorking, ContinuousClock.now >= nextCheck, ContinuousClock.now < deadline - .seconds(4) {
                nextCheck = .now + .seconds(2)
                await access.perform(.refresh)
            } else if (try? await Task.sleep(for: .milliseconds(200))) == nil {
                return nil
            }
        }
        // A check that ends just past the deadline still opened the keys.
        return Task.isCancelled || !mayGoOn(access, user: user) ? nil : opened(access, user: user)
    }

    private static func opened(_ access: EncryptionAccess, user: UUID) -> EncryptionIdentity? {
        guard let identity = access.activeIdentity, identity.coupleID != nil,
              access.canOpen(user: user, couple: identity.coupleID) else { return nil }
        return identity
    }

    /// The wake stops once the open app takes over, the phone locks, the person signs out or
    /// the check waits for them, such as to compare codes.
    private static func mayGoOn(_ access: EncryptionAccess, user: UUID) -> Bool {
        let app = UIApplication.shared
        guard app.applicationState != .active, app.isProtectedDataAvailable, access.userID == user else { return false }
        switch access.state.phase {
        case .checking, .recheckRelationship, .waitingForPartner, .awaitingConfirmation, .ready, .unavailable:
            return true
        case .setup, .repair, .missingRepairKey, .renewDevices, .recovery, .request, .verify:
            return false
        }
    }
}
