import Foundation

/// The screens the paired tab bar leads to. The camera in the middle of the bar is no
/// destination of its own (`MainTabBarItem`), so no one can be left standing on it.
///
/// `us` holds what is happening between the couple right now. Its screen is
/// `PairedHomeView`, the screen the app opens on. "You" is a page pushed on it (`YouPage`).
/// Countdown is intentionally not a tab. For MVP it is a
/// derived value (anniversary/monthly milestone) that lives on Us, not a feature
/// with its own surface.
///
/// Tab selection is owned by `RootViewModel` so that navigation intent, such as
/// opening the widget drawing screen from the Home Screen widget, can select the
/// correct tab and present its destination as a single, atomic state change.
nonisolated enum MainTab: String, CaseIterable, Identifiable, Sendable {
    case us
    case questions
    case games
    case memories

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .us: .mainTabUs
        case .questions: .mainTabQuestions
        case .games: .mainTabGames
        case .memories: .mainTabMemories
        }
    }

    var systemImage: String {
        switch self {
        case .us: "heart.fill"
        case .questions: "bubble.left.and.bubble.right.fill"
        case .games: "gamecontroller.fill"
        case .memories: "memories"
        }
    }
}

/// What the tab bar shows, in order. The camera opens over the tab that is showing and closing
/// it leaves that tab as it was.
nonisolated enum MainTabBarItem: Hashable, Identifiable, Sendable {
    case tab(MainTab)
    case camera

    static let all: [MainTabBarItem] = [.tab(.us), .tab(.questions), .camera, .tab(.games), .tab(.memories)]

    /// Names the button for UI tests.
    var id: String {
        switch self {
        case let .tab(tab): tab.id
        case .camera: "camera"
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case let .tab(tab): tab.title
        case .camera: .mainTabCamera
        }
    }

    var systemImage: String {
        switch self {
        case let .tab(tab): tab.systemImage
        case .camera: "camera.fill"
        }
    }
}
