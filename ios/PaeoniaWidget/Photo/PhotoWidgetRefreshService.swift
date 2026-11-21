// The app target compiles this folder too. Only the extension refreshes the photo widget.
#if WIDGET_EXTENSION
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Fetches the photo the partner put on this person's widget and writes small copies of it to the
/// App Group container (`WidgetPhotoFiles`). The copies go first and `Widget/photo.json` last,
/// so the widget never names a file that is not there. Like the drawing refresh, it never writes
/// while the app is purging private content, and it removes the photo when the person is signed
/// out, has no couple or has lost access.
enum PhotoWidgetRefreshService {
    private static let appGroupIdentifier = "group.no.paeonia.app"
    // The same key `PaeoniaWidgetRefreshService` reads. The app bumps it before it deletes the files.
    private static let privacyEpochKey = "paeonia.widget.privacyEpoch"
    private static let downloadTimeout: TimeInterval = 15

    enum RefreshError: Error {
        case missingConfiguration
        case notSignedIn
        case unavailableAppGroup
        case downloadFailed
        case renderFailed
        /// The person signed out or the app purged the widget during the refresh.
        case privacyChanged
    }

    @MainActor private static var inFlight: Task<Void, Error>?

    /// Runs one refresh at a time. A caller that arrives while one runs waits for it.
    @MainActor
    static func refresh() async throws {
        let task: Task<Void, Error>
        if let inFlight {
            task = inFlight
        } else {
            task = Task { @MainActor in
                defer { inFlight = nil }
                try await performRefresh()
            }
            inFlight = task
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    @MainActor
    private static func performRefresh() async throws {
        guard PaeoniaClerk.configureIfPossible() else {
            throw RefreshError.missingConfiguration
        }
        guard PaeoniaClerk.currentAccountID() != nil else {
            removeFiles()
            throw RefreshError.notSignedIn
        }
        guard let containerURL else {
            throw RefreshError.unavailableAppGroup
        }
        let epoch = privacyEpoch()
        let client = try PaeoniaConvexClientProvider.shared.client()
        let photos: Photos
        do {
            photos = try await client.query("widgetPhotos:get_widget_photos")
        } catch let error as PaeoniaConvexError {
            // No couple, or no access to it: the partner's photo must not stay on the Home Screen.
            if case let .server(code, _) = error, code == PaeoniaConvexError.accessDeniedCode {
                removeFiles()
            }
            throw error
        }
        guard let photo = photos.fromPartner else {
            // The partner took their photo off.
            removeFiles()
            return
        }

        guard try !relabelIfShown(photo, epoch: epoch, in: containerURL) else { return }
        try await publish(photo, client: client, epoch: epoch, in: containerURL)
    }

    /// True when the widget shows this photo already. Only the name the server gives may have
    /// changed, for example after a nickname, and then only the payload is written again.
    @MainActor
    private static func relabelIfShown(_ photo: Photo, epoch: Int, in containerURL: URL) throws -> Bool {
        guard let stored = WidgetPhotoPayload.load(in: containerURL),
              stored.mediaAssetID == photo.mediaAssetID.uuidString.lowercased(),
              hasEveryCopy(stored, in: containerURL)
        else {
            return false
        }
        if stored.senderName != photo.senderName {
            var relabeled = stored
            relabeled.senderName = photo.senderName
            try writePayload(relabeled, epoch: epoch, in: containerURL)
        }
        return true
    }

    /// Downloads the photo and writes its copies, then the payload that names them.
    @MainActor
    private static func publish(
        _ photo: Photo,
        client: PaeoniaConvexClient,
        epoch: Int,
        in containerURL: URL
    ) async throws {
        let assetID = photo.mediaAssetID.uuidString.lowercased()
        let data = try await download(client: client, mediaAssetID: photo.mediaAssetID)
        // Render in memory first, so the privacy check sits right before the first file write.
        let copies = try WidgetPhotoFiles.sizes.map { size in
            (name: size.name, jpeg: try downsample(data, maxPixelSize: size.maxPixelSize))
        }
        try requireUnchangedPrivacy(since: epoch)
        let directoryURL = containerURL.appendingPathComponent(WidgetPhotoFiles.directory, isDirectory: true)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var files: [String: String] = [:]
        for copy in copies {
            let fileName = "\(copy.name)-\(assetID).jpg"
            try copy.jpeg.write(to: directoryURL.appendingPathComponent(fileName), options: .atomic)
            files[copy.name] = "\(WidgetPhotoFiles.directory)/\(fileName)"
        }
        let payload = WidgetPhotoPayload(
            mediaAssetID: assetID,
            senderName: photo.senderName,
            sentAt: photo.sentAt,
            files: files
        )
        do {
            try writePayload(payload, epoch: epoch, in: containerURL)
        } catch {
            // Keeps the copies the payload on disk names, and drops the new ones.
            let shown = WidgetPhotoPayload.load(in: containerURL).map { Set($0.files.values) } ?? []
            removeCopies(except: shown, in: containerURL)
            throw error
        }
        removeCopies(except: Set(files.values), in: containerURL)
    }

    private static func download(client: PaeoniaConvexClient, mediaAssetID: UUID) async throws -> Data {
        let authorizations: [PaeoniaWidgetRefreshService.SignedURLAuthorization] = try await client.mutation(
            "media:get_media_signed_url",
            args: PaeoniaWidgetRefreshService.SignedURLRequest(mediaAssetID: mediaAssetID)
        )
        guard let signedURL = authorizations.first?.signedURL else { throw RefreshError.downloadFailed }
        var request = URLRequest(url: signedURL)
        request.timeoutInterval = downloadTimeout
        let (data, response) = try await URLSession.paeonia.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw RefreshError.downloadFailed
        }
        return data
    }

    /// A JPEG at most `maxPixelSize` on its long side. Widgets have little memory, so they get
    /// a copy close to the size they draw.
    private static func downsample(_ data: Data, maxPixelSize: Int) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(
                output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
              )
        else {
            throw RefreshError.renderFailed
        }
        let quality = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(destination, image, quality)
        guard CGImageDestinationFinalize(destination) else { throw RefreshError.renderFailed }
        return output as Data
    }

    /// Writes `Widget/photo.json`, the file that makes the photo visible.
    @MainActor
    private static func writePayload(_ payload: WidgetPhotoPayload, epoch: Int, in containerURL: URL) throws {
        let data = try WidgetPhotoPayload.encoder().encode(payload)
        try WidgetPayloadFileLock.withExclusiveAccess(in: containerURL) {
            try requireUnchangedPrivacy(since: epoch)
            try data.write(to: containerURL.appendingPathComponent(WidgetPhotoFiles.payloadPath), options: .atomic)
        }
    }

    private static func hasEveryCopy(_ payload: WidgetPhotoPayload, in containerURL: URL) -> Bool {
        WidgetPhotoFiles.sizes.allSatisfy { size in
            payload.path(for: size.name).map {
                FileManager.default.fileExists(atPath: containerURL.appendingPathComponent($0).path)
            } ?? false
        }
    }

    /// Removes copies of photos the payload no longer names.
    private static func removeCopies(except kept: Set<String>, in containerURL: URL) {
        let directoryURL = containerURL.appendingPathComponent(WidgetPhotoFiles.directory, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path)) ?? []
        for name in names where !kept.contains("\(WidgetPhotoFiles.directory)/\(name)") {
            try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(name))
        }
    }

    /// Removes the payload and every copy, as the app's privacy purge does.
    private static func removeFiles() {
        guard let containerURL else { return }
        try? WidgetPayloadFileLock.withExclusiveAccess(in: containerURL) {
            try? FileManager.default.removeItem(at: containerURL.appendingPathComponent(WidgetPhotoFiles.payloadPath))
            try? FileManager.default.removeItem(
                at: containerURL.appendingPathComponent(WidgetPhotoFiles.directory, isDirectory: true)
            )
        }
    }

    private static var containerURL: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    }

    private static func privacyEpoch() -> Int {
        UserDefaults(suiteName: appGroupIdentifier)?.integer(forKey: privacyEpochKey) ?? 0
    }

    @MainActor
    private static func requireUnchangedPrivacy(since epoch: Int) throws {
        guard privacyEpoch() == epoch, PaeoniaClerk.currentAccountID() != nil else {
            throw RefreshError.privacyChanged
        }
    }

    /// The part of `widgetPhotos:get_widget_photos` the widget reads.
    private struct Photos: Decodable {
        let fromPartner: Photo?

        enum CodingKeys: String, CodingKey {
            case fromPartner = "from_partner"
        }
    }

    private struct Photo: Decodable {
        let mediaAssetID: UUID
        let sentAt: Date
        /// What this person calls the sender, decided by the server.
        let senderName: String?

        enum CodingKeys: String, CodingKey {
            case mediaAssetID = "media_asset_id"
            case sentAt = "sent_at"
            case senderName = "sender_name"
        }
    }
}
#endif
