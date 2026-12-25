import Foundation

/// A folded strip may be visible while the full drawing is still hidden.
package nonisolated enum GameDrawingUse: Hashable, Sendable {
    case drawAndGuess(roundID: UUID, drawerID: UUID)
    case corpseDrawing(partID: UUID, drawerID: UUID)
    case corpseStrip(partID: UUID, drawerID: UUID)

    package var scope: DrawingMediaScope {
        switch self {
        case .drawAndGuess(let round, let drawer):
            DrawingMediaScope(purpose: "game_drawing_payload", parentID: round, authorID: drawer)
        case .corpseDrawing(let part, let drawer):
            DrawingMediaScope(purpose: "exquisite_corpse_drawing", parentID: part, authorID: drawer)
        case .corpseStrip(let part, let drawer):
            DrawingMediaScope(purpose: "exquisite_corpse_strip", parentID: part, authorID: drawer)
        }
    }

    func accepts(_ item: MediaFileIdentity) -> Bool { scope.accepts(item) }
}

package nonisolated struct WidgetDrawingReference: Hashable, Sendable {
    package let revisionID: UUID
    package let mediaAssetID: UUID
    package let authorUserID: UUID?

    package init(revisionID: UUID, mediaAssetID: UUID, authorUserID: UUID?) {
        self.revisionID = revisionID
        self.mediaAssetID = mediaAssetID
        self.authorUserID = authorUserID
    }

    package var scope: DrawingMediaScope? {
        guard let authorUserID else { return nil }
        return DrawingMediaScope(purpose: "widget_drawing_payload", parentID: revisionID, authorID: authorUserID)
    }
}

/// The caller chooses a decoder before consulting the remote row. A valid envelope for a
/// different use must never cause that decoder to handle bytes it was not expecting.
package nonisolated enum MediaDownloadUse: Sendable {
    case attachment(MediaReadContext)
    case widgetDrawing(WidgetDrawingReference)
    case gameDrawing(GameDrawingUse)

    func accepts(_ item: MediaFileIdentity) -> Bool {
        switch self {
        case .attachment(let context):
            context.accepts(item)
        case .widgetDrawing(let expected):
            item.id == expected.mediaAssetID && expected.scope?.accepts(item) == true
        case .gameDrawing(let use):
            use.accepts(item)
        }
    }
}

package nonisolated struct EncryptedMediaDownload: Sendable {
    package let url: URL
    package let reference: EncryptedMediaReference
    private let encryption: PaeoniaEncryption
    private let requester: EncryptionIdentity

    fileprivate init(
        row: MediaSignedURLRow, assetID: UUID, use: MediaDownloadUse,
        requester: EncryptionIdentity, encryption: PaeoniaEncryption
    ) throws {
        let item = row.media.item
        guard assetID == item.id, row.mediaAssetID == assetID, use.accepts(item),
              try encryption.requireIdentity() == requester else { throw ContentProtectionError.wrongContext }
        _ = try EncryptedMedia.metadata(reference: row.media, encryption: encryption)
        self.url = row.signedURL
        self.reference = row.media
        self.requester = requester
        self.encryption = encryption
    }

    package func open(_ bytes: Data) throws -> Data {
        try checkRequester()
        let data = try EncryptedMedia.open(bytes, reference: reference, encryption: encryption)
        switch reference.item.mediaType {
        case "voice":
            let metadata = try EncryptedMedia.metadata(reference: reference, encryption: encryption)
            try EncryptedMediaPlayback.validateVoice(data, durationMs: metadata.durationMs)
        case "drawing_payload":
            try EncryptedMediaPlayback.validateDrawing(data)
        case "image":
            break
        default:
            throw ContentProtectionError.wrongContext
        }
        try checkRequester()
        return data
    }

    @concurrent
    package func openVideo(_ file: URL, to destination: URL) async throws {
        try checkRequester()
        guard reference.item.mediaType == "video" else { throw ContentProtectionError.wrongContext }
        let metadata = try EncryptedMedia.openFile(file, to: destination, reference: reference, encryption: encryption)
        do {
            try await EncryptedMediaPlayback.validateVideo(at: destination, metadata: metadata, for: reference.item)
            try checkRequester()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    package static func ciphertext(at file: URL, limit: Int) throws -> Data {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let maximum = try EncryptedMediaStream.ciphertextLength(for: limit)
        guard let size, (1...maximum).contains(size) else { throw ContentProtectionError.malformed }
        return try Data(contentsOf: file, options: .mappedIfSafe)
    }

    package typealias FetchFile = @Sendable (URLRequest) async throws -> (URL, URLResponse)
    package static let network: FetchFile = { try await URLSession.paeonia.download(for: $0) }

    package func download(timeout: TimeInterval = 25, fetch: @escaping FetchFile = Self.network) async throws -> Data {
        try checkRequester()
        let bytes = try await PaeoniaConvexClient.withDeadline(.seconds(timeout + 10)) {
            try await receive(timeout: timeout, fetch: fetch)
        }
        try checkRequester()
        return bytes
    }

    // The task that receives a temporary file must remove it, even if a deadline already won.
    private func receive(timeout: TimeInterval, fetch: FetchFile) async throws -> Data {
        try checkRequester()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.timeoutInterval = timeout
        let (url, response) = try await fetch(request)
        defer { try? FileManager.default.removeItem(at: url) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw PaeoniaConvexError.http(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: "")
        }
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
        guard size?.intValue == reference.byteSize else { throw ContentProtectionError.malformed }
        if reference.item.mediaType == "video" {
            let movie = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
            defer { try? FileManager.default.removeItem(at: movie) }
            try await openVideo(url, to: movie)
            let bytes = try Data(contentsOf: movie)
            try checkRequester()
            return bytes
        }
        return try open(Data(contentsOf: url, options: .mappedIfSafe))
    }

    private func checkRequester() throws {
        try Task.checkCancellation()
        guard try encryption.requireOnlineIdentity() == requester else { throw ContentProtectionError.revoked }
    }
}

nonisolated private struct MediaSignedURLRequest: Encodable {
    let mediaAssetID: UUID
    let expiresInSeconds: Int

    enum CodingKeys: String, CodingKey {
        case mediaAssetID = "p_media_asset_id"
        case expiresInSeconds = "p_expires_in_seconds"
    }
}

nonisolated private struct MediaSignedURLRow: Decodable {
    let mediaAssetID: UUID
    let signedURL: URL
    let media: EncryptedMediaReference

    enum CodingKeys: String, CodingKey {
        case mediaAssetID = "media_asset_id"
        case signedURL = "signed_url"
        case media
    }
}

nonisolated extension PaeoniaConvexClient {
    package func authorizedMedia(
        for mediaAssetID: UUID, use: MediaDownloadUse, expiresInSeconds: Int = 900
    ) async throws -> EncryptedMediaDownload? {
        await encryption.waitUntilConfirmed()
        let requester = try encryption.requireIdentity()
        let rows: [MediaSignedURLRow] = try await mutation(
            "media:get_media_signed_url",
            args: MediaSignedURLRequest(mediaAssetID: mediaAssetID, expiresInSeconds: expiresInSeconds)
        )
        guard let row = rows.first else { return nil }
        return try EncryptedMediaDownload(
            row: row, assetID: mediaAssetID, use: use, requester: requester, encryption: encryption
        )
    }
}
