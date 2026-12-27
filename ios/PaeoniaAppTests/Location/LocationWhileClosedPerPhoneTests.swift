import CoreLocation
import Foundation
import Testing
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
    private let defaults: UserDefaults
    private var answered = 0

    init(serverSaysOn: Bool) {
        self.serverSaysOn = serverSaysOn
        let suite = UUID().uuidString
        defaults = UserDefaults(suiteName: suite) ?? .standard
        relaunch()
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

    func open(_ identity: LocationIdentity, sharing: Bool? = true) {
        controller.update(identity: identity, sharingEnabled: sharing, isAppActive: true)
    }

    /// Lets every report and its follow-up finish.
    func settle() async {
        for _ in 0 ..< 50 { await Task.yield() }
    }
}
