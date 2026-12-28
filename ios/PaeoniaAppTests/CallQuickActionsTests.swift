import Testing
import UIKit
@testable import PaeoniaApp

struct CallQuickActionsTests {
    private let couple = UUID()

    @Test func planShowsOnlyWhenPairedUnlockedAndNotPurging() {
        #expect(
            CallQuickActions.plan(
                state: .paired, partnerName: "Robin", coupleID: couple, isAppLockEnabled: false, isPurging: false
            ) == .show(partnerName: "Robin", coupleID: couple)
        )
        #expect(
            CallQuickActions.plan(
                state: .paired, partnerName: "  ", coupleID: couple, isAppLockEnabled: false, isPurging: false
            ) == .clear
        )
        #expect(
            CallQuickActions.plan(
                state: .paired, partnerName: "Robin", coupleID: couple, isAppLockEnabled: true, isPurging: false
            ) == .clear
        )
        #expect(
            CallQuickActions.plan(
                state: .paired, partnerName: "Robin", coupleID: couple, isAppLockEnabled: false, isPurging: true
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
                    state: state, partnerName: "Robin", coupleID: couple, isAppLockEnabled: false, isPurging: false
                ) == .clear
            )
        }
        #expect(
            CallQuickActions.plan(
                state: .launching, partnerName: nil, coupleID: couple, isAppLockEnabled: false, isPurging: false
            ) == .unchanged
        )
        #expect(
            CallQuickActions.plan(
                state: .launching, partnerName: nil, coupleID: couple, isAppLockEnabled: true, isPurging: false
            ) == .clear
        )
    }

    /// Nobody can tell later whom an action without a couple was made for.
    @Test func noActionShowsBeforeThePhoneKnowsTheCouple() {
        #expect(CallQuickActions.plan(
            state: .paired, partnerName: "Robin", coupleID: nil, isAppLockEnabled: false, isPurging: false) == .clear)
    }

    @MainActor
    @Test func anActionCallsOnlyTheCoupleItWasMadeFor() throws {
        for item in CallQuickActions.items(partnerName: "Robin", coupleID: couple) {
            // The phone has moved on to another couple since.
            let request = try #require(CallQuickActions.request(for: item, heldCoupleID: UUID()))
            #expect(request.source == .quickAction)
            #expect(request.video == (item.type == CallQuickActions.videoType))
            #expect(request.isFor(coupleID: couple, partnerID: UUID()))
            #expect(!request.isFor(coupleID: UUID(), partnerID: UUID()))
        }
        let unknown = UIApplicationShortcutItem(type: "no.paeonia.app.other", localizedTitle: "Other")
        #expect(CallQuickActions.request(for: unknown, heldCoupleID: couple) == nil)
    }

    /// Builds before 1.1.1 made actions that say no couple.
    @MainActor
    @Test func anActionFromAnEarlierBuildCallsTheCoupleThePhoneHeldOrNobody() throws {
        let old = UIApplicationShortcutItem(type: CallQuickActions.voiceType, localizedTitle: "Call Robin")
        let request = try #require(CallQuickActions.request(for: old, heldCoupleID: couple))
        #expect(request.isFor(coupleID: couple, partnerID: UUID()))
        #expect(!request.isFor(coupleID: UUID(), partnerID: UUID()))
        #expect(CallQuickActions.request(for: old, heldCoupleID: nil) == nil)
    }
}
