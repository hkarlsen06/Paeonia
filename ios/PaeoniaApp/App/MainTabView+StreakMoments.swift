import SwiftUI

extension MainTabView {
    /// Only the streak button presents a celebration. A count update stays on the badge.
    func presentingStreakMilestones(on content: some View) -> some View {
        content
            .sheet(item: $streakMilestone) { moment in
                StreakMilestoneView(days: moment.days, kind: moment.kind, onClose: { streakMilestone = nil })
                    .analyticsScreen("streak_milestone")
                    .presentationDetents([.large])
                    .presentationBackground(.paeoniaSurfacePrimary)
            }
            .modifier(UnusedStreakPaymentNotice(
                service: PaeoniaStoreKitService.shared,
                isInFront: selection.wrappedValue == .us && isRestingOnUsOrChats,
                isCovered: isCoveredByOtherScreens,
                shown: $unusedStreakPayment
            ))
    }

    /// Tapping the streak badge. A broken streak that can still be bought back opens
    /// the restore offer; an intact streak opens the read-only detail sheet.
    func openStreakDetails() {
        let streak = dailyChallengeViewModel.streak
        if let day = streak.freshSaveDay, !streak.isRestorable, let userID = identity.currentUserID,
           StreakMilestoneStore().claimSave(on: day, userID: userID) {
            streakMilestone = StreakMilestoneMoment(days: streak.currentCount, kind: .save)
            return
        }
        switch streak.entryDestination {
        case .restore:
            showStreakRestore = true
        case .detail:
            showStreakDetail = true
        case .milestone(let days):
            streakMilestone = StreakMilestoneMoment(days: days)
        }
    }
}
