import SwiftUI

struct GameChatDestination: Hashable, Identifiable {
    let subject: GameChatSubject
    let viewModel: ThreadChatViewModel

    var id: UUID { subject.id }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// A game's chat that a tap on another tab opened over its game, which switched to Games. Closing
/// the chat leaves the person on the game, and the game's Back returns them to that tab, with
/// the stack Games had before. It is dropped when anything else makes that way back wrong.
struct GameChatVisit {
    enum Stage {
        /// The chat is over the game.
        case chat
        /// The chat is closed and the game is in front. Its Back ends the visit.
        case game
    }

    let kind: GameKind
    /// The tab the person came from.
    let origin: MainTab
    /// The Games stack before the visit.
    let originGamesPath: [GamesDestination]
    /// The Games stack the visit shows.
    let gamesPath: [GamesDestination]
    var stage = Stage.chat
}

/// The game as it was when its Back ended a visit. The tab view switches tabs without any
/// motion, so the picture covers the tab the person returns to and slides off it, as Back does.
struct LeavingGameCover: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// An iPhone's switch from a game's chat in Chats back to Games. It waits until the keyboard has
/// gone and the tabs fill the screen, so the game opens full screen.
struct GameChatReturnTransition {
    var isPending = false
    let layout = GameChatReturnLayout()

    var isReady: Bool {
        guard isPending, !layout.waitsForKeyboard,
              let containerBottom = layout.containerBottom, let chatBottom = layout.chatBottom
        else { return false }
        return abs(containerBottom - chatBottom) < 1
    }
}

/// What the return to Games measures as the keyboard and the tabs move. The return reads it on
/// every frame while it waits, so it is a plain class and a change doesn't redraw the tab view.
/// A redraw while UIKit switches tabs gives the tab view the tab it is leaving, because SwiftUI
/// hears of the new tab only after the switch. A tab bar tap with a chat field focused moves the
/// keyboard during the switch, and the new tab then stayed black on iPad.
final class GameChatReturnLayout {
    var isKeyboardDocked = false
    var waitsForKeyboard = false
    var containerBottom: CGFloat?
    var chatBottom: CGFloat?
    var layoutReadyFrame: Date?
}

extension MainTabView {
    func resetGameChatNavigation() {
        gameChatReturn.isPending = false
        gameChatReturn.layout.waitsForKeyboard = false
        gameChatReturn.layout.layoutReadyFrame = nil
        messageNoticeStartedAt = Date()
        visibleChatSubject = nil
        gameChatDestination = nil
        gameChatVisit = nil
        dismissGameChatSheet()
        openingGameChatID = nil
    }

    /// Closes a game's chat over the game, and one still on its way there.
    func dismissGameChatSheet() {
        gameChatSheet = nil
        pendingGameChatSheet = nil
    }

    /// Shared chat dependencies and the root-owned game navigation actions.
    var threadChatContext: ThreadChatContext {
        var context = ThreadChatContext(
            coupleID: identity.coupleID,
            participants: dailyChallengeParticipants,
            summaries: chatSummaries,
            memories: memoriesViewModel,
            gameDrawings: gamesViewModel.historyDrawings,
            service: dailyChallengeViewModel.chatService,
            operationProvider: dailyChallengeViewModel.operationProvider,
            syncAfterLocalChange: actions.syncAfterLocalChange,
            reporting: ChatReporting(
                service: dependencies.settingsPrivacyService,
                operationProvider: dependencies.settingsPrivacyOperationProvider,
                onReportedAndLeft: actions.leftRelationship
            )
        )
        context.gamePreview = { kind in await gamesViewModel.chatPreview(for: kind) }
        context.openGameChat = { kind, source, result in
            openGameChat(kind: kind, source: source, result: result)
        }
        context.chatVisibilityChanged = { subject, isVisible in
            if isVisible {
                visibleChatSubject = subject
                bannerCenter.dismiss(announcing: subject)
            } else if visibleChatSubject == subject {
                visibleChatSubject = nil
            }
        }
        context.preservesGamePresentation = { kind in
            selection.wrappedValue == .questions && gamesPath.contains(.game(kind))
        }
        return context
    }

    var retainedGameKinds: Set<GameKind> {
        guard selection.wrappedValue == .questions else { return [] }
        return Set(gamesPath.compactMap { destination in
            if case let .game(kind) = destination { return kind }
            return nil
        })
    }

    /// Opens a game's chat over the game, switching to Games and opening the game first
    /// when another tab is in front, which starts a visit (`GameChatVisit`). A game that can't
    /// open yet, because Games has not loaded or the first-time steps come first, has its chat
    /// open in Chats instead.
    func openGameChat(
        kind: GameKind, source: GameConversationSource? = nil, result: GameConversationResult? = nil
    ) {
        guard let coupleID = identity.coupleID else { return }
        isCoupleChatSlidOver = false
        let subject = GameChatSubject(coupleID: coupleID, kind: kind)
        let requestID = UUID()
        openingGameChatID = requestID
        pendingGameChatSheet = nil
        PaeoniaKeyboard.dismiss()
        Task { @MainActor in
            defer { if openingGameChatID == requestID { openingGameChatID = nil } }
            let opensOverGame = await showGame(kind, for: requestID)
            guard openingGameChatID == requestID, identity.coupleID == coupleID else { return }
            let existing = (opensOverGame ? gameChatSheet : gameChatDestination)
                .flatMap { $0.subject == subject ? $0 : nil }
            if !opensOverGame { showChats(keepingPath: existing != nil) }
            let model: ThreadChatViewModel?
            if let destination = existing {
                model = destination.viewModel
            } else {
                model = await threadChatContext.makeViewModel(subject: .game(subject), header: .game(subject))
            }
            guard openingGameChatID == requestID, identity.coupleID == coupleID, let model else { return }
            if let source { await model.focusGameResult(source: source, result: result) }
            guard openingGameChatID == requestID, identity.coupleID == coupleID else { return }
            show(GameChatDestination(subject: subject, viewModel: model), overGame: opensOverGame)
        }
    }

    private func showChats(keepingPath: Bool) {
        selectTab(.questions)
        dailyChatQuestion = nil
        requestedConversationID = nil
        if !keepingPath { questionsPath = [] }
    }

    /// Over the game, or in Chats. A switch to Games that still waits opens it when it ends.
    private func show(_ destination: GameChatDestination, overGame: Bool) {
        if !overGame {
            gameChatDestination = destination
        } else if selection.wrappedValue == .games {
            gameChatSheet = destination
        } else {
            pendingGameChatSheet = destination
        }
    }

    /// A game's chat is open over the Games tab, or on its way there.
    var gameChatIsOpen: Bool {
        openingGameChatID != nil || pendingGameChatSheet != nil || gameChatSheet != nil
    }

    func gameChatTabChanged(to tab: MainTab) {
        if tab != .games {
            // The game under the sheet is no longer on screen.
            dismissGameChatSheet()
            gameChatVisit = nil
        } else if let pending = pendingGameChatSheet {
            // A turn later, once the game is laid out on screen, so the panel measures it. It stays
            // pending until then, so the game's screen knows its chat is on its way.
            Task { @MainActor in
                guard pendingGameChatSheet?.id == pending.id else { return }
                pendingGameChatSheet = nil
                if selection.wrappedValue == .games, !isCoupleChatSlidOver { gameChatSheet = pending }
            }
        }
    }

    /// Brings a screen of the game to the front of Games and selects the tab, which starts a visit
    /// when another tab was in front. A screen of the game already open there stays. False when
    /// the game can't open yet.
    private func showGame(_ kind: GameKind, for requestID: UUID) async -> Bool {
        // Another game's chat ends a visit under way.
        if gameChatVisit?.kind != kind { gameChatVisit = nil }
        if gamesPath.last?.gameKind != kind, !gamesViewModel.opensDirectly(kind) {
            // From this phone only, so a chat that has to open in Chats does not wait on the network.
            gamesViewModel.configure(participants: gamesParticipants)
            await gamesViewModel.reload()
            guard openingGameChatID == requestID, gamesViewModel.opensDirectly(kind) else { return false }
        }
        let originGamesPath = gamesPath
        if gamesPath.last?.gameKind != kind {
            gameChatSheet = nil
            // At once, so the screen it replaces is gone before the new one shrinks under the
            // panel. Both share the stack the shrink draws smaller.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { gamesPath = [.game(kind)] }
        }
        let origin = selection.wrappedValue
        if origin != .games {
            selectTab(.games)
            gameChatVisit = GameChatVisit(
                kind: kind, origin: origin, originGamesPath: originGamesPath, gamesPath: gamesPath)
        }
        return true
    }

    /// A tap on the tab bar, even on Games, says where the person wants to be.
    func selectTabFromTabBar(_ tab: MainTab) {
        gameChatVisit = nil
        selectTab(tab)
    }

    /// The person closed the game's chat over the game, and it is out of sight.
    func gameChatClosed() {
        if gameChatVisit?.stage == .chat { gameChatVisit?.stage = .game }
    }

    /// Back from the visit's game ends it. Any other change in Games makes the way back wrong.
    func gamesPathChanged(to path: [GamesDestination]) {
        guard let visit = gameChatVisit, path != visit.gamesPath else { return }
        if visit.stage == .game, path.count < visit.gamesPath.count, visit.gamesPath.starts(with: path) {
            endGameChatVisit(visit)
        } else {
            gameChatVisit = nil
        }
    }

    private func endGameChatVisit(_ visit: GameChatVisit) {
        gameChatVisit = nil
        let cover = PaeoniaAppWindow.window.flatMap { PaeoniaAppWindow.snapshot(of: $0.bounds) }
            .map(LeavingGameCover.init)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { leavingGameCover = cover }
        selectTab(visit.origin)
        withTransaction(transaction) { gamesPath = visit.originGamesPath }
        guard let cover else { return }
        // A turn later, once the tab it covers is in place under it.
        Task { @MainActor in
            guard leavingGameCover?.id == cover.id else { return }
            withAnimation(reduceMotion ? PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionDefault)
                : .spring(duration: PaeoniaMotion.motionSlow, bounce: 0)) {
                leavingGameCover = nil
            }
        }
    }

    /// The Just us button on Us. The first tap teaches the swipe in from the edge instead of opening
    /// the chat, and the next tap opens it. A phone that can't show the lesson, or a person who
    /// can't swipe, opens the chat at once.
    func tapJustUsButton() {
        let lessonCanRun = !reduceMotion && !voiceOverEnabled && !switchControlEnabled
            && allowsCoupleChatSwipe && !isCoupleChatSlidOver
        guard lessonCanRun, SwipeLessons[.justUs].lessonIsDue else {
            showCoupleChat()
            return
        }
        justUsLessons += 1
    }

    /// Shows "Just us" after a tap inside the app: Message or a callout on the partner's avatar,
    /// the call's message button, or a message's banner. Already on screen, it stays. With no chat
    /// on screen, or only the game's chat that it closes, it slides over what is there. Another
    /// chat would stay open under it and mark the partner's messages read, so it opens in Chats.
    func showCoupleChat() {
        guard visibleChatSubject != .couple, !isCoupleChatSlidOver else { return }
        SwipeLessons[.justUs].openedWithButton(peeksCanShow: !reduceMotion)
        let chatOverGame = gameChatSheet.map { ThreadChatSubject.game($0.subject) }
        if visibleChatSubject == nil || visibleChatSubject == chatOverGame {
            gameChatVisit = nil
            // A game's chat still on its way would open under "Just us", or switch tabs under it.
            openingGameChatID = nil
            dismissGameChatSheet()
            isCoupleChatSlidOver = true
        } else {
            openCoupleChat()
        }
    }

    /// Opens the couple chat in Chats, over whatever that tab had pushed, for a push or a link
    /// from outside the app. Already open over the tabs, it stays there.
    func openCoupleChat() {
        guard !isCoupleChatSlidOver else { return }
        selectTab(.questions)
        dailyChatQuestion = nil
        gameChatDestination = nil
        questionsPath = []
        isCoupleChatRequested = true
    }

    /// The live summary feed supplies authorized previews even when APNs is unavailable. While the
    /// partner's avatar is on screen, the message shows in it instead of in a banner. A private topic's
    /// message says only that a message came, as its push does.
    func announcePartnerMessage(
        previous: [ThreadChatSubject: ThreadChatSummary], current: [ThreadChatSubject: ThreadChatSummary]
    ) {
        guard scenePhase == .active, let partnerID = identity.partnerUserID else { return }
        let arrivals = current.values.filter { summary in
            guard let messageID = summary.lastMessageID, let date = summary.lastMessageAt else { return false }
            return summary.lastMessageSenderUserID == partnerID
                && previous[summary.subject]?.lastMessageID != messageID
                && date >= messageNoticeStartedAt
                // A call rang in the open app, which said how it ended.
                && summary.lastMessageCall == nil
                && visibleChatSubject != summary.subject
        }.sorted { ($0.lastMessageAt ?? .distantPast) < ($1.lastMessageAt ?? .distantPast) }
        for summary in arrivals {
            guard let messageID = summary.lastMessageID,
                  let preview = summary.isPrivateTopic == true
                    ? String(localized: .notificationsHiddenPreviewMessage) : summary.lastMessagePreview
            else { continue }
            let notice = PresenceMessageNotice(messageID: messageID, chat: summary.subject, preview: preview)
            if presenceModel.receive(.message(notice)) { continue }
            var title = reactionPartnerName
            var gameKind: GameKind?
            if case .game(let game) = summary.subject {
                gameKind = game.kind
                title = String(
                    localized: .gamesChatMessageTitle(reactionPartnerName, String(localized: game.kind.name))
                )
            }
            var banner = PaeoniaBannerContent.info(
                title: title, message: preview, gameKind: gameKind,
                imageData: PaeoniaAppGroup.partnerAvatarData(),
                systemImage: "bubble.left.and.bubble.right.fill", action: openChatAction(for: summary.subject)
            )
            banner.chat = summary.subject
            bannerCenter.showNews(banner)
        }
    }

    /// What tapping a partner message's banner or the partner's avatar opens: the chat it arrived in.
    func openChatAction(for subject: ThreadChatSubject) -> () -> Void {
        switch subject {
        case .game(let game): { openGameChat(kind: game.kind) }
        case .question(let id): { PaeoniaNotificationRouter.shared.route(.dailyChat(questionID: id)) }
        case .memory(let id): { PaeoniaNotificationRouter.shared.route(.memory(memoryID: id, showsComments: true)) }
        case .story(let id): { PaeoniaNotificationRouter.shared.route(.story(storyID: id, showsReplies: true)) }
        case .couple: { showCoupleChat() }
        }
    }
}
