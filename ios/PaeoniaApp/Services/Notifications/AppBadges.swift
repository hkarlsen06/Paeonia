import Foundation
import Observation

/// `badges:get_badges`: what waits for this person, by the tab that shows it, and
/// the number on the app icon (`backend/convex/lib/badges.ts`).
nonisolated struct AppBadgeCounts: Decodable, Equatable, Sendable {
    /// Unread chats (questions, memories and stories), today's answers to open, and Topics questions that wait.
    var questions: Int
    /// Games that wait on this person, and open invites, that came after they last saw the Games tab.
    var games: Int
    /// The partner's stories still on the Us tab that this person has not opened.
    var us: Int
    /// Replies to this person's problem reports that they have not read.
    var more: Int
    /// The tabs' items of the kinds whose alerts are on in Notifications.
    var icon: Int

    static let zero = AppBadgeCounts(questions: 0, games: 0, us: 0, more: 0, icon: 0)
}

/// The server's badge counts for the tab bar. The tabs and the app icon read the
/// same counts, so the icon never shows a number that no tab explains.
@Observable
final class AppBadges {
    static let shared = AppBadges()

    private(set) var counts = AppBadgeCounts.zero

    private init() {}

    func update(_ counts: AppBadgeCounts) {
        guard counts != self.counts else { return }
        self.counts = counts
    }
}
