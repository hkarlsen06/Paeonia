import CoreLocation
import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// "While Paeonia is closed" is a choice for one phone. The server keeps one answer for all of them.
@MainActor
struct LocationWhileClosedPerPhoneTests {
    private let account = LocationIdentity(currentUserID: UUID(), coupleID: UUID())

    @Test func aNewPhoneStaysOffWhenAnotherPhoneIsOn() async {
        let phone = Phone(serverSaysOn: true)
        phone.open(account)
        await phone.settle()

        #expect(!phone.controller.prefersUpdatesWhileClosed)
        // It says nothing, so the other phone's answer stays as it is.
        #expect(phone.sent == [nil])
    }

    @Test func theSwitchCountsOnThePhoneWhereItWasTurnedOn() async {
        let phone = Phone(serverSaysOn: false)
        phone.open(account)
        phone.controller.setUpdatesWhileClosed(true)
        await phone.settle()
        phone.relaunch()
        phone.open(account)
        await phone.settle()
        #expect(phone.controller.prefersUpdatesWhileClosed)

        phone.controller.setUpdatesWhileClosed(false)
        await phone.settle()
        #expect(phone.sent.last == false)
        // Once the server knows, the phone leaves the shared answer alone again.
        phone.relaunch()
        phone.open(account)
        await phone.settle()
        #expect(phone.sent.last == .some(nil))
    }

    @Test func aBackupOnANewPhoneAndANewSignInStartOff() async {
        let phone = Phone(serverSaysOn: true)
        phone.open(account)
        phone.controller.setUpdatesWhileClosed(true)
        await phone.settle()

        phone.relaunch(on: "another phone")
        #expect(!phone.controller.prefersUpdatesWhileClosed)

        phone.controller.setUpdatesWhileClosed(true)
        phone.controller.resetUpdatesWhileClosed()
        phone.open(account)
        await phone.settle()
        #expect(!phone.controller.prefersUpdatesWhileClosed)
    }

    @Test func aLapsedSubscriptionOnlyPausesTheChoice() async {
        let phone = Phone(serverSaysOn: true)
        phone.open(account)
        phone.controller.setUpdatesWhileClosed(true)
        await phone.settle()

        phone.controller.suspendUpdatesWhileClosed()
        let sent = phone.sent.count
        phone.relaunch()
        phone.open(account, sharing: nil)
        await phone.settle()
        #expect(phone.sent.count == sent)

        phone.open(account)
        await phone.settle()
        #expect(phone.controller.prefersUpdatesWhileClosed)
        #expect(phone.sent.last == true)
    }

    @Test func turningSharingOffOnAnotherPhoneEndsTheChoiceHere() async {
        let phone = Phone(serverSaysOn: true)
        phone.open(account)
        phone.controller.setUpdatesWhileClosed(true)
        await phone.settle()

        // Sharing went off and on again while this phone was closed.
        phone.sharingSince = "2026-12-27T20:00:00.000Z"
        phone.relaunch()
        phone.open(account)
        await phone.settle()
        #expect(!phone.controller.prefersUpdatesWhileClosed)
    }

    /// A call or a move can start the app before the first unlock after a restart.
    @Test(arguments: [true, false])
    func aStartBeforeTheFirstUnlockWaitsAndThenFollowsTheChoice(isOn: Bool) async {
        let phone = Phone(serverSaysOn: false)
        phone.open(account)
        phone.controller.setUpdatesWhileClosed(isOn)

        await phone.restart()
        await phone.settle()
        // Nothing that could share a position, or stop iOS from watching, exists yet.
        #expect(phone.controller == nil)

        await phone.unlock()
        #expect(phone.controller?.prefersUpdatesWhileClosed == isOn)
    }

    /// The unlock comes before the app has begun to listen for it.
    @Test func anUnlockRightAfterTheStartIsNotMissed() async {
        let phone = Phone(serverSaysOn: false)
        phone.open(account)
        phone.controller.setUpdatesWhileClosed(true)
        await phone.restart()
        await phone.unlock()
        #expect(phone.controller?.prefersUpdatesWhileClosed == true)
    }

    @Test func aPauseAfterTheFirstUnlockKeepsTheChoiceForLater() async {
        let phone = Phone(serverSaysOn: false)
        phone.open(account)
        phone.controller.setUpdatesWhileClosed(true)
        await phone.restart()
        await phone.unlock()
        phone.open(account, isPaused: true)
        await phone.settle()

        // `BackgroundLocationUploaderTests` holds that a pause sends nothing.
        #expect(phone.controller.prefersUpdatesWhileClosed)
        #expect(phone.sent.last == true)
    }

    /// The person can open the app and turn it off before iOS says that the phone is unlocked.
    @Test(arguments: [true, false])
    func aNoBeforeTheUnlockIsHeardWins(turnsAllSharingOff: Bool) async {
        let phone = Phone(serverSaysOn: false)
        phone.open(account)
        phone.controller.setUpdatesWhileClosed(true)
        await phone.restart()

        phone.isLocked = false
        phone.open(account, sharing: !turnsAllSharingOff)
        if !turnsAllSharingOff { phone.controller.setUpdatesWhileClosed(false) }
        await phone.unlock()
        #expect(!phone.controller.prefersUpdatesWhileClosed)

        phone.relaunch()
        #expect(!phone.controller.prefersUpdatesWhileClosed)
    }

    /// 1.1 and earlier wrote down the choice but not the phone.
    @Test func afterTheUpdateAlwaysDecides() {
        func keeps(_ chosenOn: String?, _ authorization: CLAuthorizationStatus) -> Bool {
            LocationUpdateController.isChoice(madeOn: chosenOn, validOn: "this", authorization: authorization)
        }
        #expect(keeps(nil, .authorizedAlways))
        #expect(!keeps(nil, .authorizedWhenInUse))
        #expect(!keeps(nil, .notDetermined))
        // The settings screen says how to allow Always, so the switch stays on meanwhile.
        #expect(keeps("this", .authorizedWhenInUse))
        #expect(!keeps("other", .authorizedAlways))
    }
}

@MainActor
private final class Phone {
    private(set) var controller: LocationUpdateController!
    private(set) var sent: [Bool?] = []
    var sharingSince = "2026-12-01T20:00:00.000Z"
    private var serverSaysOn: Bool
    private let defaults: LockableDefaults
    private let center = NotificationCenter()
    private var answered = 0

    init(serverSaysOn: Bool) {
        self.serverSaysOn = serverSaysOn
        defaults = LockableDefaults(suiteName: UUID().uuidString) ?? LockableDefaults()
        relaunch()
    }

    var isLocked: Bool {
        get { defaults.isLocked }
        set { defaults.isLocked = newValue }
    }

    /// The phone starts again and iOS starts the app before anyone has unlocked it.
    func restart() async {
        // The controller lives as long as the app, so a report under way ends before it goes.
        await settle()
        isLocked = true
        controller = nil
        LocationUpdateController.resumeOnceReadable({ [unowned self] in !isLocked }, in: center) { [unowned self] in
            makeIfNeeded()
            controller.resumeAfterLaunch()
        }
    }

    func unlock() async {
        isLocked = false
        center.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        await settle()
    }

    /// Like `LocationUpdateController.shared`, which the first use makes.
    private func makeIfNeeded() {
        if controller == nil { relaunch() }
    }

    func relaunch(on deviceID: String = "this phone") {
        let reporter = LocationDeviceStateReporter { [unowned self] state, _ in
            sent.append(state.updatesWhileClosed)
            serverSaysOn = state.updatesWhileClosed ?? serverSaysOn
            return ReportLocationDeviceStateResponse(updatesWhileClosed: serverSaysOn, sharingSince: sharingSince)
        }
        controller = LocationUpdateController(
            defaults: defaults, deviceStateReporter: reporter, deviceID: deviceID
        )
    }

    func open(_ identity: LocationIdentity, sharing: Bool? = true, isPaused: Bool = false) {
        makeIfNeeded()
        controller.update(identity: identity, sharingEnabled: sharing, isSharingPaused: isPaused, isAppActive: true)
    }

    /// Lets every report and its follow-up finish.
    func settle() async {
        for _ in 0 ..< 50 { await Task.yield() }
    }
}

/// Answers like a phone that hasn't been unlocked since it restarted: everything reads as missing.
private final class LockableDefaults: UserDefaults, @unchecked Sendable {
    var isLocked = false

    override func object(forKey key: String) -> Any? { isLocked ? nil : super.object(forKey: key) }
    override func string(forKey key: String) -> String? { isLocked ? nil : super.string(forKey: key) }
    override func bool(forKey key: String) -> Bool { isLocked ? false : super.bool(forKey: key) }
}
