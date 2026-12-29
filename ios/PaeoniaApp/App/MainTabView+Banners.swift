import SwiftUI

extension MainTabView {
    func followingTabBanners(on content: some View) -> some View {
        followingStories(on: content.background { settingsBanners })
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    messageNoticeStartedAt = Date()
                    Task { PaeoniaNotificationRouter.shared.markTold(await DeliveredNotifications.partnerEvents()) }
                case .background:
                    PaeoniaNotificationRouter.shared.dropWaitingNotices()
                default:
                    break
                }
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
                    bannerCenter: bannerCenter, presenceModel: presenceModel,
                    announcePartnerMessage: announcePartnerMessage(previous:current:)
                )
                MainTabPartnerNewsObserver(
                    dailyChallengeViewModel: dailyChallengeViewModel,
                    mail: models.mail,
                    storiesViewModel: storiesViewModel,
                    partnerUserID: identity.partnerUserID,
                    visibleChatSubject: visibleChatSubject,
                    isActive: scenePhase == .active,
                    startedAt: messageNoticeStartedAt
                )
            }
    }

    private var settingsBanners: some View {
        SettingsBannerObserver(
            viewModel: models.settings(userID: identity.currentUserID),
            editors: settingsEditors,
            partnerName: dailyChallengeParticipants.partnerName,
            bannerCenter: bannerCenter
        )
    }

    var settingsEditors: SettingsEditors {
        models.settingsEditors.editors(userID: identity.currentUserID, coupleID: identity.coupleID)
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
    let presenceModel: PartnerPresenceModel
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
            .onChange(of: dailyChallengeViewModel.hiddenExchangeID) { _, hidden in
                // A preview from before the tap can still be waiting behind an error.
                guard let today = dailyChallengeViewModel.snapshot.todayQuestion, hidden == today.id else { return }
                let chat = ThreadChatSubject.question(today.questionID)
                bannerCenter.dismiss(announcing: chat)
                presenceModel.dismissChatNotices { $0 == chat }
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
    /// When this person last came to the app. A turn that began before is not news.
    let startedAt: Date
    let presenceModel: PartnerPresenceModel
    let partnerSeesYou: PartnerSeesYouLine
    let usVisit: PartnerSeesYouLine.Visit
    let isUsCovered: () -> Bool
    let partnerStatus: PartnerStatusModel
    let chatSummaries: ThreadChatSummaries
    let gamesViewModel: GamesViewModel
    let locationViewModel: LocationMapViewModel
    let topicsViewModel: TopicsViewModel
    let onOpenPresenceRequest: () -> Void
    let showGameBanner: (GameKind, GameNeed) -> Void
    let showSharingBanner: () -> Void

    /// When this person last came to the app. The feeds catch up in the seconds after, and what they
    /// bring then happened while the app was away.
    @State private var cameAt = Date()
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

    /// Says in the avatar or a banner that `kind` needs this person. False when it no longer does, or its
    /// own screen says it.
    private func tellNeed(_ need: GameNeed, of kind: GameKind) -> Bool {
        guard gamesViewModel.needs?[kind] == need, presenceModel.viewer.place.game != kind
            || presenceModel.callCover == .fullScreen else { return false }
        if presenceModel.gameNeedsYou(kind, need) { return true }
        if hasLaunched { showGameBanner(kind, need) }
        return hasLaunched
    }

    private var hasCaughtUp: Bool {
        Date().timeIntervalSince(cameAt) > 5
    }

    /// A run ends when the server could not approve this device's keys in time, as when the app opens
    /// without a connection. Leaving the app and coming back would start it again, and so does the approval.
    private func runAgainOnApproval(coupleID: UUID, _ run: () async -> Void) async {
        let access = EncryptionAccess.shared
        while !Task.isCancelled {
            let checked = access.lastChecked
            await run()
            // A sign-out or another account changes the check too, just before this view goes away.
            guard let user = access.userID else { return }
            for await latest in Observations({ access.lastChecked })
            where latest != checked && access.canOpen(user: user, couple: coupleID) { break }
        }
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
                await runAgainOnApproval(coupleID: coupleID) { await partnerStatus.run(coupleID: coupleID) }
            }
            .task(id: presenceRunKey) {
                guard presenceRunKey.follows, let coupleID = presenceRunKey.coupleID else { return }
                await runAgainOnApproval(coupleID: coupleID) { await presenceModel.run(coupleID: coupleID) }
            }
            .task {
                for await kinds in Observations({ [gamesViewModel] in gamesViewModel.yourTurnKinds }) {
                    presenceModel.yourTurnGames = kinds
                }
            }
            .onChange(of: isHere, initial: true) { _, isHere in
                presenceModel.isHere = isHere
                if isHere { cameAt = Date() }
            }
            .onChange(of: hasLaunched, initial: true) { _, launched in presenceModel.hasLaunched = launched }
            .onChange(of: viewer, initial: true) { _, viewer in presenceModel.viewer = viewer }
            .onChange(of: usVisit, initial: true) { _, visit in partnerSeesYou.follow(visit, isCovered: isUsCovered) }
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
            .onChange(of: gamesViewModel.needs) { _, needs in
                if let needs { presenceModel.dropGameNotice(unlessIn: needs) }
            }
            .onChange(of: gamesViewModel.waits) { previous, current in
                guard isHere else { return }
                for (kind, wait) in PartnerNews.games(from: previous, to: current, since: startedAt) {
                    PaeoniaNotificationRouter.shared.tellOnce([.gameTurn(kind, id: wait.turn.id)]) {
                        tellNeed(wait.need, of: kind)
                    }
                }
            }
            .onChange(of: locationViewModel.partnerSharesLocation) { previous, shares in
                guard previous == false, shares == true, isHere, hasCaughtUp else { return }
                if !presenceModel.receive(.startedSharingLocation), hasLaunched { showSharingBanner() }
            }
    }
}
