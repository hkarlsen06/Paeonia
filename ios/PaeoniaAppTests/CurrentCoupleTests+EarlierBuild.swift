// The purges below also clear the app's own shared caches, as after leaving. Only a simulator's
// throwaway test host may hold them, never a phone with a real person's app data.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

/// An earlier build, which keeps no note of whose content is here, was back on the phone for a while.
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

    /// An earlier build ran twice. The first time it opened the next couple, and the second time it saw
    /// the former one come back, whom this build knows from before.
    @Test(arguments: [true, false], [true, false])
    func anOldNoteDeletesNothingAfterTwoTripsToAnEarlierBuild(opensOffline: Bool, hasLapsed: Bool) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        _ = try await phone.heldByACouple()
        let next = UUID()
        try await phone.anEarlierBuildMoves(to: next)
        await phone.server.answer(phone.pairedWith(next))
        let between = phone.launch(opensSaved: true)
        await between.start()
        between.noteKeysOpening(of: next)
        try await phone.openKeys(of: next)
        await phone.close(between)
        #expect(phone.owners.heldCoupleID == next)

        try await phone.anEarlierBuildMoves(to: phone.couple)
        let things = try await phone.makeThings(for: phone.couple)
        if hasLapsed {
            try await phone.anEarlierBuildLapses(for: phone.couple)
        }
        let left = try await phone.kinds(of: things)
        #expect(left.isSuperset(of: Belongings.Kind.kept.subtracting(hasLapsed ? [.chatBubble] : [])))
        let answer = hasLapsed ? phone.unpaid(phone.couple) : phone.paired
        if opensOffline { await phone.server.goOffline() } else { await phone.server.answer(answer) }
        let model = phone.launch(opensSaved: true)
        await model.start()
        #expect(try await phone.kinds(of: things) == left)
        await phone.close(model)
    }

    /// The feed never saved the couple on screen, so the saved state says that an earlier one ended. When
    /// the server says that the earlier one is back, that old end must not be saved over it.
    @Test func anOldEndIsNotSavedAgainForACoupleThatCameBack() async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let model = try await phone.joined(after: .endedWithSomeoneElse)
        await model.startSyncIfNeeded()
        let ended = try #require(try await phone.saved.load(ownerUserID: phone.owner)?.relationshipState)
        #expect(!ended.isActiveRelationship)
        let hangUps = phone.effects.hangUps
        await phone.server.answer(phone.pairedWith(ended.coupleID))
        await model.refreshAfterPairingChange()
        try await Task.sleep(for: .milliseconds(400))
        #expect(model.state == .paired)
        #expect(model.keyedCoupleID == ended.coupleID)
        #expect(phone.effects.hangUps == hangUps)
        await phone.close(model)
    }
}

extension PairingPhone {
    /// The subscription ends on a build up to 1.1, which also took the couple off the list of the ones whose
    /// keys opened here, and emptied the chats.
    func anEarlierBuildLapses(for couple: UUID) async throws {
        try await save(unpaid(couple))
        await fixture.purger.purge(ownerUserID: owner, scope: .relationshipAccessHidden)
        await chats.clearAll()
        let scope = SyncScopeKind.couple.rawValue
        let context = ModelContext(fixture.localStore.container)
        try context.delete(model: LocalSyncState.self, where: #Predicate { $0.scopeKindRawValue == scope })
        try context.save()
        #expect(try await saved.openedCoupleIDs(ownerUserID: owner).isEmpty)
    }
}

private extension PairingPhone {
    /// An earlier build, which keeps no notes, deletes what is here and opens `couple`.
    func anEarlierBuildMoves(to couple: UUID) async throws {
        await fixture.purger.purge(
            ownerUserID: owner, scope: .relationshipContentPurged(clearAccessSnapshot: true)
        )
        try await save(pairedWith(couple))
        try await openKeys(of: couple)
    }
}
#endif
