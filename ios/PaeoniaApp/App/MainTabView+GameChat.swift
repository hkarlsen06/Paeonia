import SwiftUI

struct GameChatDestination: Hashable, Identifiable {
    let subject: GameChatSubject
    let viewModel: ThreadChatViewModel

    var id: UUID { subject.id }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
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
        dismissGameChatSheet()
        openingGameChatID = nil
    }

    /// Closes a game's chat over the game, and one still on its way there.
    func dismissGameChatSheet() {
        gameChatSheet = nil
        pendingGameChatSheet = nil
    }

    /// Shared chat dependencies and the root-owned game navigation actions. Uses the stable
    /// `MainTabModels.threadChatBridge` so routine `MainTabView` updates don't invalidate
    /// `@Environment(\.threadChatContext)` descendants unless identity or services changed.
    var threadChatContext: ThreadChatContext {
        let bridge = models.threadChatBridge
        bridge.syncAfterLocalChange = actions.syncAfterLocalChange
        bridge.onReportedAndLeft = actions.leftRelationship
        bridge.gamePreview = { [gamesViewModel] kind in await gamesViewModel.chatPreview(for: kind) }
        bridge.openGameChat = { kind, source, result in
            openGameChat(kind: kind, source: source, result: result)
        }
        bridge.chatVisibilityChanged = { subject, isVisible in
            if isVisible {
                visibleChatSubject = subject
                bannerCenter.dismiss(announcing: subject)
            } else if visibleChatSubject == subject {
                visibleChatSubject = nil
            }
        }
        bridge.preservesGamePresentation = { kind in
            selection.wrappedValue == .questions && gamesPath.contains(.game(kind))
        }
        var context = ThreadChatContext(
            coupleID: identity.coupleID,
            participants: dailyChallengeParticipants,
            summaries: chatSummaries,
            memories: memoriesViewModel,
            gameDrawings: gamesViewModel.historyDrawings,
            service: dailyChallengeViewModel.chatService,
            operationProvider: dailyChallengeViewModel.operationProvider,
            syncAfterLocalChange: { await bridge.syncAfterLocalChange?() },
            reporting: ChatReporting(
                service: dependencies.settingsPrivacyService,
                operationProvider: dependencies.settingsPrivacyOperationProvider,
                onReportedAndLeft: { bridge.onReportedAndLeft() }
            ),
            actionBridge: bridge
        )
        context.gamePreview = { kind in await bridge.gamePreview?(kind) }
        context.openGameChat = { kind, source, result in bridge.openGameChat?(kind, source, result) }
        context.chatVisibilityChanged = { subject, isVisible in bridge.chatVisibilityChanged?(subject, isVisible) }
        context.preservesGamePresentation = { kind in bridge.preservesGamePresentation(kind) }
        return context
    }

    var retainedGameKinds: Set<GameKind> {
        guard selection.wrappedValue == .questions else { return [] }
        return Set(gamesPath.compactMap { destination in
            if case let .game(kind) = destination { return kind }
            return nil
        })
    }

    /// Opens a game's chat over the game, switching to Games and opening the game first when
    /// another tab is in front. The game's Back then leads to the Games hub, and the other tab
    /// stays as it was. A game that can't open yet, because Games has not loaded or the
    /// first-time steps come first, has its chat open in Chats instead.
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

    /// Brings a screen of the game to the front of Games and selects the tab. A screen of the
    /// game already open there stays. False when the game can't open yet.
    private func showGame(_ kind: GameKind, for requestID: UUID) async -> Bool {
        if gamesPath.last?.gameKind != kind, !gamesViewModel.opensDirectly(kind) {
            // From this phone only, so a chat that has to open in Chats does not wait on the network.
            gamesViewModel.configure(participants: gamesParticipants)
            await gamesViewModel.reload()
            guard openingGameChatID == requestID, gamesViewModel.opensDirectly(kind) else { return false }
        }
        if gamesPath.last?.gameKind != kind {
            gameChatSheet = nil
            // At once, so the screen it replaces is gone before the new one shrinks under the
            // panel. Both share the stack the shrink draws smaller.
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { gamesPath = [.game(kind)] }
        }
        selectTab(.games)
        return true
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
            // A game's chat still on its way would open under "Just us", or switch tabs under it.
            openingGameChatID = nil
            dismissGameChatSheet()
            isCoupleChatSlidOver = true
        } else {
            openCoupleChat()
        }
    }

    /// Us, and "Just us" slides over it once the tabs have come in after the first day. Pushed
    /// in Chats while the tabs were still arriving, the chat's layout moved as it opened.
    func openFirstDayChat() async {
        selection.wrappedValue = .us
        let arrival: Duration = reduceMotion ? .milliseconds(100) : .seconds(PaeoniaMotion.motionCelebration)
        do {
            try await Task.sleep(for: arrival)
            // Home stays hidden until its first layout is in (`settleHomeLayout`), so the chat
            // would slide over an empty screen.
            for _ in 0..<60 where isWaitingForHomeLayout {
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch { return }
        guard isCurrent(.firstDayChat) else { return }
        showCoupleChat()
        self.deepLink.wrappedValue = nil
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
        // A live edit, deletion or read on another device also invalidates a preview behind an error.
        bannerCenter.dismissChatNotices { chat in
            guard let before = previous[chat], let now = current[chat] else { return true }
            return before.lastMessageID != now.lastMessageID || before.lastMessagePreview != now.lastMessagePreview
                || before.isPrivateTopic != now.isPrivateTopic || !chatSummaries.isUnread(chat)
        }
        guard scenePhase == .active, let partnerID = identity.partnerUserID else { return }
        let arrivals = current.values.filter { summary in
            guard let messageID = summary.lastMessageID, let date = summary.lastMessageAt else { return false }
            return summary.lastMessageSenderUserID == partnerID
                && chatSummaries.isUnread(summary.subject)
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
