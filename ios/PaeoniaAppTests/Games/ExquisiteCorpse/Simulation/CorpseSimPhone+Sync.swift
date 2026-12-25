import Foundation
import PencilKit
@testable import PaeoniaApp

extension CorpseSimPhone {
    /// Delivers the server's state as the `exquisiteCorpse:get_exquisite_corpse`
    /// and `games:get_games_overview` subscriptions would.
    func feedTick() async {
        let isUp = isAlive && isForeground && network.isOnline && !isFeedOutage
        guard isUp else {
            feedWasUp = false
            return
        }
        if !feedWasUp {
            // A new subscription starts from the current value.
            feedWasUp = true
            feedQueue = []
            feedCapturedVersion = -1
        }
        if server.viewVersion != feedCapturedVersion {
            feedCapturedVersion = server.viewVersion
            feedQueue.append((server.state(for: userID), server.overview(for: userID)))
        }
        guard !feedQueue.isEmpty else { return }
        let (state, overview) = isFeedDelayed ? feedQueue.removeFirst() : feedQueue.removeLast()
        if !isFeedDelayed {
            feedQueue = []
        }
        await corpseCache.saveState(state, ownerUserID: userID)
        await overviewCache.saveOverview(overview, ownerUserID: userID)
        LocalStoreChanges.post(.games, ownerUserID: userID)
    }
}
