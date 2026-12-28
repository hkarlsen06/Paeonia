import Foundation

/// The screens the paired tab bar leads to, in its order.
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
    case camera
    case games
    case memories

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .us: .mainTabUs
        case .questions: .mainTabQuestions
        case .camera: .mainTabCamera
        case .games: .mainTabGames
        case .memories: .mainTabMemories
        }
    }

    var systemImage: String {
        switch self {
        case .us: "heart.fill"
        case .questions: "bubble.left.and.bubble.right.fill"
        case .camera: "camera.fill"
        case .games: "gamecontroller.fill"
        case .memories: "memories"
        }
    }
}
