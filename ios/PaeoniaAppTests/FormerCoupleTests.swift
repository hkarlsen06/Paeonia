// The purge below also clears the app's own shared caches, as after leaving. Only a simulator's
// throwaway test host may hold them, never a phone with a real person's app data.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Observation
import SwiftUI
import Testing
@testable import PaeoniaApp

/// The phone was off or offline while this person's couple ended, and they paired with someone else
/// on another phone. What the phone still holds belongs to the former couple, and the first it hears
/// is the name of the next one.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil))
struct FormerCoupleTests {
    /// How the phone hears of the next couple.
    enum Heard: CaseIterable {
        case atLaunch
        /// The app opens on what it saved while the server takes its time.
        case afterASlowAnswer
        /// The app opened without a connection first.
        case afterAFailedCheck
        /// The server can't be asked, and the live feed gets through.
        case fromTheFeed
        /// The feed saved it, and the app was killed before anything else happened.
        case savedBeforeTheAppWasKilled
    }

    @Test(arguments: Heard.allCases)
    func nothingOfTheFormerCoupleIsLeftOrShows(heard: Heard) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        let model = try await phone.hears(of: next, heard, watching: old)

        #expect(model.state == .paired)
        #expect(model.keyedCoupleID == next)
        #expect(try await phone.kinds(of: old).isEmpty)
        await phone.close(model)
    }

    /// The new-memory form and the timeline, as the next couple's screens open them.
    @Test func aHalfWrittenMemoryNeverShowsInTheNextCouple() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        let next = UUID()
        let model = try await phone.hears(of: next, .atLaunch)
        let screen = MemoriesViewModel(
            memoryService: phone.memories, operationProvider: MemoryTestOperationProvider(), mediaImageCache: nil,
            imageProvider: nil, draftStore: LocalMemoryDraftStore.shared
        )
        await screen.configure(currentUserID: phone.owner, coupleID: model.keyedCoupleID)
        #expect(screen.draft.note.isEmpty)
        #expect(screen.timeline.isEmpty)
        await phone.close(model)
    }

    /// The letter form in Mail, as the next couple's screen opens it.
    @Test func aHalfWrittenLetterNeverShowsInTheNextCouple() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        let model = try await phone.hears(of: UUID(), .atLaunch)
        let composer = LetterComposer(
            cache: phone.mail, gateway: nil, operationProvider: MemoryTestOperationProvider()
        )
        await composer.load(ownerUserID: phone.owner)
        #expect(composer.draft == nil)
        await phone.close(model)
    }

    /// The server named a couple that the feed never saved. That one ends too, and the feed is the first
    /// to know of the couple after it. Without the server's word the phone stays where it is.
    @Test func theFeedCanBeAheadOfTheServer() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        let second = UUID()
        let model = try await phone.hears(of: second, .atLaunch)
        let things = try await phone.makeThings(for: second)

        let third = UUID()
        await phone.server.goOffline()
        try await phone.feedSaves(phone.pairedWith(third))
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.keyedCoupleID == second)
        #expect(try await phone.kinds(of: things).isSuperset(of: Belongings.Kind.kept))

        await phone.server.answer(phone.pairedWith(third))
        try await phone.save(phone.pairedWith(third))
        #expect(await waitUntil { @MainActor in model.keyedCoupleID == third })
        #expect(try await phone.kinds(of: things).isEmpty)
        await phone.close(model)
    }

    /// The next partner can call before the app has heard of them. What the person answers from the
    /// notification would be saved for the former couple and deleted with them.
    @Test func aReplyToTheNextPartnersCallIsNotSavedForTheFormerCouple() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        let partner = try #require(phone.paired.relationshipState?.partnerUserID)
        func coupleForAReply(to caller: UUID?) async -> UUID? {
            let notice = CallDeclineReplyNotice.content(callID: UUID(), callerUserID: caller)
            return await NotificationQuickActionHandler.coupleID(
                of: phone.owner, calledBy: NotificationQuickActionPush(userInfo: notice.userInfo).callerUserID,
                in: phone.saved, notes: phone.owners
            )
        }
        #expect(await coupleForAReply(to: partner) == phone.couple)
        #expect(await coupleForAReply(to: UUID()) == nil)
        // An earlier build's notification doesn't say who called.
        #expect(await coupleForAReply(to: nil) == phone.couple)

        // The feed has saved the next couple, and the former one's content is still here.
        try await phone.save(phone.pairedWith(UUID()))
        #expect(await coupleForAReply(to: partner) == nil)
    }

    /// Siri answers from what the phone saved, also before Root has deleted anything.
    @Test func siriWaitsUntilTheFormerCoupleIsGone() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        #expect(await phone.launch(opensSaved: true).siriAccess().couple?.coupleID == phone.couple)
        let next = UUID()
        try await phone.save(phone.pairedWith(next))
        #expect(await phone.launch(opensSaved: true).siriAccess().couple == nil)

        let model = try await phone.hears(of: next, .savedBeforeTheAppWasKilled)
        try await phone.feedSaves(phone.pairedWith(next))
        #expect(await model.siriAccess().couple?.coupleID == next)
        await phone.close(model)
    }

    /// The next partner can call before the app has opened in the new couple. Answering opens the app.
    @Test func onlyTheEndOfACoupleHangsUp() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        let model = try await phone.hears(of: UUID(), .atLaunch)
        #expect(phone.effects.hangUps == 0)

        await phone.server.answer(phone.ended(.forgotten))
        await model.refreshAfterPairingChange()
        #expect(model.state != .paired)
        #expect(phone.effects.hangUps == 1)
        await phone.close(model)
    }

    /// The next couple has no subscription yet, so the phone shows the paywall and nothing of theirs.
    @Test func theFormerCoupleIsGoneBehindThePaywallToo() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        await phone.server.answer(phone.unpaid(next))
        let model = phone.launch(opensSaved: true)
        await model.start()
        #expect(model.keyedCoupleID == next)
        #expect(model.state != .paired)
        #expect(try await phone.kinds(of: old).isEmpty)

        await phone.server.answer(phone.pairedWith(next))
        await model.refreshAfterPairingChange()
        #expect(model.state == .paired)
        let things = try await phone.makeThings(for: next)
        await phone.close(try await phone.goes(through: .offlineLaunches, from: model, keeping: things))
    }
}

/// iOS ends the app somewhere on the way, or something can't be deleted.
extension FormerCoupleTests {
    @Test func theNextCoupleWaitsWhileSomethingCannotBeDeleted() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        await phone.server.answer(phone.pairedWith(next))
        await phone.server.holdAnswers(true)
        let purger = StuckPurger(real: phone.fixture.purger)
        let model = phone.launch(opensSaved: true, purger: purger)
        let start = Task { await model.start() }
        #expect(await waitUntil { @MainActor in model.keyedCoupleID == phone.couple })
        await phone.server.holdAnswers(false)
        await start.value
        #expect(model.keyedCoupleID != next)

        // A failed check now must not go back to the former couple.
        await phone.server.goOffline()
        await model.refreshAfterPairingChange()
        #expect(model.keyedCoupleID == nil)

        await phone.server.answer(phone.pairedWith(next))
        await model.refreshAfterPairingChange()
        #expect(model.keyedCoupleID == nil)
        await purger.recover()
        await model.refreshAfterPairingChange()
        #expect(model.keyedCoupleID == next)
        #expect(try await phone.kinds(of: old).isEmpty)
        await phone.close(model)
    }

    @Test(arguments: StoppingPurger.Stop.allCases, [true, false])
    func theAppIsKilledOnTheWay(stop: StoppingPurger.Stop, opensOffline: Bool) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        await phone.server.answer(phone.pairedWith(next))
        let purger = StoppingPurger(fixture: phone.fixture, stop: stop)
        let killed = phone.launch(opensSaved: true, purger: purger)
        // It never gets further, like an app that is gone.
        Task { await killed.start() }
        #expect(await waitUntil { await purger.hasStopped })
        #expect(killed.keyedCoupleID != next)

        if opensOffline {
            await phone.server.goOffline()
            let offline = phone.launch(opensSaved: true)
            await offline.start()
            // The server had said that this couple is over.
            #expect(offline.keyedCoupleID == nil)
            await phone.close(offline)
        }
        let model = try await phone.hears(of: next, .atLaunch, watching: old)
        #expect(model.keyedCoupleID == next)
        #expect(try await phone.kinds(of: old).isEmpty)
        let things = try await phone.makeThings(for: next)
        await phone.close(try await phone.goes(through: .offlineLaunches, from: model, keeping: things))
    }

    /// The couple ended while the phone could hear it, and the app was killed before all of it was gone.
    @Test(arguments: StoppingPurger.Stop.allCases)
    func theAppIsKilledWhileACoupleEnds(stop: StoppingPurger.Stop) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        await phone.server.answer(phone.ended(.forgotten))
        let purger = StoppingPurger(fixture: phone.fixture, stop: stop)
        let killed = phone.launch(opensSaved: true, purger: purger)
        Task { await killed.start() }
        // Without a next couple nothing has to wait for the purge, so the last stop never comes.
        #expect(await waitUntil { @MainActor in
            let hasStopped = await purger.hasStopped
            return hasStopped || (stop == .beforeTheNextCoupleOpens && killed.route.isAccessSettled)
        })

        let model = phone.launch(opensSaved: true)
        await model.start()
        #expect(model.keyedCoupleID == nil)
        #expect(try await phone.kinds(of: old).isEmpty)
        await phone.close(model)
    }
}

/// The app's purge, with work left that it can't do until `recover`.
actor StuckPurger: LocalPrivacyPurging {
    private let real: LocalPrivacyPurgeService
    private var isStuck = true

    init(real: LocalPrivacyPurgeService) { self.real = real }

    func recover() { isStuck = false }

    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) async -> LocalPrivacyPurgeResult {
        let result = await real.purge(ownerUserID: ownerUserID, scope: scope)
        return isStuck ? .recordsPendingRetry : result
    }

    func retryPendingPurges() async -> LocalPrivacyPurgeRetryResult {
        let result = await real.retryPendingPurges()
        return isStuck ? .recordsPendingRetry : result
    }
}

/// The app's purge, which gets as far as `stop` and then never returns, as when iOS ends the app there.
actor StoppingPurger: LocalPrivacyPurging {
    enum Stop: CaseIterable {
        case beforeAnything, onceItIsListed, onceTheDraftsAreGone, onceAllIsGone, beforeTheNextCoupleOpens
    }

    private(set) var hasStopped = false
    private var hasPurged = false
    private let fixture: LivePurgeFixture
    private let stop: Stop

    init(fixture: LivePurgeFixture, stop: Stop) {
        self.fixture = fixture
        self.stop = stop
    }

    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) async -> LocalPrivacyPurgeResult {
        var result = LocalPrivacyPurgeResult.completed
        switch stop {
        case .beforeAnything: break
        case .onceItIsListed, .onceTheDraftsAreGone:
            _ = await fixture.ledger.enqueue(LocalPrivacyPurgeRequest(ownerUserID: ownerUserID, scope: scope))
            if stop == .onceTheDraftsAreGone { await fixture.contents.purge(ownerUserID: ownerUserID, scope: scope) }
        case .onceAllIsGone, .beforeTheNextCoupleOpens:
            result = await fixture.purger.purge(ownerUserID: ownerUserID, scope: scope)
        }
        hasPurged = true
        if stop != .beforeTheNextCoupleOpens { await never() }
        return result
    }

    func retryPendingPurges() async -> LocalPrivacyPurgeRetryResult {
        if hasPurged { await never() }
        return await fixture.purger.retryPendingPurges()
    }

    private func never() async {
        hasStopped = true
        await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
    }
}

extension PairingPhone {
    /// The phone saved the couple as active, holds things for them, and was closed.
    func heldByACouple() async throws -> Belongings {
        let model = try await joined(after: .neverPaired)
        try await feedSaves(paired)
        #expect(await waitUntil { @MainActor in self.owners.unsavedCoupleID == nil })
        let things = try await makeThings(for: couple)
        #expect(try await kinds(of: things).isSuperset(of: Belongings.Kind.kept))
        await close(model)
        return things
    }

    /// Opens the app, which learns of `next`. Fails when anything in `old` is still there at the
    /// moment `next` is on screen.
    func hears(
        of next: UUID, _ heard: FormerCoupleTests.Heard, watching old: Belongings? = nil
    ) async throws -> RootViewModel {
        let answer = pairedWith(next)
        switch heard {
        case .atLaunch: await server.answer(answer)
        case .afterASlowAnswer:
            await server.answer(answer)
            await server.holdAnswers(true)
        case .afterAFailedCheck, .fromTheFeed: await server.goOffline()
        case .savedBeforeTheAppWasKilled:
            await server.goOffline()
            try await save(answer)
        }
        let model = launch(opensSaved: heard != .atLaunch)
        let watch = watching(old, for: next, in: model)
        defer { watch?.cancel() }
        switch heard {
        case .atLaunch, .savedBeforeTheAppWasKilled: await model.start()
        case .afterASlowAnswer:
            let start = Task { await model.start() }
            #expect(await waitUntil { @MainActor in model.keyedCoupleID == self.couple })
            await server.holdAnswers(false)
            await start.value
        case .afterAFailedCheck:
            await model.start()
            #expect(model.keyedCoupleID == couple)
            await server.answer(answer)
            await model.refreshAfterPairingChange()
        case .fromTheFeed:
            await model.start()
            #expect(model.keyedCoupleID == couple)
            try await feedSaves(answer)
            #expect(await waitUntil { @MainActor in model.keyedCoupleID == next })
        }
        return model
    }

    private func watching(_ old: Belongings?, for next: UUID, in model: RootViewModel) -> Task<Void, Never>? {
        guard let old else { return nil }
        let couples = Observations { model.keyedCoupleID }
        return Task {
            for await couple in couples where couple == next {
                let shown = try? self.draftsAtHand(of: old)
                #expect(shown?.isEmpty == true, "on screen in the next couple: \(String(describing: shown))")
                return
            }
        }
    }
}
#endif
