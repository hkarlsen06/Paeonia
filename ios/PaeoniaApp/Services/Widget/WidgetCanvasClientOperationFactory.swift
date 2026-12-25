import Foundation

nonisolated protocol WidgetCanvasClientOperationProviding: Sendable {
    func makeOperation() async -> SyncClientOperation
}

actor WidgetCanvasClientOperationFactory: WidgetCanvasClientOperationProviding {
    nonisolated static let shared = WidgetCanvasClientOperationFactory()

    func makeOperation() async -> SyncClientOperation {
        await MainActor.run {
            SyncClientOperationFactory.shared.makeOperation()
        }
    }
}
