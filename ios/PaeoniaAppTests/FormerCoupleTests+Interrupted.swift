// The purge below also clears the app's own shared caches, as after leaving. Only a simulator's
// throwaway test host may hold them, never a phone with a real person's app data.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp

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

    /// Nothing could be deleted and the phone could not even list it. The paywall shows the next couple
    /// all the same, and the phone must still know whose content it holds.
    @Test func aFailedDeletionBehindThePaywallIsDoneLater() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        await phone.server.answer(phone.unpaid(next))
        let failed = phone.launch(opensSaved: true, purger: DeadPurger())
        await failed.start()
        #expect(failed.state == .pairedPaywalled)
        #expect(failed.keyedCoupleID == next)
        #expect(phone.owners.heldCoupleID == phone.couple)
        await phone.close(failed)

        let model = try await phone.hears(of: next, .atLaunch, watching: old)
        #expect(try await phone.kinds(of: old).isEmpty)
        await phone.close(model)
    }

    /// The keys can open for the next couple before the route names them, which leaves their receipt.
    @Test func theAppIsKilledOnceTheKeysOpenedForTheNextCouple() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        await phone.server.goOffline()
        let killed = phone.launch(opensSaved: true)
        await killed.start()
        #expect(killed.keyedCoupleID == phone.couple)
        killed.noteKeysOpening(of: next)
        try await phone.openKeys(of: next)
        await phone.close(killed)

        let model = try await phone.hears(of: next, .atLaunch, watching: old)
        #expect(try await phone.kinds(of: old).isEmpty)
        await phone.close(model)
    }

    /// The feed had saved the next couple, and the phone has no connection.
    @Test(arguments: StoppingPurger.Stop.allCases)
    func theAppIsKilledOnTheWayWithTheNextCoupleSaved(stop: StoppingPurger.Stop) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        await phone.server.goOffline()
        try await phone.save(phone.pairedWith(next))
        let purger = StoppingPurger(fixture: phone.fixture, stop: stop)
        let killed = phone.launch(opensSaved: true, purger: purger)
        Task { await killed.start() }
        #expect(await waitUntil { await purger.hasStopped })

        let offline = phone.launch(opensSaved: true)
        await offline.start()
        #expect(offline.keyedCoupleID != phone.couple)
        await phone.close(offline)

        let model = try await phone.hears(of: next, .atLaunch, watching: old)
        #expect(try await phone.kinds(of: old).isEmpty)
        let things = try await phone.makeThings(for: next)
        await phone.close(try await phone.goes(through: .offlineLaunches, from: model, keeping: things))
    }

    /// The former couple's subscription had lapsed, so only the notes tell whose content is left.
    @Test func theAppIsKilledOnTheWayFromThePaywall() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let old = try await phone.heldByACouple()
        let next = UUID()
        await phone.server.answer(phone.unpaid(phone.couple))
        let purger = StoppingPurger(fixture: phone.fixture, stop: .beforeAnything)
        let killed = phone.launch(opensSaved: true, purger: purger)
        await killed.start()
        #expect(killed.state == .pairedPaywalled)
        await phone.server.goOffline()
        try await phone.feedSaves(phone.pairedWith(next))
        #expect(await waitUntil { await purger.hasStopped })
        #expect(try await phone.kinds(of: old).contains(.memoryDraft))

        let model = phone.launch(opensSaved: true)
        await model.start()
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

/// Deletes nothing and can't write down that it has to.
private actor DeadPurger: LocalPrivacyPurging {
    func purge(ownerUserID _: UUID, scope _: LocalPrivacyPurgeScope) -> LocalPrivacyPurgeResult {
        .recordsFailedWithoutDurableRetry
    }

    func retryPendingPurges() -> LocalPrivacyPurgeRetryResult { .recordsPendingRetry }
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
        guard scope != .relationshipAccessHidden else {
            return await fixture.purger.purge(ownerUserID: ownerUserID, scope: scope)
        }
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
#endif
