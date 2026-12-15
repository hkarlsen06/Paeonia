import Foundation
import Synchronization

/// A single active account per app installation. The encrypted file is disposable.
/// Invalidating it also fences out a delayed refresh or read in this process.
nonisolated final class OfflineApprovalStore: Sendable {
    static let shared = OfflineApprovalStore(in: .applicationSupportDirectory)

    private let revision = Mutex<UInt64>(0)
    private let file: URL

    init(in root: URL) {
        file = root.appending(path: "EncryptionIdentity/offline-approval")
    }

    var generation: UInt64 { revision.withLock { $0 } }

    func ifCurrent(_ token: UInt64, use: () -> Void) throws {
        try revision.withLock { current in
            guard current == token else { throw ContentProtectionError.revoked }
            use()
        }
    }

    @concurrent
    func save(_ approval: EncryptionResolution, checkedAt: Date, ifCurrent token: UInt64) async throws {
        let data = try OfflineEncryption.seal(approval, checkedAt: checkedAt)
        try revision.withLock { current in
            try Task.checkCancellation()
            guard current == token else { throw ContentProtectionError.revoked }
            try AppStoragePrivacy.write(data, to: file, complete: true)
        }
    }

    @concurrent
    func read(
        vault: EncryptionVault, membership: OfflineMembership, ifCurrent token: UInt64
    ) async throws -> OfflineEncryption {
        guard generation == token else { throw ContentProtectionError.revoked }
        let opened = try OfflineEncryption.open(Data(contentsOf: file), vault: vault, membership: membership)
        try Task.checkCancellation()
        guard generation == token else { throw ContentProtectionError.revoked }
        return opened
    }

    /// The first server reply supersedes the previous launch's approval even
    /// if a subsequent operation in the same check cannot finish.
    func removeSnapshot() throws {
        try revision.withLock { _ in try removeFile() }
    }

    func invalidate() throws {
        try revision.withLock { current in
            current &+= 1
            try removeFile()
        }
    }

    private func removeFile() throws {
        do {
            try FileManager.default.removeItem(at: file)
        } catch CocoaError.fileNoSuchFile {
            return
        }
    }
}
