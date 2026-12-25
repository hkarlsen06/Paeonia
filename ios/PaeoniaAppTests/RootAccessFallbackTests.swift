// The purge below also clears the app's own shared caches, as after leaving. Only a simulator's
// throwaway test host may hold them, never a phone with a real person's app data.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

/// The partner joined a moment ago. The app asked the server itself and opened the couple, but the
/// live feed has not saved that yet, so what this phone saved is from before the pairing. Whatever
/// the phone does with that older state, only the server may end the couple.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil))
struct RootAccessFallbackTests {
    /// What the feed had saved on this phone when the partner joined.
    enum Before: CaseIterable {
        case neverPaired
        case endedWithSomeoneElse
        /// The two of them ended it and brought it back, which keeps the couple's id.
        case endedWithTheSamePartner
    }

    @Test(arguments: Before.allCases)
    func aFailedCheckRightAfterPairingDeletesNothing(before: Before) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let model = try await phone.joined(after: before)
        let words = try await phone.writeSomething()

        await phone.server.goOffline()
        for _ in 1...2 {
            await model.refreshAfterPairingChange()
            phone.followLetter(in: model)
            #expect(model.state == .paired)
            #expect(try await phone.has(words))
        }

        await phone.server.answer(phone.paired)
        await model.refreshAfterPairingChange()
        phone.followLetter(in: model)
        #expect(model.state == .paired)
        #expect(try await phone.has(words))
        await phone.close(model)
    }

    @Test(arguments: Before.allCases)
    func openingTheAppWithoutAConnectionRightAfterPairingDeletesNothing(before: Before) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let first = try await phone.joined(after: before)
        let words = try await phone.writeSomething()
        await phone.close(first)

        await phone.server.goOffline()
        let model = phone.launch()
        await model.start()
        phone.followLetter(in: model)
        #expect(model.state != .paired)
        #expect(try await phone.has(words))

        await phone.server.answer(phone.paired)
        await model.refreshAfterPairingChange()
        phone.followLetter(in: model)
        #expect(model.state == .paired)
        #expect(try await phone.has(words))
        await phone.close(model)
    }

    /// The server's answer to a session restore can be on its way since before the partner joined.
    @Test(arguments: Before.allCases, [true, false])
    func anAnswerFromBeforeThePairingDeletesNothing(before: Before, asksAgainOffline: Bool) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        var restore: Task<Void, Never>?
        let model = try await phone.joined(after: before) {
            restore = await phone.restores(in: $0, answering: phone.ended(.forgotten))
        }
        let words = try await phone.writeSomething()

        if asksAgainOffline { await phone.server.goOffline() }
        await phone.auth.releaseRestore()
        await restore?.value
        phone.followLetter(in: model)
        #expect(model.state == .paired)
        #expect(try await phone.has(words))
        await phone.close(model)
    }

    /// Changing the day they got together writes into the saved state, which is still the old one.
    @Test(arguments: Before.allCases)
    func aStartDateSetRightAfterPairingDeletesNothing(before: Before) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let model = try await phone.joined(after: before)
        let words = try await phone.writeSomething()

        let dates = RelationshipStartedOnDataService(
            accessSnapshotStore: phone.saved, pendingOperationStore: phone.queue
        )
        try await dates.setStartedOn(
            try PairingStartDate(rawValue: "2026-12-01"), ownerUserID: phone.owner, operation: phone.operation()
        )
        try await Task.sleep(for: .milliseconds(300))
        phone.followLetter(in: model)

        #expect(model.state == .paired)
        #expect(try await phone.has(words))
        await phone.close(model)
    }
}

/// How the couple really ends before the feed has saved that it began.
extension RootAccessFallbackTests {
    enum End: CaseIterable {
        /// This person left, blocked or reported their partner.
        case left
        /// The partner left, blocked, reported, or deleted their account.
        case partnerLeft
        case banned
        /// The phone was away until the server had forgotten the couple.
        case forgotten
    }

    enum Heard: CaseIterable {
        case fromTheServer, afterAFailedCheck, afterAnOfflineLaunch, afterAnOfflineLaunchAndANewOne, fromTheFeed
    }

    @Test(arguments: End.allCases, Heard.allCases)
    func aCoupleThatReallyEndedIsStillPurged(end: End, heard: Heard) async throws {
        for before in Before.allCases {
            let phone = try PairingPhone()
            defer { phone.cleanUp() }
            var model = try await phone.joined(after: before)
            let words = try await phone.writeSomething()
            let ended = phone.ended(end)
            // The feed writes only what differs from what the phone saved.
            if heard == .fromTheFeed, end == .forgotten, before == .neverPaired { continue }

            switch heard {
            case .fromTheServer: break
            case .fromTheFeed:
                try await phone.feedSaves(ended)
                #expect(await waitUntil { @MainActor in model.state != .paired })
            case .afterAFailedCheck:
                await phone.server.goOffline()
                await model.refreshAfterPairingChange()
            case .afterAnOfflineLaunch, .afterAnOfflineLaunchAndANewOne:
                await phone.close(model)
                await phone.server.goOffline()
                model = phone.launch()
                await model.start()
            }
            if heard != .fromTheFeed {
                await phone.server.answer(ended)
                if heard == .afterAnOfflineLaunchAndANewOne {
                    await phone.close(model)
                    model = phone.launch()
                    await model.start()
                } else {
                    await model.refreshAfterPairingChange()
                }
            }

            #expect(model.state != .paired, "\(before)")
            #expect(try await !phone.hasAny(words), "\(before)")
            await phone.close(model)
        }
    }

    /// The feed saved the end, and the app was closed before its purge. The phone has no
    /// connection when it opens again, and what it saved is the newest it ever heard.
    @Test func anEndSavedBeforeTheAppClosedIsPurgedWithoutAConnection() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let first = try await phone.joined(after: .neverPaired)
        try await phone.feedSaves(phone.paired)
        #expect(await waitUntil { @MainActor in phone.owners.unsavedCoupleID == nil })
        let words = try await phone.writeSomething()
        await phone.close(first)
        try await phone.save(phone.ended(.partnerLeft))

        await phone.server.goOffline()
        let model = phone.launch()
        await model.start()
        #expect(model.state == .relationshipEndedNotice)
        #expect(try await !phone.hasAny(words))
        await phone.close(model)
    }

    enum Departure: CaseIterable {
        case signOut, deleteAccount, switchAccount
    }

    @Test(arguments: Departure.allCases)
    func whoeverLeavesThePhoneRightAfterPairingLeavesNothing(departure: Departure) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let model = try await phone.joined(after: .endedWithSomeoneElse)
        let words = try await phone.writeSomething()
        await phone.server.goOffline()
        await model.refreshAfterPairingChange()

        switch departure {
        case .signOut: await model.signOut()
        case .deleteAccount: await model.deleteAccount(appleAuthorizationCode: nil)
        case .switchAccount:
            await model.apply(.limitedAuthenticated(.test(id: UUID().uuidString, profileStatus: .complete)))
        }
        #expect(try await !phone.hasAny(words))
        #expect(try phone.letters.letter(ownerUserID: phone.owner) == nil)
        #expect(phone.owners.unsavedCoupleID == nil)
        #expect(phone.owners.heldCoupleID == nil)
        await phone.close(model)
    }
}
#endif
