import Foundation
import Testing
@testable import PaeoniaApp

extension MemoryPendingOperationHandlerTests {
    @Test(arguments: [
        PaeoniaConvexError.server(code: "53300", message: "too many requests"),
        .server(code: "42501", message: "verified encryption required"),
    ])
    func accessAndRateLimitsCannotConfirmARemoval(error: PaeoniaConvexError) async throws {
        let gateway = ScriptedMemoryGateway(rows: [serverRow(title: "Trip", revision: 3)], removeFailures: [error])
        let handler = RemoveMemoryMediaPendingOperationHandler(
            gateway: gateway, memoryStore: InMemoryMemoryRecordRepository()
        )
        let payload = RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: UUID())
        await #expect(throws: error) {
            try await handler.send(snapshot(.removeMemoryMedia, payload), context: context())
        }
    }

    /// A page of `get_memories` can end early after many photos, so a short page is not the end.
    @Test func updateConflictFindsTheServerCopyBehindAShortPage() async throws {
        let other = MemoryRemoteRow.fixture(
            ownerUserID: ownerUserID,
            memoryID: UUID(),
            coupleID: coupleID,
            title: "Photo heavy",
            syncUpdatedAt: Date(timeIntervalSince1970: 100)
        )
        let gateway = ScriptedMemoryGateway(
            rows: [other, serverRow(title: "Partner title", revision: 5)],
            updateFailures: [.server(code: "40001", message: "memory revision conflict")]
        )
        await gateway.setShortPages(1)
        let handler = UpdateMemoryPendingOperationHandler(
            gateway: gateway,
            memoryStore: InMemoryMemoryRecordRepository()
        )
        let payload = UpdateMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: 3,
            title: "My title",
            memoryDate: "2026-06-30",
            baseTitle: "Old title",
            baseMemoryDate: "2026-06-30"
        )

        let result = try await handler.send(snapshot(.updateMemory, payload), context: context())

        #expect(result == .succeeded)
        #expect(await gateway.updates.last?.expectedRevision == 5)
    }
}

extension ScriptedMemoryGateway {
    func setShortPages(_ size: Int) {
        shortPages = size
    }
}
