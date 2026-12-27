import SwiftUI
import UIKit

/// Shows the long-press menu over the held row's window. It is a plain subview of that
/// window, so the app lock and call windows stay above it.
@MainActor @Observable
final class ThreadChatMenuPresenter {
    private(set) var isPresented = false
    @ObservationIgnored private var session: Session?
    /// The row the open menu is on.
    var rowID: String? { session?.state.source.rowID }

    private static let openSpring = Animation.spring(duration: 0.34, bounce: 0.18)
    private static let closeSpring = Animation.spring(duration: 0.28, bounce: 0)

    /// Covers `source.window` with the menu. `onAction` and `onReact` run after the menu has
    /// closed. `partnerAvatar` is the partner's avatar decoration, which widens the avatar
    /// column the menu lines up with on the partner's rows.
    func present(
        _ source: ThreadChatMenuSource,
        content: ThreadChatMenuContent,
        partnerAvatar: AvatarDecoration,
        onAction: @escaping (ThreadChatMenuAction) -> Void,
        onReact: @escaping (String) -> Void
    ) {
        dismiss(animated: false)
        guard let window = source.window else { return }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let state = ThreadChatMenuState(
            source: source,
            content: content,
            bubbleInset: ThreadChatMessageRow.bubbleInset(
                isCurrentUser: content.side == .trailing, partnerAvatar: partnerAvatar
            ),
            reduceMotion: reduceMotion
        )
        let host = UIHostingController(rootView: ThreadChatMenuView(state: state))
        host.view.backgroundColor = .clear
        // Outside the SwiftUI hierarchy, so the app's dark scheme doesn't reach it.
        host.overrideUserInterfaceStyle = .dark
        host.view.frame = window.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.accessibilityViewIsModal = true
        let session = Session(host: host, state: state, onAction: onAction, onReact: onReact)
        state.choose = { [weak self, weak session] choice in
            guard let self, let session else { return }
            close(session, choice: choice, animated: true)
        }
        self.session = session
        isPresented = true

        window.addSubview(host.view)
        // Laid out closed, over the row, before it opens, so the opening has a frame to animate
        // from. Deferring to the main queue doesn't do that: the long press usually ends in the
        // run loop pass that drains it, before the next layout.
        host.view.layoutIfNeeded()
        // Its picture lies over it now. The row left behind showed as a second copy while the menu closed.
        source.setRowHidden(state.movesRow)
        withAnimation(reduceMotion ? PaeoniaMotion.stateChange : Self.openSpring) {
            state.isOpen = true
        }
        UIAccessibility.post(notification: .screenChanged, argument: host.view)
    }

    /// Closes it, for example when the row disappears or the screen leaves.
    func dismiss(animated: Bool) {
        guard let session else { return }
        close(session, choice: nil, animated: animated)
    }

    private func close(_ session: Session, choice: ThreadChatMenuState.Choice?, animated: Bool) {
        guard self.session === session else { return }
        if session.choice == nil { session.choice = choice }
        guard animated else {
            finish(session)
            return
        }
        guard !session.isClosing else { return }
        session.isClosing = true
        let state = session.state
        let animation = state.reduceMotion ? PaeoniaMotion.stateChange : Self.closeSpring
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            state.closedRowFrame = state.source.currentFrame()
            state.isSearching = false
            state.isOpen = false
        } completion: { [weak self] in
            self?.finish(session)
        }
    }

    private func finish(_ session: Session) {
        guard self.session === session else { return }
        session.state.source.setRowHidden(false)
        session.host.view.endEditing(true)
        session.host.view.removeFromSuperview()
        self.session = nil
        isPresented = false
        switch session.choice {
        case let .action(action): session.onAction(action)
        case let .reaction(emoji): session.onReact(emoji)
        case nil: break
        }
    }

    private final class Session {
        let host: UIHostingController<ThreadChatMenuView>
        let state: ThreadChatMenuState
        let onAction: (ThreadChatMenuAction) -> Void
        let onReact: (String) -> Void
        var choice: ThreadChatMenuState.Choice?
        var isClosing = false

        init(
            host: UIHostingController<ThreadChatMenuView>,
            state: ThreadChatMenuState,
            onAction: @escaping (ThreadChatMenuAction) -> Void,
            onReact: @escaping (String) -> Void
        ) {
            self.host = host
            self.state = state
            self.onAction = onAction
            self.onReact = onReact
        }
    }
}

/// What one open menu shows, and where it is between closed and open.
@MainActor @Observable
final class ThreadChatMenuState {
    enum Choice {
        case action(ThreadChatMenuAction)
        case reaction(String)
    }

    let source: ThreadChatMenuSource
    let content: ThreadChatMenuContent
    /// How far the bubble sits in from the row's edge on `content.side`.
    let bubbleInset: CGFloat
    /// Cross-fades instead of moving.
    let reduceMotion: Bool
    var isOpen = false
    /// The emoji keyboard is showing.
    var isSearching = false
    /// Where the row sits while closed. Nil when it is gone from the chat, so it fades out.
    var closedRowFrame: CGRect?
    /// Closes the menu, then runs the choice.
    @ObservationIgnored var choose: (Choice?) -> Void = { _ in }

    init(source: ThreadChatMenuSource, content: ThreadChatMenuContent, bubbleInset: CGFloat, reduceMotion: Bool) {
        self.source = source
        self.content = content
        self.bubbleInset = bubbleInset
        self.reduceMotion = reduceMotion
        closedRowFrame = source.frame
    }

    /// The row moves between its place in the chat and its place in the menu.
    var movesRow: Bool { !reduceMotion && closedRowFrame != nil }
}
