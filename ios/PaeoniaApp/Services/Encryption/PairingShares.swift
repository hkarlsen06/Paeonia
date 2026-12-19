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
            { try await client.grantFirstDayAnswer() },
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
        guard UIApplication.shared.applicationState != .active, access.userID != nil,
              let identity = await pairedIdentity(access: access, within: .seconds(12)),
              let client = try? PaeoniaConvexClientProvider.shared.client() else { return }
        _ = await failed(client: client) { access.activeIdentity == identity }
    }

    /// The check is an exchange: each phone answers the other through the directory, which the
    /// root follows while the app runs. The wake keeps the app running until the keys open for
    /// the couple, and checks again itself in case the directory feed is not connected yet.
    private static func pairedIdentity(access: EncryptionAccess, within limit: Duration) async -> EncryptionIdentity? {
        let deadline = ContinuousClock.now + limit
        var nextCheck = ContinuousClock.now
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if let user = access.userID, let identity = access.activeIdentity, identity.coupleID != nil,
               access.canOpen(user: user, couple: identity.coupleID) {
                return identity
            }
            if !access.isWorking, ContinuousClock.now >= nextCheck {
                nextCheck = .now + .seconds(2)
                await access.perform(.refresh)
            } else if (try? await Task.sleep(for: .milliseconds(200))) == nil {
                return nil
            }
        }
        return nil
    }
}
