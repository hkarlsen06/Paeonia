import Foundation
import Testing
@testable import PaeoniaApp

struct PhotoDescriptionPersistenceTests {
    @Test func descriptionEditsSurviveTheLocalStoreAndOutbox() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataMemoryRecordRepository(container: store.container)
        let pending = InMemoryPendingSyncOperationRepository()
        let service = MemoryDataService(memoryStore: repository, pendingOperationStore: pending)
        let owner = UUID()
        let assetID = UUID()
        let original = MemoryMediaSnapshot(
            memoryMediaID: UUID(), mediaAssetID: assetID, ownerUserID: owner,
            sortOrder: 0, updatedAt: Date(), accessibilityText: "Two mugs"
        )
        let created = try await service.createMemory(
            ownerUserID: owner, coupleID: UUID(), memoryID: UUID(), title: "Lake",
            memoryDate: "2026-10-01", noteBody: "A quiet morning", optimisticMedia: [original],
            place: nil, operation: SyncClientOperation(clientID: UUID(), clientSequence: 1)
        )
        let description = MemoryPhotoDescription(mediaAssetID: assetID, text: "Two red mugs beside the lake")
        _ = try await service.updateMemory(
            ownerUserID: owner, memoryID: created.snapshot.memoryID,
            expectedRevision: created.snapshot.revision, title: "Lake", memoryDate: "2026-10-01",
            photoDescriptions: [description],
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 2)
        )
        let reopened = SwiftDataMemoryRecordRepository(container: store.container)
        let loaded = try await reopened.load(ownerUserID: owner, memoryID: created.snapshot.memoryID)
        #expect(loaded?.snapshot.media.first?.accessibilityText == description.text)
        #expect(loaded?.snapshot.ownNote?.body == "A quiet morning")
        let operations = try await pending.inFlightOperations(ownerUserID: owner, kind: .updateMemory)
        let data = try #require(operations.first?.requestData)
        let payload = try JSONDecoder().decode(UpdateMemoryOperationPayload.self, from: data)
        #expect(payload.photoDescriptions == [description])
    }
}
