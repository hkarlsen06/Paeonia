import Foundation
import SwiftData
import Synchronization

nonisolated final class PaeoniaLocalStore: Sendable {
    /// One production container shared by every repository and feature service.
    /// Opening the same SwiftData store repeatedly is expensive enough to stall a
    /// cold-launch animation, and separate containers also make local writes harder
    /// to observe consistently across features. Tests can still create isolated
    /// in-memory instances through `init(inMemory:)`.
    /// An unavailable store is never discarded to make launch succeed.
    private static let production = Mutex<PaeoniaLocalStore?>(nil)

    static var sharedIfAvailable: PaeoniaLocalStore? {
        production.withLock { current in
            if let current { return current }
            #if DEBUG
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                current = try? PaeoniaLocalStore(inMemory: true)
                return current
            }
            #endif
            guard productionFiles.isReadable else { return nil }
            current = try? openReplacingAnUnopenableStore()
            return current
        }
    }

    /// View models are constructed only after the launch gate has opened.
    /// Background entry points use sharedIfAvailable and may defer their work.
    static var shared: PaeoniaLocalStore {
        guard let opened = sharedIfAvailable else {
            preconditionFailure("Check local storage availability before creating a repository")
        }
        return opened
    }

    /// A locked write-ahead log also makes a store unavailable.
    static var isReadable: Bool { sharedIfAvailable != nil }

    /// Retain a verified private copy before replacing definitively non-database bytes.
    /// Any potentially recoverable SQLite or schema error propagates to the caller.
    static func openReplacingAnUnopenableStore(at url: URL? = nil) throws -> PaeoniaLocalStore {
        do {
            return try PaeoniaLocalStore(url: url)
        } catch {
            let files = url.map(LocalStoreFiles.init(database:)) ?? productionFiles
            guard try files.quarantineUnrecognizedStore() else { throw error }
            PaeoniaAnalytics.reportReplacedLocalStore(error)
            return try PaeoniaLocalStore(url: url)
        }
    }

    let container: ModelContainer
    private let recovery: LocalStoreRecovery?

    var hasUnresolvedRecovery: Bool { recovery?.hasUnresolvedRecovery ?? false }

    func retrySecondaryRecoveryBeforePurge() throws {
        try recovery?.archive()
    }

    convenience init(inMemory: Bool = false, url: URL? = nil) throws {
        let files = url.map(LocalStoreFiles.init(database:)) ?? (inMemory ? nil : Self.productionFiles)
        try self.init(files: files)
    }

    init(files: LocalStoreFiles?) throws {
        let schema = Self.cachedSchema
        try files?.prepare()
        let configuration = files.map { ModelConfiguration(schema: schema, url: $0.database, cloudKitDatabase: .none) }
            ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        container = try ModelContainer(for: schema, configurations: [configuration])
        try files?.finish()
        recovery = files.flatMap(LocalStoreRecovery.init)
        // A locked or changing secondary is left intact and flagged for retry.
        // It cannot prevent use of the current account's private store.
        try? recovery?.archive()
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

    private static let productionFiles = LocalStoreFiles(
        current: ModelConfiguration(schema: cachedSchema).url,
        group: PaeoniaAppGroup.containerURL,
        support: .applicationSupportDirectory
    )
}
