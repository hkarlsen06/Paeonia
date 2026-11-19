import SwiftUI

extension View {
    /// Shows a game's chat over the lower part of the Games tab. `onClosed` hears how the person
    /// closed it once it is out of sight, and returns false when the game is no longer in front.
    /// Each time `partnerOpened` changes for `openGame` while `partnerPeeks` is true, that game's
    /// chat peeks up under the game with the partner's face, however well the person knows the
    /// swipe. A tap or swipe up on either peek opens the chat from where it sits.
    func gameChatPanel(
        _ destination: Binding<GameChatDestination?>,
        openGame: GameKind?,
        partnerOpened: PartnerGameChatOpen?,
        partnerPeeks: Bool,
        onClosed: @escaping (GameChatClosing) -> Bool
    ) -> some View {
        modifier(
            GameChatPanel(
                destination: destination,
                openGame: openGame,
                partnerOpened: partnerOpened,
                partnerPeeks: partnerPeeks,
                onClosed: onClosed
            )
        )
    }
}

/// How the person closed a game's chat.
enum GameChatClosing {
    /// A tap on the small game above the panel. The person wants the game.
    case toGame
    /// The close button, a drag down, the sheet's own swipe down or VoiceOver's escape.
    case away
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
    let onClosed: (GameChatClosing) -> Bool

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.gameChatIsOpen) private var gameChatIsOpen
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var screen = CGSize.zero
    /// The screen inside its safe area, in global coordinates.
    @State private var safeFrame = CGRect.zero
    /// The top of the game's bottom controls, such as its action bar, in global coordinates.
    @State private var controlsTop: CGFloat?
    /// Where the game's content starts under a navigation bar that holds nothing about the
    /// game, in global coordinates. Nil when the bar stays in view.
    @State private var contentTop: CGFloat?
    /// The chat in the panel. It stays from before the panel rises until the panel is down
    /// again, so the chat is there for both slides.
    @State private var mounted: GameChatDestination?
    @State private var isRaised = false
    /// Where the panel starts when it rises from an active peek, so it does not drop first.
    @State private var raiseStartLift: CGFloat = 0
    /// The peek currently shown under the game, until it is down again.
    @State private var activePeek: GameChatActivePeek?
    @State private var nextPeekID = 0
    @State private var isPeekRaised = false
    /// Live mirror of `gameChatIsOpen` for async peek tasks, which cannot read updated environment values.
    @State private var isChatOpening = false
    /// The peek for the partner opening the chat, which leaving the screen ends early.
    @State private var partnerPeek: Task<Void, Never>?
    /// How the person closed the chat, until the tabs have heard it.
    @State private var closing: GameChatClosing?

    private var isPanel: Bool {
        horizontalSizeClass == .compact && verticalSizeClass == .regular
    }

    private var slide: Animation? {
        reduceMotion ? nil : .spring(duration: PaeoniaMotion.motionDefault, bounce: 0)
    }

    func body(content: Content) -> some View {
        let panel = isPanel ? destination : nil
        let panelHeight = screen.height * Self.panelFraction
        content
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
                isPanel && mounted == nil ? GameChatPeek(show: showLessonPeek, hide: hideLessonPeek) : nil
            )
            .allowsHitTesting(mounted == nil)
            .accessibilityHidden(mounted != nil)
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
            .modifier(peekObservers)
            .sheet(item: isPanel ? .constant(nil) : sheetDestination, onDismiss: reportClosing, content: sheetContent)
    }

    private func sheetContent(for destination: GameChatDestination) -> some View {
        ThreadChatScreen(
            viewModel: destination.viewModel,
            presentation: .sheet,
            onClose: { close(.away) }
        )
        // Half height leaves the board visible. The keyboard raises the sheet to full height.
        .presentationDetents([.medium, .large])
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
        let top = contentTop.map { min(max($0, safeFrame.minY), safeFrame.minY + safeFrame.height / 4) }
        let bottom = controlsTop.map { min(max($0, safeFrame.midY), safeFrame.maxY) } ?? safeFrame.maxY
        let first = top ?? safeFrame.minY
        let scale = min(room / (bottom - first), (screen.width - 2 * Self.gamePadding) / screen.width, 1)
        return GameChatShrink(
            scale: scale,
            origin: CGPoint(x: (screen.width - scale * screen.width) / 2, y: roomTop - scale * first),
            top: top ?? 0
        )
    }

    /// The sheet's own swipe down is the person closing it.
    private var sheetDestination: Binding<GameChatDestination?> {
        Binding(get: { destination }, set: { if $0 == nil { close(.away) } })
    }

    private func close(_ how: GameChatClosing) {
        guard destination != nil else { return }
        closing = how
        destination = nil
    }

    /// Tells the tabs how the person closed the chat. Someone who keeps opening the chat with
    /// its button gets the swipe's tip here, over the game the swipe works on.
    private func reportClosing() {
        guard let closing else { return }
        self.closing = nil
        guard onClosed(closing), isPanel, SwipeLessons[.gameChat].takeTip() else { return }
        bannerCenter.show(
            .info(message: String(localized: .gamesChatSwipeTip), systemImage: "bubble.left.and.bubble.right")
        )
    }

    /// Builds the chat under the screen's bottom edge, or at the peek's height when raising from
    /// a peek, then slides it up one turn later. A panel on its way down turns round.
    private func raise(_ panel: GameChatDestination) {
        closing = nil
        partnerPeek?.cancel()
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
                    .onTapGesture { close(.toGame) }
                    .accessibilityHidden(true)
                ChatPanelSurface(viewModel: mounted.viewModel) { close(.away) }
                    .frame(height: height)
                    .modifier(PanelSlide(offset: isRaised ? 0 : height - raiseStartLift))
                    .id(mounted.id)
            }
        }
        .ignoresSafeArea()
        // A call's bubble moves above the open panel.
        .callBubbleBottomEdge(mounted == nil ? nil : screen.height - height)
    }
}

private extension GameChatPanel {
    var peekObservers: GameChatPeekObservers {
        GameChatPeekObservers(
            partnerOpened: partnerOpened,
            partnerPeeks: partnerPeeks,
            openGame: openGame,
            isPanel: isPanel,
            gameChatIsOpen: gameChatIsOpen,
            onPartnerOpened: startPartnerPeek(for:),
            onPartnerPeeksChanged: handlePartnerPeeksChanged(_:),
            onOpenGameChanged: handleOpenGameChanged(_:),
            onIsPanelChanged: handleIsPanelChanged(_:),
            onGameChatIsOpenChanged: handleGameChatIsOpenChanged(_:)
        )
    }

    func startPartnerPeek(for opened: PartnerGameChatOpen?) {
        partnerPeek?.cancel()
        guard let opened, partnerPeeks, openGame == opened.kind else { return }
        partnerPeek = Task { await runPartnerPeek(for: opened.kind) }
    }

    func handlePartnerPeeksChanged(_ welcome: Bool) {
        if !welcome, !isChatOpening, !gameChatIsOpen { partnerPeek?.cancel() }
    }

    func handleOpenGameChanged(_ current: GameKind?) {
        if let activePeek, activePeek.showsPartner, activePeek.kind != current { partnerPeek?.cancel() }
    }

    func handleIsPanelChanged(_ isPanel: Bool) {
        guard !isPanel else { return }
        partnerPeek?.cancel()
        hidePeek()
    }

    func handleGameChatIsOpenChanged(_ isOpen: Bool) {
        isChatOpening = isOpen
        if !isOpen, mounted == nil, activePeek != nil { hidePeek() }
    }

    /// A moment after the partner opens this game's chat, the chat peeks up under the game with
    /// their face and goes back down. Leaving the game or opening a sheet ends it early.
    func runPartnerPeek(for kind: GameKind) async {
        guard isPanel, mounted == nil, !isChatOpening, chatContext.isAvailable,
            chatContext.openGameChat != nil, !reduceMotion
        else { return }
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        guard !Task.isCancelled, !isChatOpening, mounted == nil, !PaeoniaAppWindow.isCovered,
            let peek = showPeek(kind: kind, showsPartner: true)
        else { return }
        try? await Task.sleep(for: .seconds(1.4))
        guard !isChatOpening, mounted == nil, activePeek?.id == peek.id else { return }
        hidePeek(matching: peek.id)
    }

    func showLessonPeek(_ kind: GameKind) {
        guard activePeek == nil else { return }
        showPeek(kind: kind, showsPartner: false)
    }

    func hideLessonPeek() {
        guard let activePeek, !activePeek.showsPartner else { return }
        hidePeek(matching: activePeek.id)
    }

    @discardableResult
    func showPeek(kind: GameKind, showsPartner: Bool) -> GameChatActivePeek? {
        guard mounted == nil else { return nil }
        nextPeekID += 1
        let peek = GameChatActivePeek(id: nextPeekID, kind: kind, showsPartner: showsPartner)
        let alreadyRaised = isPeekRaised
        activePeek = peek
        guard !alreadyRaised else { return peek }
        // Built under the screen's bottom edge first, like the panel.
        DispatchQueue.main.async {
            guard activePeek?.id == peek.id, mounted == nil else { return }
            withAnimation(slide) { isPeekRaised = true }
        }
        return peek
    }

    func hidePeek(matching id: Int? = nil) {
        guard let current = activePeek, id == nil || current.id == id else { return }
        let targetID = current.id
        withAnimation(slide) {
            isPeekRaised = false
        } completion: {
            if !isPeekRaised, activePeek?.id == targetID { activePeek = nil }
        }
    }

    func openFromPeek(_ kind: GameKind, swiped: Bool) {
        guard !isChatOpening, !gameChatIsOpen, mounted == nil else { return }
        isChatOpening = true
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
    let id: Int
    let kind: GameKind
    let showsPartner: Bool
}

private struct GameChatPeekObservers: ViewModifier {
    let partnerOpened: PartnerGameChatOpen?
    let partnerPeeks: Bool
    let openGame: GameKind?
    let isPanel: Bool
    let gameChatIsOpen: Bool
    let onPartnerOpened: (PartnerGameChatOpen?) -> Void
    let onPartnerPeeksChanged: (Bool) -> Void
    let onOpenGameChanged: (GameKind?) -> Void
    let onIsPanelChanged: (Bool) -> Void
    let onGameChatIsOpenChanged: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: partnerOpened) { _, opened in onPartnerOpened(opened) }
            .onChange(of: partnerPeeks) { _, welcome in onPartnerPeeksChanged(welcome) }
            .onChange(of: openGame) { _, current in onOpenGameChanged(current) }
            .onChange(of: isPanel) { _, isPanel in onIsPanelChanged(isPanel) }
            .onChange(of: gameChatIsOpen, initial: true) { _, isOpen in onGameChatIsOpenChanged(isOpen) }
    }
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
                        tint: .paeoniaPartnerTwo,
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
        .clipShape(.rect(topLeadingRadius: PaeoniaRadius.radius28, topTrailingRadius: PaeoniaRadius.radius28))
        .accessibilityHidden(true)
    }
}

/// The chat panel itself, under a game. A drag down on it closes it (`GameChatPanelDrag`).
struct ChatPanelSurface: View {
    let viewModel: ThreadChatViewModel
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        ThreadChatScreen(viewModel: viewModel, presentation: .panel, onClose: close)
            .background(.paeoniaBackgroundPrimary)
            .clipShape(.rect(topLeadingRadius: PaeoniaRadius.radius28, topTrailingRadius: PaeoniaRadius.radius28))
            .background {
                GameChatPanelDrag { dragOffset = $0 } onEnded: { closes in
                    if closes {
                        close()
                    } else {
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
