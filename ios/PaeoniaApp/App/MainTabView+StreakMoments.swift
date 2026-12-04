import SwiftUI

extension MainTabView {
    /// The streak moment sheet, and the check that opens it.
    func presentingStreakMilestones(on content: some View) -> some View {
        content
            .sheet(item: $streakMilestone) { moment in
                StreakMilestoneView(days: moment.days, kind: moment.kind, onClose: { streakMilestone = nil })
                    .analyticsScreen("streak_milestone")
                    .presentationDetents([.large])
                    .presentationBackground(.paeoniaSurfacePrimary)
            }
            // Checks again whenever the count changes and whenever the screen is free,
            // so a moment reached while a chat or game was open still shows after it.
            .onChange(of: streakMilestoneCheck, initial: true) {
                celebrateStreakMilestoneIfDue()
            }
    }

    private var streakMilestoneStore: StreakMilestoneStore { StreakMilestoneStore() }

    private var streakMilestoneCheck: StreakMilestoneCheck {
        StreakMilestoneCheck(
            count: dailyChallengeViewModel.streak.currentCount,
            savedOn: dailyChallengeViewModel.streak.savedOn,
            countedToday: countedStreakDay,
            userID: identity.currentUserID,
            isScreenBusy: scenePhase != .active
                || !launchIntroComplete
                || AppLockModel.shared.isCovering
                || callCenter?.isShowingCallUI == true
                || PartnerContact.shared.offerIsDue
                || rootCoversHome
                || models.mail.presentation != nil
                || isModalOpen
                || visibleChatSubject != nil
                || openGameKind != nil
                || widgetDrawingPresented.wrappedValue
                || isWidgetPhotoPresented
        )
    }

    /// Today's couple day (`yyyy-MM-dd`) once both partners have shown up for it.
    private var countedStreakDay: String? {
        let streak = dailyChallengeViewModel.streak
        guard streak.currentCount > 0, let today = dailyChallengeViewModel.snapshot.currentDayLocalDate,
              streak.lastQualifiedDate == today
        else { return nil }
        return today
    }

    /// Shows the moment a free save brought the streak back, the milestone moment when
    /// the streak reaches a milestone, or else the day's moment once both partners have
    /// shown up today, if this phone has not celebrated it. One of them shows per day.
    /// Waits while the app is in the background or locked, the launch intro is playing,
    /// a call UI is on screen or leaving, or a sheet, chat, game or drawing is in front,
    /// so it never covers what the person is doing or plays under a call.
    private func celebrateStreakMilestoneIfDue() {
        let check = streakMilestoneCheck
        let streak = dailyChallengeViewModel.streak
        guard !check.isScreenBusy, !streak.isRestorable, let userID = check.userID else { return }
        let isNewDay = check.countedToday.map { streakMilestoneStore.claimDay($0, userID: userID) } ?? false
        if let saveDay = streak.freshSaveDay, claimStreakSave(saveDay, streak.currentCount) {
            streakMilestone = StreakMilestoneMoment(days: streak.currentCount, kind: .save)
        } else if let days = claimStreakMilestone(check.count) {
            streakMilestone = StreakMilestoneMoment(days: days)
        } else if isNewDay {
            streakMilestone = StreakMilestoneMoment(days: streak.currentCount, kind: .day)
        }
    }

    private func claimStreakMilestone(_ count: Int) -> Int? {
        guard let userID = identity.currentUserID else { return nil }
        return streakMilestoneStore.claim(count: count, userID: userID)
    }

    /// Claims the moment for the free save made on `day`, which brought the streak to `count`.
    private func claimStreakSave(_ day: String, _ count: Int) -> Bool {
        guard let userID = identity.currentUserID else { return false }
        return streakMilestoneStore.claimSave(on: day, count: count, userID: userID)
    }
}
