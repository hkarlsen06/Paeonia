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
}
