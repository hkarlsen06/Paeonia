import Foundation

/// The widget photos as the server last sent them, for one signed-in person, so the photo
/// screen and the Us tab show them offline and right after launch.
protocol WidgetPhotoCaching: Actor {
    func photos(ownerUserID: UUID) -> RemoteWidgetPhotos?
    /// The live feed's write. It wins over every one-shot read that started before it.
    func save(_ photos: RemoteWidgetPhotos, ownerUserID: UUID)
    /// Takes a ticket for a one-shot read that is about to start.
    func beginFetch() -> Int
    /// Saves a one-shot read, unless a live write, a purge, or a read that started later was
    /// saved after `ticket` was taken. Returns whether it saved.
    @discardableResult
    func saveFetched(_ photos: RemoteWidgetPhotos, ownerUserID: UUID, ticket: Int) -> Bool
    /// Called when the person leaves the paired state, so nothing stays on the phone. A one-shot
    /// read still on its way is not saved after it.
    func clearAll()
}

actor FileWidgetPhotoCache: WidgetPhotoCaching {
    static let shared = FileWidgetPhotoCache()

    private let directoryURL: URL
    private var order = GamesStateWriteOrder()

    init(directoryURL: URL = FileWidgetPhotoCache.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WidgetPhotoCache", isDirectory: true)
    }

    func photos(ownerUserID: UUID) -> RemoteWidgetPhotos? {
        guard let data = try? Data(contentsOf: fileURL(for: ownerUserID)) else { return nil }
        return try? JSONDecoder().decode(RemoteWidgetPhotos.self, from: data)
    }

    func save(_ photos: RemoteWidgetPhotos, ownerUserID: UUID) {
        order.overrideFetches()
        write(photos, ownerUserID: ownerUserID)
    }

    func beginFetch() -> Int { order.ticket() }

    func saveFetched(_ photos: RemoteWidgetPhotos, ownerUserID: UUID, ticket: Int) -> Bool {
        guard order.acceptFetch(ticket) else { return false }
        write(photos, ownerUserID: ownerUserID)
        return true
    }

    func clearAll() {
        order.overrideFetches()
        guard FileManager.default.fileExists(atPath: directoryURL.path) else { return }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    private func write(_ photos: RemoteWidgetPhotos, ownerUserID: UUID) {
        guard let data = try? JSONEncoder().encode(photos) else { return }
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var protectedDirectory = directoryURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try protectedDirectory.setResourceValues(values)
            try data.write(to: fileURL(for: ownerUserID), options: [.atomic, .completeFileProtection])
        } catch {
            try? FileManager.default.removeItem(at: fileURL(for: ownerUserID))
        }
    }

    private func fileURL(for ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased() + ".json", isDirectory: false)
    }
}
