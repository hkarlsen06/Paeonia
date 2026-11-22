import Testing
import UIKit
@testable import PaeoniaApp

struct CallQuickActionsTests {
    @Test func planShowsOnlyWhenPairedUnlockedAndNotPurging() {
        #expect(
            CallQuickActions.plan(
                state: .paired, partnerName: "Robin", isAppLockEnabled: false, isPurging: false
            ) == .show(partnerName: "Robin")
        )
        #expect(
            CallQuickActions.plan(
                state: .paired, partnerName: "  ", isAppLockEnabled: false, isPurging: false
            ) == .clear
        )
        #expect(
            CallQuickActions.plan(
                state: .paired, partnerName: "Robin", isAppLockEnabled: true, isPurging: false
            ) == .clear
        )
        #expect(
            CallQuickActions.plan(
                state: .paired, partnerName: "Robin", isAppLockEnabled: false, isPurging: true
            ) == .clear
        )
    }

    @Test func planClearsOnSignOutUnpairingAndLostAccess() {
        let clearedStates: [AppState] = [
            .unauthenticated, .onboarding, .limitedAuthenticated, .pairedPaywalled,
            .unpaired, .invitePending, .relationshipEndedNotice, .accountClosed, .deletingAccount,
        ]
        for state in clearedStates {
            #expect(
                CallQuickActions.plan(
                    state: state, partnerName: "Robin", isAppLockEnabled: false, isPurging: false
                ) == .clear
            )
        }
        #expect(
            CallQuickActions.plan(
                state: .launching, partnerName: nil, isAppLockEnabled: false, isPurging: false
            ) == .unchanged
        )
        #expect(
            CallQuickActions.plan(
                state: .launching, partnerName: nil, isAppLockEnabled: true, isPurging: false
            ) == .clear
        )
    }

    @Test func shortcutItemMapsToQuickActionStartRequest() throws {
        let voiceItem = UIApplicationShortcutItem(type: CallQuickActions.voiceType, localizedTitle: "Call Robin")
        let videoItem = UIApplicationShortcutItem(type: CallQuickActions.videoType, localizedTitle: "Video call")
        let unknownItem = UIApplicationShortcutItem(type: "no.paeonia.app.other", localizedTitle: "Other")

        let voice = try #require(CallQuickActions.request(for: voiceItem))
        #expect(voice.video == false)
        #expect(voice.source == .quickAction)
        #expect(voice.source.mayJoinLiveCall)

        let video = try #require(CallQuickActions.request(for: videoItem))
        #expect(video.video == true)
        #expect(video.source == .quickAction)
        #expect(video.source.mayJoinLiveCall)

        #expect(CallQuickActions.request(for: unknownItem) == nil)
    }
}
