import SwiftUI

extension MainTabView {
    func followingTabBanners(on content: some View) -> some View {
        followingStories(on: content)
            .onChange(of: chatSummaries.summaries) { old, new in
                announcePartnerMessage(previous: old, current: new)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { messageNoticeStartedAt = Date() }
            }
            .onChange(of: identity.currentUserID) { _, _ in
                resetGameChatNavigation()
            }
            .onChange(of: identity.coupleID) { _, _ in
                resetGameChatNavigation()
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
            .task(id: StoryBadgeKey(stories: storiesViewModel.stories, partner: identity.partnerUserID)) {
                await refreshStoryBadge()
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
