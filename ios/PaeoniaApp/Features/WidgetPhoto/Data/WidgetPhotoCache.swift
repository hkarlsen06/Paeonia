import Foundation

/// The widget photos as the server last sent them, for one signed-in person, so the photo
/// screen and the Us tab show them offline and right after launch.
protocol WidgetPhotoCaching: Actor {
    func photos(ownerUserID: UUID) -> RemoteWidgetPhotos?
    func save(_ photos: RemoteWidgetPhotos, ownerUserID: UUID)
    /// Called when the person leaves the paired state, so nothing stays on the phone.
    func clearAll()
}

actor FileWidgetPhotoCache: WidgetPhotoCaching {
    static let shared = FileWidgetPhotoCache()

    private let directoryURL: URL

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
        guard let data = try? JSONEncoder().encode(photos) else { return }
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try? data.write(to: fileURL(for: ownerUserID), options: [.atomic])
    }

    func clearAll() {
        guard FileManager.default.fileExists(atPath: directoryURL.path) else { return }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    private func fileURL(for ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased() + ".json", isDirectory: false)
    }
}
