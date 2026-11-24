import SwiftUI

/// The identity of the task that runs the presence model. A new couple, or the app coming back to
/// the foreground, starts it again. A call keeps it running in the background.
struct PresenceRunKey: Hashable {
    var coupleID: UUID?
    var follows: Bool
}

/// The partner's avatar over every screen (`Features/Presence`).
extension MainTabView {
    var presenceModel: PartnerPresenceModel { models.presence }

    /// The tabs with "Just us" that pulls in from the right edge, under the call overlay. The overlay
    /// is outside "Just us", so its composer keeps the avatar and the bubble clear, and its call
    /// button has the starter.
    var tabsUnderOverlays: some View {
        tabNavigation
            .coupleChatSlideOver(
                isPresented: $isCoupleChatSlidOver, isEnabled: allowsCoupleChatSwipe, peeks: coupleChatPeekIsWelcome,
                partnerOpened: presenceModel.partnerOpenedCoupleChat, partnerPeeks: coupleChatPartnerPeekIsWelcome,
                lessons: justUsLessons
            )
            .callOverlay(
                participants: dailyChallengeParticipants, presence: presenceModel, coupleID: identity.coupleID,
                deepLink: $pendingCallDeepLink)
            .modifier(CallPhotoKeeping(userID: identity.currentUserID, memories: memoriesViewModel))
            .modifier(CallTogetherSharing(
                openTopic: openTopicKey, openMemory: memoriesPath.last, topics: topicsViewModel,
                rounds: models.topicRounds, presence: presenceModel))
    }

    /// The topic on screen in the Questions tab, if one is.
    private var openTopicKey: String? {
        if case let .topic(key) = questionsPath.last { key } else { nil }
    }

    /// Runs the presence model while the app is in front or a call runs, keeps it told what is on
    /// screen, and opens what the avatar asks for. The model is in the environment for Settings.
    func runningPresence(on content: some View) -> some View {
        content
            .environment(presenceModel)
            // The partner's battery and weather on the Us tab, and "Share my battery" in Settings.
            .environment(models.partnerStatus)
            .task(id: partnerStatusCoupleID) {
                guard let coupleID = partnerStatusCoupleID else { return }
                await models.partnerStatus.run(coupleID: coupleID)
            }
            .task(id: presenceRunKey) { await runPresence(presenceRunKey) }
            .onChange(of: isHere, initial: true) { _, isHere in presenceModel.isHere = isHere }
            .onChange(of: presenceViewer, initial: true) { _, viewer in presenceModel.viewer = viewer }
            .onChange(of: unreadPartnerChats, initial: true) { _, chats in presenceModel.unreadChats = chats }
            // A notification from the partner that arrives while the app is open shows in the avatar.
            .onAppear {
                PaeoniaNotificationRouter.shared.takePartnerNotices(for: presenceModel) { [presenceModel] notice in
                    presenceModel.receiveNow(.update(notice))
                }
            }
            .onDisappear { PaeoniaNotificationRouter.shared.stopTakingPartnerNotices(for: presenceModel) }
            .onChange(of: presenceModel.openRequest) { _, request in
                if request != nil { openPresenceRequest() }
            }
            // The full call screen covers the game, so it says when a game newly needs this person.
            .onChange(of: gamesViewModel.needs) { previous, current in
                let openGame = presenceModel.viewer.openGame
                guard let news = GameNeed.newlyNeeded(previous: previous, current: current, openGame: openGame)
                else { return }
                presenceModel.gameNeedsYou(news.kind, news.need)
            }
    }

    /// A short trip to Control Center or a system alert keeps this person here. Leaving for the
    /// background takes them out of the room, and the partner sees them go.
    private var isHere: Bool {
        scenePhase != .background
    }

    /// During a call the model keeps following the partner with the app in the background, so
    /// Picture in Picture shows where they are. The partner still sees this person go.
    private var presenceRunKey: PresenceRunKey {
        PresenceRunKey(coupleID: identity.coupleID, follows: isHere || callCenter?.isInCall == true)
    }

    private var partnerStatusCoupleID: UUID? {
        isHere ? identity.coupleID : nil
    }

    private func runPresence(_ key: PresenceRunKey) async {
        guard key.follows, let coupleID = key.coupleID else { return }
        await presenceModel.run(coupleID: coupleID)
    }

    /// The chats where the partner wrote something this person has not read, as the Chats list counts
    /// them, newest first, leaving out the one on screen, which reads it. The thread breaks a tie, so
    /// the order stays put between reads.
    private var unreadPartnerChats: [ThreadChatSubject] {
        chatSummaries.summaries.values
            .filter { $0.subject != visibleChatSubject && chatSummaries.isUnread($0.subject) }
            .sorted {
                ($0.lastMessageAt ?? .distantPast, $0.threadID.uuidString)
                    > ($1.lastMessageAt ?? .distantPast, $1.threadID.uuidString)
            }
            .map(\.subject)
    }

    /// What this person has on screen, so the avatar leaves out the chat and the game they are in.
    private var presenceViewer: PresenceViewerPlace {
        let openGame = openGameKind
        return PresenceViewerPlace(
            visibleChat: visibleChatSubject,
            openGame: openGame,
            gameChat: identity.coupleID.flatMap { coupleID in
                openGame.map { GameChatSubject(coupleID: coupleID, kind: $0) }
            },
            // Open on the Us tab whichever tab shows, so a trip to another tab doesn't tell the
            // partner again that this person opened it.
            isDrawing: widgetDrawingPresented.wrappedValue
        )
    }

    /// Opens what a tap on the partner's avatar asked for. The avatar has closed the sheets and
    /// covers over the tabs first.
    private func openPresenceRequest() {
        switch presenceModel.takeOpenRequest() {
        case let .chat(subject):
            openChatAction(for: subject)()
        case let .game(kind):
            isCoupleChatSlidOver = false
            gameChatVisit = nil
            dismissGameChatSheet()
            openGameFromHome(.game(kind))
        case .drawing:
            isCoupleChatSlidOver = false
            gameChatVisit = nil
            dismissGameChatSheet()
            actions.openWidgetDrawing()
        case let .link(link):
            isCoupleChatSlidOver = false
            gameChatVisit = nil
            PaeoniaNotificationRouter.shared.route(link)
        case nil:
            break
        }
    }
}

/// Tells the partner during a call which topic, memory or live round question this person opens, and
/// says on the call what the partner opened from Together (`CallTogether`). The call's window has no
/// app environment, so the app says it as the topic, the memory or the round's question opens. Today's
/// question says it from the Together sheet. A private topic is never named outside it, so its callout
/// says only that a topic opened or started. An open round screen moves to the partner's round
/// question without a callout. The partner's news comes from the call and not from a view's change,
/// so it arrives with the app in the background too, for Picture in Picture.
struct CallTogetherSharing: ViewModifier {
    let openTopic: String?
    let openMemory: UUID?
    let topics: TopicsViewModel
    let rounds: TopicRoundCoordinator
    let presence: PartnerPresenceModel

    @Environment(CallCenter.self) private var callCenter: CallCenter?

    func body(content: Content) -> some View {
        content
            .onChange(of: openTopic) { _, key in
                if let key { callCenter?.engine.shareTogether(.topic(key: key)) }
            }
            .onChange(of: openMemory) { _, id in
                if let id { callCenter?.engine.shareTogether(.memory(id: id)) }
            }
            .onChange(of: rounds.round) { _, round in
                if let round { callCenter?.engine.shareTogether(.round(round)) }
            }
            .task { await followPartnerTogether() }
    }

    private func followPartnerTogether() async {
        guard let callCenter else { return }
        var last = callCenter.session?.partnerTogether
        for await news in Observations({ callCenter.session?.partnerTogether }) where news != last {
            last = news
            guard let news else { continue }
            if case let .round(round) = news.together, rounds.follow(round) { continue }
            presence.partnerOpenedTogether(notice(for: news.together))
        }
    }

    private func notice(for together: CallTogether) -> CallTogetherNotice {
        let key: String? = switch together {
        case let .topic(key): key
        case let .round(round): round.topicKey
        case .question, .memory: nil
        }
        guard let key, let topic = topics.topic(key) else {
            return CallTogetherNotice(together: together)
        }
        return CallTogetherNotice(together: together, topicTitle: topic.isPrivate ? nil : topic.title, knowsTopic: true)
    }
}

/// Saves photos taken during a call in a memory of the signed-in person's (`keepCallPhoto`). The
/// call's notice opens that memory.
struct CallPhotoKeeping: ViewModifier {
    let userID: UUID?
    let memories: MemoriesViewModel

    @Environment(CallCenter.self) private var callCenter: CallCenter?

    func body(content: Content) -> some View {
        content.task(id: userID) {
            guard userID != nil else {
                callCenter?.keepPhoto = nil
                return
            }
            callCenter?.keepPhoto = { [memories] photo, motion, callID in
                await memories.keepCallPhoto(photo, motion: motion, callID: callID)
            }
        }
    }
}
