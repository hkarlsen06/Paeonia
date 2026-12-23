import SwiftUI

extension MainTabView {
    func followingTabBanners(on content: some View) -> some View {
        followingStories(on: content)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { messageNoticeStartedAt = Date() }
            }
            .onChange(of: identity.currentUserID) { _, _ in
                resetGameChatNavigation()
            }
            .onChange(of: identity.coupleID) { _, _ in
                resetGameChatNavigation()
            }
            .background {
                MainTabBannerObserver(
                    chatSummaries: chatSummaries,
                    dailyChallengeViewModel: dailyChallengeViewModel,
                    topicsViewModel: topicsViewModel,
                    coupleDatesViewModel: coupleDatesViewModel,
                    favoritesStore: favoritesStore,
                    milestoneViewModel: milestoneViewModel,
                    storiesViewModel: storiesViewModel,
                    bannerCenter: bannerCenter,
                    announcePartnerMessage: announcePartnerMessage(previous:current:)
                )
            }
    }

    private func followingStories(on content: some View) -> some View {
        content
            .task(id: identity.currentUserID) {
                storiesViewModel.setSyncAfterLocalChange { await actions.syncAfterLocalChange() }
                await storiesViewModel.configure(ownerUserID: identity.currentUserID, coupleID: identity.coupleID)
                await storiesViewModel.observeStoreChanges()
            }
            .onChange(of: identity.coupleID) { _, coupleID in
                storiesViewModel.updateCoupleID(coupleID)
            }
            .background {
                MainTabStoryBadgeObserver(
                    storiesViewModel: storiesViewModel,
                    partnerUserID: identity.partnerUserID,
                    storyBadgeDate: $storyBadgeDate
                )
            }
    }

    func updateDailyChatBanner(for question: DailyChallengeQuestion?) {
        if question == nil {
            bannerCenter.show(
                .error(
                    title: String(localized: .dailyChatErrorUnavailableTitle),
                    message: String(localized: .dailyChatErrorUnavailableMessage)
                ),
                for: .openDailyChat
            )
        } else {
            bannerCenter.dismiss(for: .openDailyChat)
        }
    }
}

/// Isolated observer scope for live-feed demand so `gamesViewModel.partnerGameKinds` updates
/// never re-evaluate `MainTabView.body`.
struct MainTabLiveFeedDemandObserver: View {
    let visibleTab: MainTab
    let gamesViewModel: GamesViewModel
    let retainedGames: Set<GameKind>

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .liveFeedDemand(
                visibleTab: visibleTab,
                partnerGames: gamesViewModel.partnerGameKinds,
                retainedGames: retainedGames
            )
    }
}

/// Isolated observer scope for tab-level banners and topic unread syncing so model updates
/// never re-evaluate `MainTabView.body` or sibling tabs.
private struct MainTabBannerObserver: View {
    let chatSummaries: ThreadChatSummaries
    let dailyChallengeViewModel: DailyChallengeViewModel
    let topicsViewModel: TopicsViewModel
    let coupleDatesViewModel: CoupleDatesViewModel
    let favoritesStore: FavoritesStore
    let milestoneViewModel: RelationshipMilestoneViewModel
    let storiesViewModel: StoriesViewModel
    let bannerCenter: PaeoniaBannerCenter
    let announcePartnerMessage: ([ThreadChatSubject: ThreadChatSummary], [ThreadChatSubject: ThreadChatSummary]) -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: chatSummaries.summaries) { old, new in
                announcePartnerMessage(old, new)
            }
            .onChange(of: dailyChallengeViewModel.unreadChats.compactMap(\.topicKey)) {
                topicsViewModel.followWaitingTopics()
            }
            .onChange(of: dailyChallengeViewModel.homeCardState.hasPartnerAnsweredToday) { _, answered in
                if answered { bannerCenter.dismiss(for: .waitingForAnswer) }
            }
            .onChange(of: dailyChallengeViewModel.snapshot.todayQuestion?.id) {
                bannerCenter.dismiss(for: .waitingForAnswer)
            }
            .onChange(of: coupleDatesViewModel.error) { _, error in
                guard let error else { return }
                bannerCenter.show(.error(message: error.message))
                coupleDatesViewModel.clearError()
            }
            .onChange(of: favoritesStore.notice) { _, notice in
                guard let notice else { return }
                bannerCenter.show(notice.banner)
                favoritesStore.clearNotice()
            }
            .onChange(of: milestoneViewModel.error) { _, error in
                guard let error else { return }
                bannerCenter.show(.error(message: error.message))
                milestoneViewModel.clearError()
            }
            .onChange(of: storiesViewModel.postFailure) { _, failure in
                guard let failure else {
                    bannerCenter.dismiss(for: .storyPost)
                    return
                }
                bannerCenter.show(PaeoniaBannerContent(
                    style: .error,
                    message: failure.unconfirmed
                        ? String(localized: .storiesErrorPostUnconfirmed)
                        : String(localized: .storiesErrorPostRefused),
                    action: {
                        Task {
                            guard storiesViewModel.postFailure == failure else { return }
                            await storiesViewModel.retryRefusedPost()
                        }
                    },
                    timing: .untilDismissed
                ), for: .storyPost)
            }
            .onChange(of: storiesViewModel.error) { _, error in
                guard let error else { return }
                let timing: PaeoniaBannerTiming = switch error {
                case .deleteOffline, .noteOffline: .untilOnline
                default: .standard
                }
                bannerCenter.show(.error(message: error.message, timing: timing))
                storiesViewModel.clearError()
            }
    }
}

/// Isolated observer scope for unseen-story badge expiry so `storiesViewModel.stories` updates
/// only touch `MainTabView` when the unseen expiry timer actually advances `storyBadgeDate`.
private struct MainTabStoryBadgeObserver: View {
    let storiesViewModel: StoriesViewModel
    let partnerUserID: UUID?
    @Binding var storyBadgeDate: Date

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: StoryBadgeKey(stories: storiesViewModel.stories, partner: partnerUserID)) {
                while !Task.isCancelled {
                    let now = Date()
                    storyBadgeDate = now
                    guard let expiry = StoryTimeline.nextUnseenExpiry(
                        storiesViewModel.stories,
                        partner: partnerUserID,
                        at: now
                    ) else { return }
                    do {
                        try await Task.sleep(for: .seconds(expiry.timeIntervalSince(now)))
                    } catch {
                        return
                    }
                }
            }
    }
}

/// Isolated observer scope for presence, partner status, unread partner chats, and game needs
/// so live battery/weather/presence ticks never re-evaluate `MainTabView.body` or the 5 tabs.
struct MainTabPresenceObserver: View {
    let coupleID: UUID?
    let isHere: Bool
    let hasLaunched: Bool
    let viewer: PresenceViewerPlace
    let visibleChatSubject: ThreadChatSubject?
    let openGameKind: GameKind?
    let presenceModel: PartnerPresenceModel
    let partnerStatus: PartnerStatusModel
    let chatSummaries: ThreadChatSummaries
    let gamesViewModel: GamesViewModel
    let locationViewModel: LocationMapViewModel
    let topicsViewModel: TopicsViewModel
    let onOpenPresenceRequest: () -> Void
    let showGameBanner: (GameKind, GameNeed) -> Void

    @Environment(CallCenter.self) private var callCenter: CallCenter?

    private var presenceFront: PresenceFront.State {
        isHere ? .at(presenceModel.ownPlace) : .away
    }

    private var presenceRunKey: PresenceRunKey {
        PresenceRunKey(coupleID: coupleID, follows: isHere || callCenter?.isInCall == true)
    }

    private var partnerStatusCoupleID: UUID? {
        isHere ? coupleID : nil
    }

    private var unreadPartnerChats: [ThreadChatSubject] {
        chatSummaries.summaries.values
            .filter { $0.subject != visibleChatSubject && chatSummaries.isUnread($0.subject) }
            .sorted {
                ($0.lastMessageAt ?? .distantPast, $0.threadID.uuidString)
                    > ($1.lastMessageAt ?? .distantPast, $1.threadID.uuidString)
            }
            .map(\.subject)
    }

    private var partnerLastInAppAt: Date? {
        guard let reading = partnerStatus.reading, !reading.partnerInApp else { return nil }
        return reading.partnerLastInAppAt
    }

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: partnerStatusCoupleID) {
                guard let coupleID = partnerStatusCoupleID else { return }
                await partnerStatus.run(coupleID: coupleID)
            }
            .task(id: presenceRunKey) {
                guard presenceRunKey.follows, let coupleID = presenceRunKey.coupleID else { return }
                await presenceModel.run(coupleID: coupleID)
            }
            .task {
                for await kinds in Observations({ [gamesViewModel] in gamesViewModel.yourTurnKinds }) {
                    presenceModel.yourTurnGames = kinds
                }
            }
            .onChange(of: isHere, initial: true) { _, isHere in presenceModel.isHere = isHere }
            .onChange(of: hasLaunched, initial: true) { _, launched in presenceModel.hasLaunched = launched }
            .onChange(of: viewer, initial: true) { _, viewer in presenceModel.viewer = viewer }
            .onChange(of: presenceFront, initial: true) { _, front in PresenceFront.shared.update(front) }
            .onDisappear { PresenceFront.shared.update(.unknown) }
            .onChange(of: unreadPartnerChats, initial: true) { _, chats in presenceModel.unreadChats = chats }
            .onChange(of: partnerLastInAppAt, initial: true) { _, date in presenceModel.lastInAppAt = date }
            .onChange(of: presenceModel.partner, initial: true) { _, partner in PartnerPlace.shared.update(partner) }
            .onAppear {
                presenceModel.nameTopic = { [topicsViewModel] key in
                    topicsViewModel.topic(key).flatMap { $0.isPrivate ? nil : $0.title }
                }
                PaeoniaNotificationRouter.shared.takePartnerNotices(for: presenceModel) { [presenceModel] notice in
                    presenceModel.receiveNow(.update(notice))
                }
            }
            .onDisappear { PaeoniaNotificationRouter.shared.stopTakingPartnerNotices(for: presenceModel) }
            .onChange(of: presenceModel.openRequest) { _, request in
                if request != nil { onOpenPresenceRequest() }
            }
            .onChange(of: gamesViewModel.needs) { previous, current in
                if let current { presenceModel.dropGameNotice(unlessIn: current) }
                guard isHere, let news = GameNeed.newlyNeeded(
                    previous: previous, current: current, openGame: openGameKind)
                else { return }
                if !presenceModel.gameNeedsYou(news.kind, news.need), hasLaunched {
                    showGameBanner(news.kind, news.need)
                }
            }
            .onChange(of: locationViewModel.partnerSharesLocation) { previous, shares in
                if previous == false, shares == true { presenceModel.receive(.startedSharingLocation) }
            }
    }
}
