import Foundation
import SwiftData

nonisolated final class PaeoniaLocalStore: Sendable {
    /// One production container shared by every repository and feature service.
    /// Opening the same SwiftData store repeatedly is expensive enough to stall a
    /// cold-launch animation, and separate containers also make local writes harder
    /// to observe consistently across features. Tests can still create isolated
    /// in-memory instances through `init(inMemory:)`.
    /// The app cannot keep anything without it, so a store that will not open stops
    /// the app instead of losing what the person saves.
    static let shared: PaeoniaLocalStore = {
        do {
            return try PaeoniaLocalStore()
        } catch {
            fatalError("Could not open the local store: \(error)")
        }
    }()

    /// False before the first unlock after a restart, while iOS keeps the store's file unreadable.
    /// Opening `shared` then would stop the app.
    static var isReadable: Bool {
        let descriptor = open(ModelConfiguration(schema: schema()).url.path, O_RDONLY)
        guard descriptor >= 0 else { return errno != EPERM }
        close(descriptor)
        return true
    }

    let container: ModelContainer

    /// `url` puts the store somewhere other than the app group, as tests of the files on disk need.
    init(inMemory: Bool = false, url: URL? = nil) throws {
        let schema = Self.schema()
        let configuration = url.map { ModelConfiguration(schema: schema, url: $0) }
            ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        if !inMemory {
            try Self.createStoreDirectory(for: configuration.url)
        }

        self.container = try ModelContainer(
            for: schema,
            configurations: [configuration]
        )
    }

    static let models: [any PersistentModel.Type] = [
        LocalSyncState.self,
        LocalPendingSyncOperation.self,
        LocalAccessSyncSnapshot.self,
        LocalLocationVisibilitySnapshot.self,
        LocalOwnLocationSnapshot.self,
        LocalMemoryRecord.self
    ]

    private static func schema() -> Schema {
        Schema(models)
    }

    private static func createStoreDirectory(for storeURL: URL) throws {
        try FileManager.default.createDirectory(
            at: storeURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
    }
}
