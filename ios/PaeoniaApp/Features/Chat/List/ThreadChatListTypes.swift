import SwiftUI
import UIKit

/// One day of the chat list, newest row first, because the list is drawn upside down so
/// the newest message sits at the bottom. The list holds the newest day first.
nonisolated struct ThreadChatListSection: Equatable {
    let day: Date
    let items: [ThreadChatListItem]
}

/// A row in the list. The list reloads only when its rows or their `version`s change, so a version
/// covers everything its row draws (`ThreadChatProjection`).
nonisolated struct ThreadChatListItem: Hashable {
    let id: String
    let version: Int
}

/// A scroll the chat asks for. The list applies each request once, by its id, so asking
/// for the same target twice scrolls twice.
nonisolated struct ThreadChatScrollRequest: Equatable {
    enum Target: Equatable {
        /// The row, centered.
        case row(String)
        case newest
        case oldest
    }

    let id = UUID()
    let target: Target
    /// Only automatic positioning expires if the person acts before the table lays out.
    var openingInteraction: Int?
}

/// Loading older messages as the list nears its oldest loaded row.
struct ThreadChatOlderMessages {
    let hasMore: Bool
    /// How far from the oldest row, in points, the load starts.
    let triggerDistance: CGFloat
    let load: () async -> Void
}

/// The held row, as the list hands it to the long-press menu.
@MainActor
struct ThreadChatMenuSource {
    let rowID: String
    /// A picture of the row as it is on screen, upright.
    let snapshot: UIView
    /// The row's frame in `window`, where the menu covers.
    let frame: CGRect
    weak var window: UIWindow?
    /// The row's frame in `window` now, or nil when it is off screen. The menu returns
    /// the row there when it closes.
    let currentFrame: () -> CGRect?
    /// Hides the row in the chat while the menu shows its picture somewhere else.
    let setRowHidden: (Bool) -> Void
}

/// What the long-press menu offers on a row.
nonisolated struct ThreadChatMenuContent {
    enum Side { case leading, trailing }

    /// The side the row's bubble sits on: trailing for the person's own messages.
    let side: Side
    /// When the row was written, shown under it.
    let createdAt: Date
    let actions: [ThreadChatMenuAction]
    /// The emoji offered above the row, or nil when the row takes no reaction.
    let reactions: Reactions?

    struct Reactions {
        let emojis: [String]
        /// The person's own reaction, marked in the bar.
        let current: String?
    }
}
