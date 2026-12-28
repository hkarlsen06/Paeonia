import Foundation

protocol RootSystemSideEffecting {
    func resetPushRegistrationState()
    /// Stops the partner's game Live Activities on this phone (`LiveActivityTokenService.endSession`).
    func endLiveActivitySession()
    /// The relationship the partner's game Live Activities show is gone from this phone.
    func endGameLiveActivities() async
    func reconcileDeliveredNotifications() async
    /// Removes the app icon number. Nothing waits for someone who is signed
    /// out or has no relationship, and the live feed that sets the number only
    /// runs inside one.
    func clearAppBadge()
    /// Hangs up a call on this phone and tells the server, while requests still carry the sign-in.
    func endCall() async
    /// Tells the server this person left the app, while requests still carry the sign-in, so the
    /// partner stops seeing them at once instead of 30 seconds later.
    func leaveAppPresence() async
    /// Forgets which of the partner's answers were read on this phone, for a new couple.
    func forgetSeenPartnerAnswers(ownerUserID: UUID)
    /// Unsent words in "Just us" from an earlier build were written in `coupleID`, the only couple whose
    /// chats this phone can hold.
    func claimUnsentMessages(ownerUserID: UUID, for coupleID: UUID)
}

struct LiveRootSystemSideEffects: RootSystemSideEffecting {
    var chatCache: any ThreadChatCaching = FileThreadChatCache.shared

    func resetPushRegistrationState() {
        PushRegistrationFingerprintStore.resetAll()
    }

    func endLiveActivitySession() {
        LiveActivityTokenService.shared.endSession()
    }

    func endGameLiveActivities() async {
        await GameLiveActivityController.endAll()
    }

    func reconcileDeliveredNotifications() async {
        await DeliveredNotifications.reconcile()
    }

    func clearAppBadge() {
        Task { await AppBadgeLiveFeed.clear() }
    }

    func endCall() async {
        await CallCenter.shared.endCallForLeaving()
    }

    /// Waits at most as long as hanging up does, so a stalled connection can't hold sign-out.
    func leaveAppPresence() async {
        let leave = Task {
            try? await LivePartnerPresenceGateway.make().setInApp(false, isDrawing: false, memoryPhoto: nil)
        }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(4))
            leave.cancel()
        }
        await leave.value
        timeout.cancel()
    }

    func forgetSeenPartnerAnswers(ownerUserID: UUID) {
        Task {
            await chatCache.forgetSeenPartnerAnswers(ownerUserID: ownerUserID)
            // Also when there was nothing to forget. A model that read the list before a purge emptied
            // it still holds the old one.
            LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
        }
    }

    func claimUnsentMessages(ownerUserID: UUID, for coupleID: UUID) {
        Task(priority: .utility) {
            guard await chatCache.claimUnsentMessages(ownerUserID: ownerUserID, for: coupleID) else { return }
            LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
        }
    }
}

struct NoOpRootSystemSideEffects: RootSystemSideEffecting {
    func resetPushRegistrationState() {}
    func endLiveActivitySession() {}
    func endGameLiveActivities() {}
    func reconcileDeliveredNotifications() {}
    func clearAppBadge() {}
    func endCall() {}
    func leaveAppPresence() {}
    func forgetSeenPartnerAnswers(ownerUserID _: UUID) {}
    func claimUnsentMessages(ownerUserID _: UUID, for _: UUID) {}
}
