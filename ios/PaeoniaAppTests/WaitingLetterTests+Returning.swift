import Foundation
import Testing
@testable import PaeoniaApp

/// When the invite screen offers the letter to someone who hasn't written anything.
extension WaitingLetterTests {
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
    }

    private var here: WaitingLetterModel.Circumstances { .init(owner: owner) }

    private func leave(_ model: WaitingLetterModel, _ clock: Clock, minutes: Double) {
        var away = here
        away.isActive = false
        away.isInBackground = true
        model.follow(away)
        clock.now += minutes * 60
        model.follow(here)
    }

    /// Sending the code in another app and coming back belongs to inviting.
    @Test(arguments: [(1, false), (9.9, false), (10, true), (600, true)])
    func theLetterIsOfferedToSomeoneWhoWasAwayForTenMinutes(_ minutes: Double, _ isOffered: Bool) {
        let clock = Clock()
        let model = model(clock: { clock.now })
        model.follow(here)
        model.openInvitation(isReturning: false)
        #expect(!model.hasReturned)

        leave(model, clock, minutes: minutes)
        #expect(model.hasReturned == isOffered)
    }

    /// Several short trips in a row, as when an answer is slow, are still the first sitting.
    @Test func shortTripsDoNotAddUp() {
        let clock = Clock()
        let model = model(clock: { clock.now })
        model.follow(here)
        model.openInvitation(isReturning: false)
        for _ in 0..<20 { leave(model, clock, minutes: 1) }
        #expect(!model.hasReturned)
    }

    /// The app was started again, and the phone already had the invitation.
    @Test func theLetterIsOfferedWhenTheAppStartsAgain() {
        let model = model()
        model.follow(here)
        model.openInvitation(isReturning: true)
        #expect(model.hasReturned)
    }

    /// A join link or a sheet from the system can take the invite screen away and bring it back. The
    /// phone has the invitation by then, but it is still the sitting that made it.
    @Test func theSameSittingGoesOnWhenTheInviteScreenIsBuiltAgain() {
        let model = model()
        model.follow(here)
        model.openInvitation(isReturning: false)
        model.openInvitation(isReturning: true)
        #expect(!model.hasReturned)
    }

    /// They left during an earlier step, or a relationship came in between. The invitation is new.
    @Test func aNewInvitationStartsANewFirstSitting() {
        let clock = Clock()
        let model = model(clock: { clock.now })
        model.follow(here)
        leave(model, clock, minutes: 60)
        model.openInvitation(isReturning: false)
        #expect(!model.hasReturned)
        leave(model, clock, minutes: 60)
        #expect(model.hasReturned)

        model.follow(.init(owner: owner, couple: couple))
        #expect(!model.hasReturned)
        model.follow(here)
        model.openInvitation(isReturning: false)
        #expect(!model.hasReturned)
    }
}
