import Foundation

/// Deletes every sealed file that waits to be sent.
nonisolated protocol OutgoingFilesClearing: Sendable {
    /// Stops what is on its way, before `removeAll`.
    func stop() async
    func removeAll() async throws
}

extension EncryptedMediaUploadStore: OutgoingFilesClearing {
    nonisolated func stop() {}
}

/// The sealed files, and what iOS is sending of them.
nonisolated struct OutgoingFiles: OutgoingFilesClearing {
    static let shared = OutgoingFiles(store: .shared, transfers: .shared)
    /// Listing what it sends normally takes iOS a few milliseconds. A sign-out never waits longer than this.
    private static let limit: Duration = .seconds(3)

    let store: EncryptedMediaUploadStore
    let transfers: UploadTransfers

    func stop() async {
        let (done, signal) = AsyncStream<Void>.makeStream()
        Task {
            await transfers.cancelAll()
            signal.finish()
        }
        let deadline = Task {
            try? await Task.sleep(for: Self.limit)
            signal.finish()
        }
        for await _ in done {}
        deadline.cancel()
    }

    /// Nothing may keep sending a file that is about to be deleted.
    func removeAll() async throws {
        await stop()
        try await store.removeAll()
    }
}
