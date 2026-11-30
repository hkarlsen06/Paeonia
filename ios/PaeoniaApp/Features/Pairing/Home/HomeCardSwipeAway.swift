import SwiftUI

/// What a swipe does to an Us tab card. Neither deletes anything.
enum HomeCardSwipe {
    /// The card goes away for good.
    case close
    /// The card moves under the other cards.
    case moveDown

    var systemImage: String {
        switch self {
        case .close: "xmark"
        case .moveDown: "arrow.down.to.line"
        }
    }
}

extension View {
    /// Lets the person swipe this Us tab card to the left to run `action`, like a swipe to
    /// delete. A short swipe shows the button, a full swipe runs it. The button shows only
    /// `swipe`'s icon, and `name` says what it does to VoiceOver.
    func homeCardSwipesAway(
        _ name: LocalizedStringResource,
        _ swipe: HomeCardSwipe = .close,
        perform action: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(HomeCardSwipeAway(name: name, swipe: swipe, action: action))
    }
}

private struct HomeCardSwipeAway: ViewModifier {
    let name: LocalizedStringResource
    let swipe: HomeCardSwipe
    let action: @MainActor () async -> Void

    @State private var isSwiped = false

    func body(content: Content) -> some View {
        content
            .environment(\.homeCardIsSwiped, isSwiped)
            .swipeActionsContainer()
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button {
                    Task { await action() }
                } label: {
                    Label { Text(name) } icon: { Image(systemName: swipe.systemImage) }
                        .labelStyle(.iconOnly)
                }
                .tint(.gray)
            } onPresentationChanged: { isSwiped = $0 }
    }
}
