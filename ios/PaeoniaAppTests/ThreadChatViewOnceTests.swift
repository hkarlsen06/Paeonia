import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct ThreadChatViewOnceTests {
    @Test func aKeepAfterTheOpenKeepsTheCardUntilTheServerReturnsThePicture() async throws {
        let fixture = ChatTestFixture()
        let evictions = EvictionRecorder()
        let service = ThreadChatService(
            gateway: fixture.gateway, cache: fixture.cache, pendingOperationStore: fixture.pendingStore,
            mediaCache: evictions
        )
        let assetID = UUID()
        var unopened = fixture.partnerMessage(body: "")
        unopened.viewOnce = .unopened
        unopened.attachments = [ThreadChatAttachment(kind: .photo, mediaAssetID: assetID)]
        await fixture.cache.saveMessages([unopened], ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID)

        try await service.actOnViewOnce(
            ownerUserID: fixture.ownerUserID, message: unopened, action: .open,
            operation: fixture.operationProvider.makeOperation()
        )
        // The server has heard of the open, so it sends the message without its photo.
        var opened = unopened
        opened.viewOnce = .opened
        opened.attachments = nil
        await fixture.gateway.setRemote(summaries: [fixture.summary], messages: [opened])
        _ = try await service.refreshMessages(
            ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID, threadID: fixture.threadID
        )
        let beforeKeep = try #require(await fixture.cachedMessages().first)
        try await service.actOnViewOnce(
            ownerUserID: fixture.ownerUserID, message: beforeKeep, action: .save,
            operation: fixture.operationProvider.makeOperation()
        )

        let kept = try #require(await fixture.cachedMessages().first)
        #expect(kept.viewOnce == .opened)
        #expect(kept.savedByUserID == fixture.ownerUserID)

        let refreshed = try await service.refreshMessages(
            ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID, threadID: fixture.threadID
        )
        #expect(refreshed.map(\.viewOnce) == [.opened])
        #expect(refreshed.map(\.savedByUserID) == [fixture.ownerUserID])
    }

    @Test func anUnopenedMessageKeptOnThisPhoneKeepsItsFile() async throws {
        let fixture = ChatTestFixture()
        let evictions = EvictionRecorder()
        let service = ThreadChatService(
            gateway: fixture.gateway, cache: fixture.cache, pendingOperationStore: fixture.pendingStore,
            mediaCache: evictions
        )
        let assetID = UUID()
        var unopened = fixture.partnerMessage(body: "")
        unopened.viewOnce = .unopened
        unopened.attachments = [ThreadChatAttachment(kind: .photo, mediaAssetID: assetID)]
        await fixture.cache.saveMessages([unopened], ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID)

        try await service.actOnViewOnce(
            ownerUserID: fixture.ownerUserID, message: unopened, action: .open,
            operation: fixture.operationProvider.makeOperation()
        )
        let opened = try #require(await fixture.cachedMessages().first)
        try await service.actOnViewOnce(
            ownerUserID: fixture.ownerUserID, message: opened, action: .save,
            operation: fixture.operationProvider.makeOperation()
        )
        // The server has heard of neither yet.
        await fixture.gateway.setRemote(summaries: [fixture.summary], messages: [unopened])
        _ = try await service.refreshMessages(
            ownerUserID: fixture.ownerUserID, subjectID: unopened.subjectID, threadID: fixture.threadID
        )

        #expect(await evictions.evicted.isEmpty)
    }
}
