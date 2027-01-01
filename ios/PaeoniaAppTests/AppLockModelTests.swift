import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct AppLockModelTests {
    private typealias Fixture = AppLockTestFixture

    @Test func coldLaunchIsLockedOnlyWhenEnabled() {
        #expect(Fixture(enabled: true).model.isLocked)
        #expect(!Fixture(enabled: false).model.isLocked)
    }

    @Test func queriesGetNothingOnceTheTimeAwayWouldLock() async {
        let fixture = Fixture(enabled: true, timeout: .afterOneMinute)
        #expect(fixture.model.hidesContentFromQueries)
        fixture.authenticator.result = .success
        await fixture.model.unlock()
        #expect(!fixture.model.hidesContentFromQueries)

        // In the background the lock has not decided yet, and Siri and Spotlight ask now.
        fixture.model.sceneDidEnterBackground()
        fixture.clock.instant += .seconds(59)
        #expect(!fixture.model.hidesContentFromQueries)
        fixture.clock.instant += .seconds(1)
        #expect(!fixture.model.isLocked)
        #expect(fixture.model.hidesContentFromQueries)

        #expect(!Fixture(enabled: false).model.hidesContentFromQueries)
    }

    @Test func inactiveAloneKeepsAnUnlockedAppUnlocked() async {
        let fixture = Fixture(enabled: true, timeout: .immediately)
        fixture.authenticator.result = .success
        await fixture.model.unlock()
        #expect(!fixture.model.isLocked)

        fixture.model.sceneWillResignActive()
        #expect(fixture.model.isShielding)
        #expect(fixture.model.isCovering)
        fixture.model.sceneDidBecomeActive()

        #expect(!fixture.model.isLocked)
        #expect(!fixture.model.isCovering)
    }

    @Test func returningWithinTheGracePeriodStaysUnlocked() async {
        let fixture = Fixture(enabled: true, timeout: .afterOneMinute)
        fixture.authenticator.result = .success
        await fixture.model.unlock()

        fixture.leaveAndReturn(afterSeconds: 30)

        #expect(!fixture.model.isLocked)
    }

    @Test func returningAfterTheGracePeriodLocks() async {
        let fixture = Fixture(enabled: true, timeout: .afterOneMinute)
        fixture.authenticator.result = .success
        await fixture.model.unlock()
        fixture.authenticator.result = .cancelled

        fixture.leaveAndReturn(afterSeconds: 61)

        #expect(fixture.model.isLocked)
    }

    @Test func immediatelyLocksOnAnyTripToTheBackground() async {
        let fixture = Fixture(enabled: true, timeout: .immediately)
        fixture.authenticator.result = .success
        await fixture.model.unlock()
        fixture.authenticator.result = .cancelled

        fixture.leaveAndReturn(afterSeconds: 0)

        #expect(fixture.model.isLocked)
    }

    @Test func cancellingThePromptKeepsTheAppLocked() async {
        let fixture = Fixture(enabled: true)
        fixture.authenticator.result = .cancelled
        await fixture.model.unlock()
        #expect(fixture.model.isLocked)
        #expect(!fixture.model.lastUnlockFailed)

        fixture.authenticator.result = .failed
        await fixture.model.unlock()
        #expect(fixture.model.isLocked)
        #expect(fixture.model.lastUnlockFailed)
    }

    /// Without the button there is no way in, and while a prompt is on its way it would only flash by.
    @Test func theLockOffersItsButtonOnceNoPromptOpensByItself() async {
        let fixture = Fixture(enabled: true)
        let model = fixture.model
        func promptEnds() async { for _ in 0..<20 { await Task.yield() } }

        // They leave during the first prompt. Another one opens when they come back.
        model.sceneDidBecomeActive()
        model.sceneWillResignActive()
        model.sceneDidEnterBackground()
        await promptEnds()
        #expect(!model.needsUnlockByHand)

        model.sceneDidBecomeActive()
        await promptEnds()
        #expect(model.needsUnlockByHand)

        // Once the app is open, its shield is the mark alone.
        fixture.authenticator.result = .success
        await model.unlock()
        model.sceneWillResignActive()
        #expect(!model.needsUnlockByHand)
    }

    @Test func aPhoneWithoutAPasscodeNeverShutsThePersonOut() async {
        let fixture = Fixture(enabled: true)
        fixture.authenticator.result = .unavailable

        await fixture.model.unlock()

        #expect(!fixture.model.isLocked)
        #expect(!fixture.model.isEnabled)
        #expect(!fixture.store.isEnabled)
        #expect(fixture.model.notice == .turnedOffNoPasscode)
    }

    @Test func losingThePasscodeWhileAwayUnlocksOnReturn() async {
        let fixture = Fixture(enabled: true)
        fixture.authenticator.result = .success
        await fixture.model.unlock()
        fixture.authenticator.canAuthenticate = false

        fixture.leaveAndReturn(afterSeconds: 3_600)

        #expect(!fixture.model.isLocked)
        #expect(!fixture.model.isEnabled)
        #expect(fixture.model.notice == .turnedOffNoPasscode)
    }

    @Test func turningTheLockOnNeedsASuccessfulAuthentication() async {
        let fixture = Fixture(enabled: false)
        fixture.authenticator.result = .cancelled
        #expect(await fixture.model.setEnabled(true) == false)
        #expect(!fixture.model.isEnabled)
        #expect(!fixture.store.isEnabled)

        fixture.authenticator.result = .success
        #expect(await fixture.model.setEnabled(true))
        #expect(fixture.model.isEnabled)
        #expect(fixture.store.isEnabled)
        #expect(!fixture.model.isLocked)
    }

    @Test func theLockCannotBeTurnedOnWithoutAPasscode() async {
        let fixture = Fixture(enabled: false)
        fixture.authenticator.canAuthenticate = false
        fixture.authenticator.result = .success

        #expect(await fixture.model.setEnabled(true) == false)
        #expect(!fixture.model.isEnabled)
    }

    @Test func turningTheLockOffNeedsASuccessfulAuthentication() async {
        let fixture = Fixture(enabled: true)
        fixture.authenticator.result = .success
        await fixture.model.unlock()

        fixture.authenticator.result = .failed
        #expect(await fixture.model.setEnabled(false) == false)
        #expect(fixture.model.isEnabled)

        fixture.authenticator.result = .success
        #expect(await fixture.model.setEnabled(false))
        #expect(!fixture.store.isEnabled)
    }

    @Test func signingOutClearsTheLock() {
        let fixture = Fixture(enabled: true, timeout: .afterFifteenMinutes)

        fixture.model.reset()

        #expect(!fixture.model.isEnabled)
        #expect(!fixture.model.isLocked)
        #expect(!fixture.store.isEnabled)
        #expect(fixture.store.timeout == .default)
    }

    @Test func coverFollowsLockAndShield() async {
        let fixture = Fixture(enabled: true)
        var covers: [Bool] = []
        fixture.model.onCoverChange = { covers.append($0) }
        fixture.authenticator.result = .success

        await fixture.model.unlock()
        fixture.model.sceneWillResignActive()
        fixture.model.sceneDidBecomeActive()

        #expect(covers == [false, true, false])
    }

    @Test func anAnnouncementBehindTheLockIsSkippedNotSaved() async {
        let fixture = Fixture(enabled: true)
        var spoken: [String] = []
        func announce(_ text: String) {
            ScreenAnnouncement(text).post(behind: fixture.model) { spoken.append(String($0.characters)) }
        }
        announce("Their answer at launch")
        // They turn Face ID away and stay on the locked screen.
        fixture.authenticator.result = .cancelled
        await fixture.model.unlock()
        announce("Their answer after a cancel")

        fixture.authenticator.result = .success
        await fixture.model.unlock()
        #expect(spoken.isEmpty)
        announce("Their next answer")
        #expect(spoken == ["Their next answer"])

        // The app switcher's cover comes before the lock itself.
        fixture.model.sceneWillResignActive()
        announce("Their answer in the switcher")
        #expect(spoken == ["Their next answer"])
    }

    @Test func graceDependsOnlyOnTimeAwayAndTheChosenSetting() {
        #expect(AppLockPolicy.locksAfterBackground(timeout: .immediately, elapsed: .zero))
        #expect(!AppLockPolicy.locksAfterBackground(timeout: .afterOneMinute, elapsed: .seconds(59)))
        #expect(AppLockPolicy.locksAfterBackground(timeout: .afterOneMinute, elapsed: .seconds(60)))
        #expect(!AppLockPolicy.locksAfterBackground(timeout: .afterFifteenMinutes, elapsed: .seconds(14 * 60)))
        #expect(AppLockPolicy.locksAfterBackground(timeout: .afterFifteenMinutes, elapsed: .seconds(15 * 60)))
    }
}
