import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

/// "Robin also sees when you're here" shows once per phone, ever.
@MainActor
final class PartnerSeesYouLineTests {
    private let both = PartnerPresenceReading(showsPresence: true, partnerShowsPresence: true, partner: nil)
    private let suite = UUID().uuidString
    private let defaults: UserDefaults
    private let mark: PartnerSeesYouMark
    private var runs: [Task<Void, Never>] = []

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        mark = .stored(in: defaults)
    }

    isolated deinit {
        runs.forEach { $0.cancel() }
        defaults.removePersistentDomain(forName: suite)
    }

    /// The app as it opens for a couple, with the line that follows the visits to Us.
    private func open() -> (harness: PresenceHarness, line: PartnerSeesYouLine) {
        let harness = PresenceHarness(partnerSeesYouMark: .stored(in: defaults))
        runs.append(harness.start())
        return (harness, PartnerSeesYouLine(presence: harness.model, pause: .milliseconds(10)))
    }

    private func expectNothing(from harness: PresenceHarness) async throws {
        try await Task.sleep(for: .milliseconds(80))
        #expect(harness.model.mode.shownNotice != .partnerSeesYou)
    }

    @Test func itIsUsedUpAsItShowsAndNothingBringsItBack() async throws {
        let (harness, line) = open()
        harness.readings.yield(both)
        line.follow(.clear) { false }
        try await harness.until { harness.model.mode.shownNotice == .partnerSeesYou }
        #expect(mark.isSet())

        // A sheet takes it away long before its time is over.
        harness.model.makeRoom(at: .trailing)
        harness.model.makeRoom(at: nil)
        #expect(harness.model.mode.shownNotice == nil)
        line.follow(.away) { false }
        line.follow(.clear) { false }
        try await expectNothing(from: harness)

        // A sign-out, then another account with another partner on the same phone.
        UserDefaultsPairingCelebrationStore(defaults: defaults).clearAll()
        let next = open()
        next.harness.readings.yield(both)
        try await next.harness.until { next.harness.model.partnerSeesThisPerson }
        next.line.follow(.clear) { false }
        try await expectNothing(from: next.harness)
    }

    @Test func aCallOrLeavingTheAppTakesItAwayForGood() async throws {
        for takeAway in [
            { (model: PartnerPresenceModel) in model.callCover = .small; model.callCover = .none },
            { (model: PartnerPresenceModel) in model.isHere = false; model.isHere = true }
        ] {
            defaults.removePersistentDomain(forName: suite)
            let (harness, line) = open()
            harness.readings.yield(both)
            line.follow(.clear) { false }
            try await harness.until { harness.model.mode.shownNotice == .partnerSeesYou }
            takeAway(harness.model)
            #expect(harness.model.mode.shownNotice == nil)
        }
    }

    @Test func whateverIsInTheWayLeavesItForALaterVisit() async throws {
        let (harness, line) = open()
        harness.readings.yield(both)
        try await harness.until { harness.model.partnerSeesThisPerson }

        // The pairing celebration ends and Us comes in under it.
        line.follow(.covered) { false }
        line.follow(.arriving) { false }
        line.follow(.clear) { false }
        try await expectNothing(from: harness)
        line.follow(.away) { false }
        line.follow(.clear) { true }
        try await expectNothing(from: harness)

        let message = PresenceNotice.message(PresenceMessageNotice(messageID: UUID(), chat: .couple, preview: "Hi"))
        let inTheWay: [(put: (PartnerPresenceModel) -> Void, clear: (PartnerPresenceModel) -> Void)] = [
            ({ $0.callCover = .small }, { $0.callCover = .none }),
            ({ $0.callCover = .fullScreen }, { $0.callCover = .none }),
            ({ $0.receive(message) }, { $0.clearNotice() }),
            ({ $0.expandStatusCard() }, { $0.collapse() }),
            ({ $0.tuck(.trailing) }, { $0.untuck() })
        ]
        for thing in inTheWay {
            thing.put(harness.model)
            line.follow(.away) { false }
            line.follow(.clear) { false }
            try await expectNothing(from: harness)
            thing.clear(harness.model)
            try await expectNothing(from: harness)
        }
        #expect(!mark.isSet())

        line.follow(.away) { false }
        line.follow(.clear) { false }
        try await harness.until { harness.model.mode.shownNotice == .partnerSeesYou }
    }

    @Test func itShowsOnlyWhileThePartnerSeesThisPerson() async throws {
        let (harness, line) = open()
        line.follow(.clear) { false }
        try await expectNothing(from: harness)
        for (own, partners) in [(false, true), (true, false), (false, false)] {
            harness.readings.yield(
                PartnerPresenceReading(showsPresence: own, partnerShowsPresence: partners, partner: nil))
            try await harness.until { harness.model.partner == .hidden && harness.model.showsPresence == own }
            try await expectNothing(from: harness)
        }
        #expect(!mark.isSet())

        harness.readings.yield(both)
        try await harness.until { harness.model.mode.shownNotice == .partnerSeesYou }
        #expect(mark.isSet())
    }
}
