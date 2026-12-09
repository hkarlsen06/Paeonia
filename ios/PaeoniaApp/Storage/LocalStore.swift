import Foundation
import SwiftData

nonisolated final class PaeoniaLocalStore: Sendable {
    /// One production container shared by every repository and feature service.
    /// Opening the same SwiftData store repeatedly is expensive enough to stall a
    /// cold-launch animation, and separate containers also make local writes harder
    /// to observe consistently across features. Tests can still create isolated
    /// in-memory instances through `init(inMemory:)`.
    /// A store that will not open is replaced by an empty one (`openReplacingAnUnopenableStore`).
    /// Only when even that fails does the app stop, because it cannot keep anything then.
    static let shared: PaeoniaLocalStore = {
        do {
            return try openReplacingAnUnopenableStore()
        } catch {
            fatalError("Could not open the local store: \(error)")
        }
    }()

    /// False before the first unlock after a restart, while iOS keeps the store's file unreadable.
    /// Opening `shared` then would stop the app.
    static var isReadable: Bool {
        isReadable(at: defaultStoreURL)
    }

    /// Opens the store. When its file will not open, a corrupt file or a migration that failed,
    /// deletes the store's files and opens an empty store, so the next sync fills it again.
    /// Writes that had not been sent are lost with the file.
    ///
    /// A store that iOS keeps unreadable before the first unlock is never deleted. Its error
    /// is thrown as it is, because nothing is wrong with the file and it opens after the unlock.
    /// `url` puts the store somewhere other than the default, as tests of the files on disk need.
    static func openReplacingAnUnopenableStore(at url: URL? = nil) throws -> PaeoniaLocalStore {
        do {
            return try PaeoniaLocalStore(url: url)
        } catch {
            let files = storeFiles(at: url ?? defaultStoreURL)
            guard files.allSatisfy(isReadable(at:)) else { throw error }
            PaeoniaAnalytics.reportReplacedLocalStore(error)
            for file in files {
                try? FileManager.default.removeItem(at: file)
            }
            return try PaeoniaLocalStore(url: url)
        }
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

    private static let cachedSchema = Schema(models)

    private static func schema() -> Schema {
        cachedSchema
    }

    private static let defaultStoreURL: URL = ModelConfiguration(schema: cachedSchema).url

    private static func isReadable(at url: URL) -> Bool {
        let descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { return errno != EPERM }
        close(descriptor)
        return true
    }

    /// The store, its write-ahead log and shared memory, and the folder SwiftData keeps
    /// large values in (`.default_SUPPORT` for `default.store`).
    private static func storeFiles(at url: URL) -> [URL] {
        let support = ".\(url.deletingPathExtension().lastPathComponent)_SUPPORT"
        return [
            url,
            URL(fileURLWithPath: url.path + "-wal"),
            URL(fileURLWithPath: url.path + "-shm"),
            url.deletingLastPathComponent().appendingPathComponent(support, isDirectory: true)
        ]
    }

    private static func createStoreDirectory(for storeURL: URL) throws {
        try FileManager.default.createDirectory(
            at: storeURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
    }
}
