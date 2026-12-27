import Foundation
import Testing
@testable import PaeoniaApp

/// The camera's saved copy is the only thing left of a photo when its draft could not be saved.
extension MemoriesRecoveryTests {
    private static let first = Data([1])
    private static let second = Data([2])

    @Test(arguments: [false, true])
    func aSecondShotNeverTakesTheFirstPhotosOnlyCopy(theSecondCannotBeSavedEither: Bool) async throws {
        let store = FailingMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        await env.model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        env.model.startCameraDraft(photo: Self.first)
        store.failingWrites = [.form]
        env.model.keepCameraDraft()

        if theSecondCannotBeSavedEither { store.failsWrites = true }
        env.model.startCameraDraft(photo: Self.second)
        #expect(env.model.cameraDraft.media.compactMap(\.photoData) == [Self.second])
        #expect(try savedPhotos(.camera, in: store, for: env.userID) == [Self.first])

        env.model.discardCameraDraft()
        #expect(try savedPhotos(.camera, in: store, for: env.userID) == [Self.first])
        #expect(!env.model.isCameraFree)

        // Paeonia is closed before the draft could be saved.
        store.failsWrites = false
        let reopened = makeEnvironment(draftStore: store)
        await reopened.model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        #expect(reopened.model.draft.media.compactMap(\.photoData) == [Self.first])
    }

    /// The draft can't be read, so the waiting photo can't join it either until the person has
    /// chosen what to do with the draft.
    @Test func aPhotoThatWaitsForAnUnreadableDraftJoinsItOnceThePersonRecoversIt() async throws {
        let store = FailingMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        try store.base.setDraft(MemoryDraft(media: MemoryDraftMedia.photos([Self.first])), .camera, for: env.userID)
        store.failingReads[.form] = IncompleteMemoryDraft(readable: MemoryDraft(title: "Trip"))
        await env.model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        env.model.restoreCameraDraft()

        env.model.recoverDraft()
        env.model.startCameraDraft(photo: Self.second)

        #expect(env.model.draft.title == "Trip")
        #expect(env.model.draft.media.compactMap(\.photoData) == [Self.first])
        #expect(try savedPhotos(.form, in: store, for: env.userID) == [Self.first])
        #expect(try savedPhotos(.camera, in: store, for: env.userID) == [Self.second])
    }

    @Test func aCopyThatCannotBeOpenedIsNeverReplacedByTheNextPhoto() async throws {
        let store = FailingMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        let waiting = MemoryDraft(title: "Harbor", media: MemoryDraftMedia.photos([Self.first]))
        try store.base.setDraft(waiting, .camera, for: env.userID)
        store.failingReads[.camera] = IncompleteMemoryDraft(readable: MemoryDraft(title: "Harbor"))
        await env.model.configure(currentUserID: env.userID, coupleID: env.coupleID)

        env.model.startCameraDraft(photo: Self.second)
        #expect(try store.base.draft(.camera, for: env.userID)?.title == "Harbor")
        env.model.discardCameraDraft()
        #expect(try savedPhotos(.camera, in: store, for: env.userID) == [Self.first])
        #expect(env.model.hasDraft)
        #expect(!env.model.isCameraFree)
    }

    @Test(arguments: [false, true])
    func whatCouldBeOpenedOfAPhotoIsKeptOnlyWhenThePersonAsksForIt(recovers: Bool) async throws {
        let store = FailingMemoryDraftStore()
        let env = makeEnvironment(draftStore: store)
        try store.base.setDraft(
            MemoryDraft(title: "Harbor", media: MemoryDraftMedia.photos([Self.first])), .camera, for: env.userID
        )
        store.failingReads[.camera] = IncompleteMemoryDraft(readable: MemoryDraft(title: "Harbor"))
        await env.model.configure(currentUserID: env.userID, coupleID: env.coupleID)
        env.model.updateDraft(MemoryDraft(title: "Trip"))

        if recovers { env.model.recoverCameraCopy() } else { env.model.discardCameraCopy() }

        #expect(env.model.draft.title == "Trip")
        #expect(env.model.draft.note == (recovers ? "Harbor" : ""))
        #expect(try store.base.draft(.camera, for: env.userID) == nil)
        #expect(env.model.isCameraFree)
    }

    private func savedPhotos(
        _ slot: MemoryDraftSlot, in store: FailingMemoryDraftStore, for userID: UUID
    ) throws -> [Data] {
        try store.base.draft(slot, for: userID)?.media.compactMap(\.photoData) ?? []
    }
}
