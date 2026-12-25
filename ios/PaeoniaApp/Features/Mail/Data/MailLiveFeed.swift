import Foundation

/// Keeps this person's Mail current while the app is open, with the letters waiting to be
/// opened and the newest page of each mailbox list. Each result of `letters:get_letters` goes
/// into the cache, then the Mail card and the mailbox re-read.
nonisolated struct MailLiveFeed: LiveFeed {
    /// The Us tab badge counts letters that wait to be opened, on every tab.
    var activation: LiveFeedActivation {
        .always
    }

    private let cache: any MailCaching

    init(cache: any MailCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "letters:get_letters",
            args: ["p_open_when": true],
            as: MailSnapshot.self,
            posting: .mail,
            session: session,
            live: live
        ) {
            await cache.save($0, ownerUserID: session.userID)
        }
    }
}
