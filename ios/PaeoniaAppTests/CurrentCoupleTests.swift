// The purges below also clear the app's own shared caches, as after leaving. Only a simulator's
// throwaway test host may hold them, never a phone with a real person's app data.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

/// Deleting a former couple's content must never reach the couple this person is in now, however the
/// next checks go and however the app gets closed.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil))
struct CurrentCoupleTests {
    /// What happens after the person has made things in their couple.
    enum Later: CaseIterable {
        case failedChecks, offlineLaunches, slowAnswer, launch, theFeedSavesIt, aStartDate
    }

    @Test(arguments: FormerCoupleTests.Heard.allCases, Later.allCases)
    func theNextCoupleKeepsWhatIsMadeInIt(heard: FormerCoupleTests.Heard, later: Later) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        let model = try await phone.hears(of: next, heard)
        let things = try await phone.makeThings(for: next)

        let last = try await phone.goes(through: later, from: model, keeping: things)
        #expect(try await phone.kinds(of: old).isEmpty)
        await phone.close(last)
    }

    /// Their drafts are from before the app noted whose content it holds.
    @Test(arguments: Later.allCases, [true, false])
    func someoneWithOneCoupleKeepsWhatAnEarlierBuildSaved(later: Later, keysOpened: Bool) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let things = try await phone.heldByACouple()
        try await phone.isUpdated(afterOpening: keysOpened ? [phone.couple] : [])

        let model = phone.launch(opensSaved: true)
        await model.start()
        let last = try await phone.goes(through: later, from: model, keeping: things)
        await phone.close(last)
    }

    /// The feed had saved the next couple when the former one was deleted. The phone then opens without
    /// a connection as often as it likes, also when the app was killed before it noted the change.
    @Test(arguments: [FormerCoupleTests.Heard.fromTheFeed, .savedBeforeTheAppWasKilled], [true, false])
    func theNextCoupleOpensWithoutAConnection(heard: FormerCoupleTests.Heard, isKilled: Bool) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        let next = UUID()
        var model = try await phone.hears(of: next, heard)
        if isKilled {
            await phone.close(model)
            (phone.owners.heldCoupleID, phone.owners.unsavedCoupleID) = (phone.couple, next)
            model = phone.launch(opensSaved: true)
            await model.start()
        }
        let things = try await phone.makeThings(for: next)
        for _ in 1...2 {
            await phone.close(model)
            model = phone.launch(opensSaved: true)
            await model.start()
            #expect(model.state == .paired)
            #expect(model.keyedCoupleID == next)
            #expect(try await phone.kinds(of: things).isSuperset(of: Belongings.Kind.kept))
        }
        await phone.close(model)
    }

    /// The feed runs again as soon as the purge is done, and can be first to save.
    @Test func whatTheFeedSavesDuringThePurgeIsNewer() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        let next = UUID()
        await phone.server.goOffline()
        try await phone.save(phone.pairedWith(next))
        let purger = OvertakenPurger(real: phone.fixture.purger) { try? await phone.save(phone.unpaid(next)) }
        let model = phone.launch(opensSaved: true, purger: purger)
        await model.start()
        let saved = try #require(try await phone.saved.load(ownerUserID: phone.owner))
        #expect(saved.relationshipState?.coupleID == next)
        #expect(saved.coupleEntitlement == nil)
        await phone.close(model)
    }

    /// The two of them ended it and brought it back, which keeps the couple's id.
    @Test(arguments: [true, false])
    func aRestoredCoupleKeepsEverything(phoneSawTheEnd: Bool) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        var things = try await phone.heldByACouple()
        if phoneSawTheEnd {
            await phone.server.answer(phone.ended(.partnerLeft))
            let ended = phone.launch(opensSaved: true)
            await ended.start()
            #expect(try await phone.kinds(of: things).isEmpty)
            await phone.close(ended)
        }

        await phone.server.answer(phone.paired)
        let model = phone.launch(opensSaved: true)
        await model.start()
        #expect(model.state == .paired)
        if phoneSawTheEnd { things = try await phone.makeThings(for: phone.couple) }
        let last = try await phone.goes(through: .offlineLaunches, from: model, keeping: things)
        await phone.close(last)
    }

    /// The server's answer to a session restore can be on its way since before the former couple ended.
    /// What told the phone of the next couple may have been asked before that or after.
    @Test(arguments: [true, false])
    func anOldAnswerThatNamesTheFormerCoupleDeletesNothing(otherWasAskedFirst: Bool) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        await phone.server.answer(phone.paired)
        let model = phone.launch(opensSaved: true)
        await model.start()
        #expect(model.keyedCoupleID == phone.couple)

        let next = UUID()
        await phone.server.answer(phone.pairedWith(next))
        await phone.server.holdAnswers(true)
        var other: Task<Void, Never>?
        if otherWasAskedFirst {
            other = Task { await model.refreshAfterPairingChange() }
            #expect(await waitUntil { @MainActor in model.route.isResolvingAccess })
        }
        let restore = await phone.restores(in: model, answering: phone.paired)
        await phone.server.holdAnswers(false)
        if let other { await other.value } else { await model.refreshAfterPairingChange() }
        #expect(model.keyedCoupleID == next)
        let things = try await phone.makeThings(for: next)

        await phone.auth.releaseRestore()
        await restore.value
        #expect(model.keyedCoupleID == next)
        #expect(try await phone.kinds(of: things).isSuperset(of: Belongings.Kind.kept))
        await phone.close(model)
    }

    /// The person waits for the next partner with this phone in their hand, and writes meanwhile.
    @Test func whatWasMadeWhileWaitingForTheNextCoupleStays() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        await phone.server.answer(phone.ended(.partnerLeft))
        let model = phone.launch(opensSaved: true)
        await model.start()
        #expect(try await phone.kinds(of: old).isEmpty)

        let question = UUID()
        try phone.writeWaitingLetter()
        phone.firstDayAnswers.setText("the first thing", for: question, userID: phone.owner)
        try await FirstDayStartedOnQueue(pendingOperationStore: phone.queue).save(
            try PairingStartDate(rawValue: "2026-12-01"), ownerUserID: phone.owner
        )
        func isAllThere() async throws -> Bool {
            let dates = try await phone.queue.inFlightOperations(ownerUserID: phone.owner, kind: .setFirstDayStartedOn)
            let letter = try phone.letters.letter(ownerUserID: phone.owner)
            return dates.count == 1 && phone.firstDayAnswers.texts(for: phone.owner)[question] != nil
                && letter?.unfinished.text == "the lighthouse"
        }
        #expect(try await isAllThere())

        let next = UUID()
        await phone.server.answer(phone.pairedWith(next))
        await model.refreshAfterPairingChange()
        phone.followLetter(in: model)
        #expect(model.keyedCoupleID == next)
        #expect(try await isAllThere())

        let things = try await phone.makeThings(for: next)
        let last = try await phone.goes(through: .offlineLaunches, from: model, keeping: things)
        phone.followLetter(in: last)
        #expect(try await isAllThere())
        await phone.close(last)
    }

    /// A letter that waits, or that was kept back from the former partner, is for whoever comes next.
    @Test(arguments: FormerCoupleTests.Heard.allCases)
    func aLetterForTheNextPartnerOutlivesTheFormerCouple(heard: FormerCoupleTests.Heard) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        try phone.writeWaitingLetter(stage: .kept(from: phone.couple, on: .now))

        let next = UUID()
        let model = try await phone.hears(of: next, heard)
        phone.followLetter(in: model)
        let letter = try #require(try phone.letters.letter(ownerUserID: phone.owner))
        #expect(letter.unfinished.text == "the lighthouse")
        #expect(letter.stage == .offered(couple: next))
        await phone.close(model)

        await phone.server.goOffline()
        let offline = phone.launch(opensSaved: true)
        await offline.start()
        phone.followLetter(in: offline)
        #expect(try phone.letters.letter(ownerUserID: phone.owner) == letter)
        await phone.close(offline)
    }
}

/// An update from a build that kept no note of whose content the phone holds.
extension CurrentCoupleTests {
    @Test(arguments: FormerCoupleTests.Heard.allCases)
    func afterAnUpdateTheOnlyCoupleThatOpenedHereIsKnown(heard: FormerCoupleTests.Heard) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        try await phone.isUpdated(afterOpening: [phone.couple])

        // The feed saved the next couple before the update, and what is left can be anyone's.
        let isKnown = heard != .savedBeforeTheAppWasKilled
        let model = try await phone.hears(of: UUID(), heard, watching: isKnown ? old : nil)
        #expect(try await phone.kinds(of: old).isEmpty == isKnown)
        await phone.close(model)
    }

    /// The earlier build had opened the next couple without saving it, so the drafts can be of either.
    @Test(arguments: Later.allCases)
    func afterAnUpdateNothingIsDeletedWhenNobodyCanTellWhoseItIs(later: Later) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        let next = UUID()
        let things = try await phone.makeThings(for: next)
        try await phone.isUpdated(afterOpening: [phone.couple, next])
        await phone.server.goOffline()
        let offline = phone.launch(opensSaved: true)
        await offline.start()
        await phone.close(offline)

        // Without a connection the phone hides what it has cached. The chat draws a message that waits
        // to be sent from the queue, so that copy is no loss.
        let kept = Belongings.Kind.kept.subtracting(later == .offlineLaunches ? [.chatBubble] : [])
        let model = try await phone.hears(of: next, .atLaunch)
        let last = try await phone.goes(through: later, from: model, keeping: things, kinds: kept)
        await phone.close(last)

        // Another couple later settles it. By then both are over.
        let third = try await phone.hears(of: UUID(), .atLaunch, watching: things)
        #expect(try await phone.kinds(of: things).isEmpty)
        await phone.close(third)
    }

    /// What an earlier build, which keeps no notes, did while it was back on the phone for a while.
    enum Meanwhile: CaseIterable {
        /// It deleted the former couple's content when they ended, and opened the next couple.
        case deletedAndOpened
        /// It never heard of that end, so what it left can be of either.
        case openedOnly
        /// The next couple's subscription lapsed after that, which takes their receipts too.
        case deletedOpenedAndLapsed
    }

    /// This build's note still names the former couple when it comes back.
    @Test(arguments: Meanwhile.allCases, [true, false])
    func anOldNoteDeletesNothingOfTheCoupleThatOpenedSince(meanwhile: Meanwhile, opensOffline: Bool) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        if meanwhile != .openedOnly {
            await phone.fixture.purger.purge(
                ownerUserID: phone.owner, scope: .relationshipContentPurged(clearAccessSnapshot: true)
            )
        }
        try await phone.save(phone.pairedWith(next))
        let things = try await phone.makeThings(for: next)
        let hasLapsed = meanwhile == .deletedOpenedAndLapsed
        if hasLapsed {
            try await phone.save(phone.unpaid(next))
            await phone.fixture.purger.purge(ownerUserID: phone.owner, scope: .relationshipAccessHidden)
        }
        let (left, leftOfTheOld) = (try await phone.kinds(of: things), try await phone.kinds(of: old))
        #expect(left.isSuperset(of: Belongings.Kind.kept.subtracting(hasLapsed ? [.chatBubble] : [])))
        #expect(phone.owners.heldCoupleID == phone.couple)

        let answer = hasLapsed ? phone.unpaid(next) : phone.pairedWith(next)
        if opensOffline { await phone.server.goOffline() } else { await phone.server.answer(answer) }
        let model = phone.launch(opensSaved: true)
        await model.start()
        #expect(model.keyedCoupleID == next)
        #expect(try await phone.kinds(of: things) == left)
        #expect(try await phone.kinds(of: old) == leftOfTheOld)

        await phone.server.answer(phone.pairedWith(next))
        await model.refreshAfterPairingChange()
        #expect(model.state == .paired)
        #expect(try await phone.kinds(of: things) == left)
        #expect(phone.owners.heldCoupleID == next)
        await phone.close(model)

        let third = try await phone.hears(of: UUID(), .atLaunch, watching: things)
        #expect(try await phone.kinds(of: things).isEmpty)
        #expect(try await phone.kinds(of: old).isEmpty)
        await phone.close(third)
    }
}

extension CurrentCoupleTests {
    /// This build deleted the former couple's content. An earlier one then saw the two of them come back.
    @Test func anOldNoteDeletesNothingOfAFormerCoupleThatCameBack() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        await phone.close(try await phone.hears(of: UUID(), .atLaunch))
        #expect(phone.owners.heldCoupleID != phone.couple)

        try await phone.save(phone.paired)
        let things = try await phone.makeThings(for: phone.couple)
        await phone.server.answer(phone.paired)
        let model = phone.launch(opensSaved: true)
        await model.start()
        #expect(model.keyedCoupleID == phone.couple)
        #expect(try await phone.kinds(of: things).isSuperset(of: Belongings.Kind.kept))
        await phone.close(model)
    }
}

/// The app's purge, with something that happens right after it.
private struct OvertakenPurger: LocalPrivacyPurging {
    let real: LocalPrivacyPurgeService
    let afterwards: @Sendable () async -> Void

    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) async -> LocalPrivacyPurgeResult {
        let result = await real.purge(ownerUserID: ownerUserID, scope: scope)
        await afterwards()
        return result
    }

    func retryPendingPurges() async -> LocalPrivacyPurgeRetryResult { await real.retryPendingPurges() }
}

extension PairingPhone {
    /// Goes through `later` in the couple of `things`, and checks after each step that all of them are
    /// there and that nobody else's couple shows. Returns the app that runs in the end.
    func goes(
        through later: CurrentCoupleTests.Later, from first: RootViewModel, keeping things: Belongings,
        kinds: Set<Belongings.Kind> = Belongings.Kind.kept
    ) async throws -> RootViewModel {
        var model = first
        let current = pairedWith(things.couple)
        switch later {
        case .failedChecks:
            await server.goOffline()
            for _ in 1...2 {
                await model.refreshAfterPairingChange()
                #expect(model.keyedCoupleID == things.couple)
                try await expectKept(kinds, of: things, in: model)
            }
        case .offlineLaunches, .slowAnswer, .launch:
            model = try await opensAgain(later, after: first, keeping: things, kinds: kinds)
        case .theFeedSavesIt:
            try await feedSaves(current)
            #expect(await waitUntil { @MainActor in self.owners.unsavedCoupleID == nil })
            try await expectKept(kinds, of: things, in: model)
            await server.goOffline()
            await model.refreshAfterPairingChange()
        case .aStartDate:
            let dates = RelationshipStartedOnDataService(accessSnapshotStore: saved, pendingOperationStore: queue)
            try await dates.setStartedOn(
                try PairingStartDate(rawValue: "2026-12-01"), ownerUserID: owner, operation: operation()
            )
            try await Task.sleep(for: .milliseconds(150))
            #expect(model.keyedCoupleID == things.couple)
        }
        try await expectKept(kinds, of: things, in: model)

        await server.answer(current)
        await model.refreshAfterPairingChange()
        #expect(model.state == .paired)
        #expect(model.keyedCoupleID == things.couple)
        try await expectKept(kinds, of: things, in: model)
        return model
    }

    private func opensAgain(
        _ later: CurrentCoupleTests.Later, after first: RootViewModel, keeping things: Belongings,
        kinds: Set<Belongings.Kind>
    ) async throws -> RootViewModel {
        await close(first)
        await server.answer(pairedWith(things.couple))
        if later == .offlineLaunches {
            await server.goOffline()
            let once = launch(opensSaved: true)
            await once.start()
            try await expectKept(kinds, of: things, in: once)
            await close(once)
        }
        await server.holdAnswers(later == .slowAnswer)
        let model = launch(opensSaved: true)
        let start = Task { await model.start() }
        if later == .slowAnswer {
            try await Task.sleep(for: .milliseconds(150))
            try await expectKept(kinds, of: things, in: model)
            await server.holdAnswers(false)
        }
        await start.value
        return model
    }

    private func expectKept(
        _ kinds: Set<Belongings.Kind>, of things: Belongings, in model: RootViewModel
    ) async throws {
        let missing = kinds.subtracting(try await self.kinds(of: things))
        #expect(missing.isEmpty, "gone: \(missing)")
        #expect(model.keyedCoupleID == nil || model.keyedCoupleID == things.couple)
    }

    var firstDayAnswers: UserDefaultsFirstDayAnswerDraftStore { .shared }

    func writeWaitingLetter(stage: WaitingLetter.Stage = .waiting) throws {
        var letter = WaitingLetter(startedAt: .now)
        letter.unfinished.text = "the lighthouse"
        letter.stage = stage
        try letters.update(ownerUserID: owner) { $0 = letter }
    }
}
#endif
