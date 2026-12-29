import SwiftUI

extension View {
    /// Shows a game's chat over the lower part of the Games tab.
    /// Each time `partnerOpened` changes for `openGame` while `partnerPeeks` is true, that game's
    /// chat peeks up under the game with the partner's face, however well the person knows the
    /// swipe, once the person is not touching the screen or typing. A tap or swipe up on either
    /// peek opens the chat from where it sits.
    func gameChatPanel(
        _ destination: Binding<GameChatDestination?>,
        openGame: GameKind?,
        partnerOpened: PartnerGameChatOpen?,
        partnerPeeks: Bool
    ) -> some View {
        modifier(
            GameChatPanel(
                destination: destination,
                openGame: openGame,
                partnerOpened: partnerOpened,
                partnerPeeks: partnerPeeks
            )
        )
    }
}

/// A game's chat as a panel under the game. The whole game screen shows smaller above the
/// panel and keeps running (`GameChatScreen`), so the couple sees the game while they write.
/// The keyboard opens inside the panel, so the game does not move again.
///
/// A wide window and a landscape phone have no room above a panel. There the chat is a
/// sheet over the game, which stays where it is.
struct GameChatPanel: ViewModifier {
    /// The share of the screen's height the panel takes.
    private static let panelFraction: CGFloat = 0.64
    /// The room between the small game and the status bar and the screen's sides.
    private static let gamePadding = PaeoniaSpacing.space8
    /// How far the bottom of the game rises while its chat peeks up under it.
    private static let peekLift: CGFloat = 56

    @Binding var destination: GameChatDestination?
    let openGame: GameKind?
    let partnerOpened: PartnerGameChatOpen?
    let partnerPeeks: Bool

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.gameChatIsOpen) private var gameChatIsOpen
    @Environment(\.callBubbleSource) private var callOverlay
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var screen = CGSize.zero
    /// The screen inside its safe area, in global coordinates.
    @State private var safeFrame = CGRect.zero
    /// The top of the game's bottom controls, such as its action bar, in global coordinates.
    @State private var controlsTop: CGFloat?
    /// Where the game's content starts under a navigation bar that holds nothing about the
    /// game, in global coordinates. Nil when the bar stays in view.
    @State private var contentTop: CGFloat?
    /// Where the safe area started when the panel came, which `contentTop` counts from until it is gone.
    /// A card over the screens can come or go in between.
    @State private var measuredSafeTop: CGFloat?
    /// The chat in the panel. It stays from before the panel rises until the panel is down
    /// again, so the chat is there for both slides.
    @State private var mounted: GameChatDestination?
    @State private var isRaised = false
    /// Where the panel starts when it rises from a peek, so it does not drop first.
    @State private var raiseStartLift: CGFloat = 0
    /// The peek under the game, from when it starts to rise until it is down again.
    @State private var activePeek: GameChatActivePeek?
    @State private var isPeekRaised = false
    /// The chat is on its way up, so a peek stays for it to rise from. It follows `gameChatIsOpen`,
    /// which a peek's task would read as it was when the task began.
    @State private var chatIsComing = false
    /// The peek for the partner opening the chat.
    @State private var partnerPeek: Task<Void, Never>?
    @State private var screenUse = GameScreenUse()
    /// The person closed the chat, and the tabs have not heard it yet.
    @State private var isClosing = false

    private var isPanel: Bool {
        horizontalSizeClass == .compact && verticalSizeClass == .regular
    }

    /// How far the screens have moved down since the panel came.
    private var moved: CGFloat {
        measuredSafeTop.map { safeFrame.minY - $0 } ?? 0
    }

    private var slide: Animation? {
        reduceMotion ? nil : PaeoniaMotion.panelSlide
    }

    func body(content: Content) -> some View {
        let panel = isPanel ? destination : nil
        let panelHeight = screen.height * Self.panelFraction
        followingPeeks(content)
            // Followed while the panel is open, since a game opened together with its chat is
            // still settling.
            .onPreferenceChange(GameChatControlsTopKey.self) { controlsTop = $0 }
            .onPreferenceChange(GameChatContentTopKey.self) { top in
                if mounted == nil { contentTop = top }
            }
            .environment(\.gameChatShrink, isRaised ? shrink(above: panelHeight) : nil)
            .environment(\.gameChatLift, isPeekRaised ? Self.peekLift : 0)
            .environment(
                \.gameChatPeek,
                isPanel && mounted == nil && !reduceMotion
                    ? GameChatPeek(show: showLessonPeek, hide: hideLessonPeek) : nil
            )
            .allowsHitTesting(mounted == nil)
            .accessibilityHidden(true, isEnabled: mounted != nil)
            // Shows around the small game, and around its corners while its chat peeks up.
            .background { if mounted != nil || activePeek != nil { Color.black.ignoresSafeArea() } }
            .overlay {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { safeFrame = $0 }
                    .allowsHitTesting(false)
            }
            .overlay { panelLayer(height: panelHeight) }
            // The keyboard opens inside the panel. It would otherwise lift the panel.
            .ignoresSafeArea(.keyboard, edges: mounted == nil ? [] : .bottom)
            .onChange(of: panel?.id) {
                if let panel {
                    raise(panel)
                } else {
                    lower()
                }
            }
            .sheet(item: isPanel ? .constant(nil) : sheetDestination, onDismiss: reportClosing, content: sheetContent)
    }

    private func sheetContent(for destination: GameChatDestination) -> some View {
        ThreadChatScreen(
            viewModel: destination.viewModel,
            presentation: .sheet,
            onClose: close
        )
        // Half height leaves the board visible. The keyboard raises the sheet to full height.
        .presentationDetents([.medium, .large])
        // The sheet grows faster than the chat in it. The system's own background showed as a dark band.
        .presentationBackground(.paeoniaBackgroundPrimary)
        .presentationContentInteraction(.scrolls)
    }

    /// The screen as large as it can be with its first row under the status bar and the top
    /// of its bottom controls at the panel. The first row is the top of the content when
    /// the navigation bar holds nothing about the game, and the bar is then cut off. The
    /// panel covers the bottom controls, which nobody can use while it is open. A screen
    /// that reports neither shows whole.
    private func shrink(above panelHeight: CGFloat) -> GameChatShrink? {
        let roomTop = safeFrame.minY + Self.gamePadding
        // Down to the panel itself, so nothing of what it covers shows above it.
        let room = screen.height - panelHeight - roomTop
        guard room > 0, safeFrame.height > 0, screen.width > 0 else { return nil }
        // At least the middle half of the screen stays in view.
        let top = contentTop.map { min(max($0 + moved, safeFrame.minY), safeFrame.minY + safeFrame.height / 4) }
        let bottom = controlsTop.map { min(max($0, safeFrame.midY), safeFrame.maxY) } ?? safeFrame.maxY
        let first = top ?? safeFrame.minY
        let scale = min(room / (bottom - first), (screen.width - 2 * Self.gamePadding) / screen.width, 1)
        return GameChatShrink(
            scale: scale,
            origin: CGPoint(x: (screen.width - scale * screen.width) / 2, y: roomTop - scale * first),
            top: top ?? 0,
            moved: moved
        )
    }

    /// The sheet's own swipe down is the person closing it.
    private var sheetDestination: Binding<GameChatDestination?> {
        Binding(get: { destination }, set: { if $0 == nil { close() } })
    }

    private func close() {
        guard destination != nil else { return }
        isClosing = true
        destination = nil
    }

    /// Once the chat the person closed is out of sight, someone who keeps opening it with its
    /// button gets the swipe's tip, over the game the swipe works on.
    private func reportClosing() {
        guard isClosing else { return }
        isClosing = false
        guard isPanel, SwipeLessons[.gameChat].takeTip() else { return }
        bannerCenter.show(
            .info(message: String(localized: .gamesChatSwipeTip), systemImage: "bubble.left.and.bubble.right")
        )
    }

    /// Builds the chat under the screen's bottom edge, or at the peek's height when raising from
    /// a peek, then slides it up one turn later. A panel on its way down turns round.
    private func raise(_ panel: GameChatDestination) {
        isClosing = false
        if mounted == nil { measuredSafeTop = safeFrame.minY }
        raiseStartLift = isPeekRaised ? Self.peekLift : 0
        mounted = panel
        DispatchQueue.main.async {
            guard destination?.id == panel.id else { return }
            // Again, in case a panel on its way down was taken out in between.
            mounted = panel
            withAnimation(slide) {
                isRaised = true
                isPeekRaised = false
                activePeek = nil
                raiseStartLift = 0
            }
            AccessibilityNotification.ScreenChanged().post()
        }
    }

    /// Slides the panel down and then takes the chat out. A rotation ends up here too, when
    /// the sheet takes over the chat.
    private func lower() {
        // The keyboard leaves with the panel, not after it.
        PaeoniaKeyboard.dismiss()
        withAnimation(slide) {
            isRaised = false
            isPeekRaised = false
            activePeek = nil
            raiseStartLift = 0
        } completion: {
            guard !isRaised else { return }
            contentTop = contentTop.map { $0 + moved }
            measuredSafeTop = nil
            mounted = nil
            AccessibilityNotification.ScreenChanged().post()
            reportClosing()
        }
    }

    /// The panel at the bottom of the whole screen, where it keeps its place when the
    /// keyboard opens inside it.
    private func panelLayer(height: CGFloat) -> some View {
        ZStack(alignment: .bottom) {
            Color.clear
                .onGeometryChange(for: CGSize.self) { $0.size } action: { screen = $0 }
                .allowsHitTesting(false)
            if mounted == nil, let activePeek {
                GameChatPeekStrip(kind: activePeek.kind, showsPartner: activePeek.showsPartner)
                    .frame(height: height)
                    .contentShape(Rectangle())
                    .onTapGesture { openFromPeek(activePeek.kind, swiped: false) }
                    .gesture(peekSwipeUpGesture(for: activePeek.kind))
                    .modifier(PanelSlide(offset: height - (isPeekRaised ? Self.peekLift : 0)))
            }
            if let mounted {
                // A tap on the game goes back to it. The panel has the close button.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityHidden(true)
                ChatPanelSurface(viewModel: mounted.viewModel, onDrag: { offset, isHeld in
                    let progress = reduceMotion || height <= 0 ? 0 : min(1, max(0, offset / height))
                    callOverlay?.surroundings.panelDrag = .init(progress: progress, interactive: isHeld)
                }, close: close)
                    .frame(height: height)
                    .modifier(PanelSlide(offset: isRaised ? 0 : height - raiseStartLift))
                    .id(mounted.id)
            }
        }
        .ignoresSafeArea()
        // A call's bubble and the partner's avatar move above the open panel, and back as it goes.
        .callBubbleBottomEdge(isRaised ? screen.height - height : nil)
    }
}

private extension GameChatPanel {
    /// Starts the partner's peek when they open the chat, and ends it when the game in front
    /// changes or something comes over it.
    func followingPeeks(_ content: Content) -> some View {
        content
            .background { GameScreenUseWatcher(use: screenUse) }
            .onChange(of: partnerOpened) { startPartnerPeek() }
            .onChange(of: partnerPeeks && isPanel ? openGame : nil) { partnerPeek?.cancel() }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced { stopPeeks() }
            }
            .onDisappear { stopPeeks() }
            .onChange(of: gameChatIsOpen, initial: true) {
                chatIsComing = gameChatIsOpen
                // The chat opened somewhere else, such as in Chats for a game that can't open yet.
                if !gameChatIsOpen, mounted == nil { hidePeek() }
            }
    }

    func stopPeeks() {
        partnerPeek?.cancel()
        partnerPeek = nil
        activePeek = nil
        isPeekRaised = false
    }

    /// A moment after the partner opens this game's chat, the chat peeks up under the game with
    /// their face and goes back down. It waits until the person is not touching the screen or
    /// typing, because the peek lifts the game.
    func startPartnerPeek() {
        partnerPeek?.cancel()
        guard let opened = partnerOpened, partnerPeeks, isPanel, openGame == opened.kind, !reduceMotion,
            chatContext.isAvailable, chatContext.openGameChat != nil
        else { return }
        partnerPeek = Task {
            defer { hidePeek(showsPartner: true) }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard await screenUse.becomesFree(within: .seconds(5)), !Task.isCancelled,
                  mounted == nil, !PaeoniaAppWindow.isCovered else { return }
            showPeek(opened.kind, showsPartner: true)
            try? await Task.sleep(for: .seconds(1.4))
        }
    }

    /// The swipe lesson's peek, which gives way to the partner's.
    func showLessonPeek(_ kind: GameKind) {
        if activePeek == nil { showPeek(kind, showsPartner: false) }
    }

    func hideLessonPeek() {
        hidePeek(showsPartner: false)
    }

    func showPeek(_ kind: GameKind, showsPartner: Bool) {
        guard !reduceMotion, mounted == nil else { return }
        let peek = GameChatActivePeek(kind: kind, showsPartner: showsPartner)
        let wasRaised = isPeekRaised
        activePeek = peek
        guard !wasRaised else { return }
        // Built under the screen's bottom edge first, like the panel.
        DispatchQueue.main.async {
            guard activePeek == peek, mounted == nil else { return }
            withAnimation(slide) { isPeekRaised = true }
        }
    }

    /// Lowers the peek, only the partner's or only the lesson's when `showsPartner` says which. A
    /// chat on its way up rises from the peek instead.
    func hidePeek(showsPartner: Bool? = nil) {
        guard let peek = activePeek, showsPartner == nil || peek.showsPartner == showsPartner, !chatIsComing
        else { return }
        withAnimation(slide) {
            isPeekRaised = false
        } completion: {
            if !isPeekRaised, activePeek == peek { activePeek = nil }
        }
    }

    func openFromPeek(_ kind: GameKind, swiped: Bool) {
        guard !gameChatIsOpen, mounted == nil else { return }
        if swiped { SwipeLessons[.gameChat].swiped() }
        chatContext.openGameChat?(kind, nil, nil)
    }

    func peekSwipeUpGesture(for kind: GameKind) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                let up = -value.translation.height
                guard up > abs(value.translation.width) * 1.5, up >= 24 else { return }
                openFromPeek(kind, swiped: true)
            }
            .onEnded { value in
                let up = -value.translation.height
                let projected = -value.predictedEndTranslation.height
                guard up > abs(value.translation.width) * 1.5, up >= 20 || projected >= 40 else { return }
                openFromPeek(kind, swiped: true)
            }
    }
}

private struct GameChatActivePeek: Equatable {
    let kind: GameKind
    let showsPartner: Bool
}

/// The top of a game's chat while it peeks up under the game. During a swipe lesson it shows the
/// chat's latest message. When the partner opens the chat it shows their face and says they are
/// in it, so it reads as the chat waiting to be opened.
private struct GameChatPeekStrip: View {
    let kind: GameKind
    let showsPartner: Bool

    @Environment(\.threadChatContext) private var context

    private var line: String {
        let subject = context.coupleID.map { ThreadChatSubject.game(GameChatSubject(coupleID: $0, kind: kind)) }
        return subject.flatMap { context.summaries?.summary(for: $0)?.lastMessagePreview }
            ?? String(localized: .gamesConversationStart)
    }

    var body: some View {
        Group {
            if showsPartner {
                HStack(spacing: PaeoniaSpacing.space8) {
                    PaeoniaCoupleAvatar(
                        mediaAssetID: context.participants.partnerProfilePhotoAssetID,
                        name: context.participants.partnerName,
                        tint: .paeoniaPartner,
                        size: 28,
                        isCurrentUser: false
                    )
                    Text(.gamesConversationPartnerInChat(context.participants.partnerName))
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .lineLimit(1)
                }
                .padding(.top, PaeoniaSpacing.space12)
            } else {
                Label(line, systemImage: "bubble.left.and.bubble.right")
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(1)
                    .padding(.top, PaeoniaSpacing.space16)
            }
        }
        .padding(.horizontal, PaeoniaSpacing.space24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.paeoniaBackgroundPrimary)
        .clipShape(.rect(topLeadingRadius: PaeoniaRadius.panel, topTrailingRadius: PaeoniaRadius.panel))
        .accessibilityHidden(true)
    }
}

/// The chat panel itself, under a game or a story. A drag down on it (`GameChatPanelDrag`)
/// calls `dragDown`, or `close` when there is none. The close button, a swipe right and
/// VoiceOver's escape call `close`.
struct ChatPanelSurface: View {
    let viewModel: ThreadChatViewModel
    var dragDown: (() -> Void)?
    /// How far down the panel is dragged, and whether a finger holds it.
    var onDrag: ((CGFloat, Bool) -> Void)?
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        ThreadChatScreen(viewModel: viewModel, presentation: .panel, onClose: close)
            .background(.paeoniaBackgroundPrimary)
            .clipShape(.rect(topLeadingRadius: PaeoniaRadius.panel, topTrailingRadius: PaeoniaRadius.panel))
            .background {
                GameChatPanelDrag { offset in
                    dragOffset = offset
                    onDrag?(offset, true)
                } onEnded: { closes in
                    if closes {
                        (dragDown ?? close)()
                    } else {
                        onDrag?(0, false)
                        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
                    }
                }
            }
            .modifier(PanelSlide(offset: dragOffset))
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape, close)
    }
}

/// Moves a panel down, or right along `.horizontal`, by `offset`. As an `offset` modifier
/// the move of a view with UIKit views inside lands at once instead of animating.
nonisolated struct PanelSlide: GeometryEffect {
    var offset: CGFloat
    var axis = Axis.vertical

    var animatableData: CGFloat {
        get { offset }
        set { offset = newValue }
    }

    func effectValue(size _: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            axis == .vertical
                ? CGAffineTransform(translationX: 0, y: offset) : CGAffineTransform(translationX: offset, y: 0)
        )
    }
}
