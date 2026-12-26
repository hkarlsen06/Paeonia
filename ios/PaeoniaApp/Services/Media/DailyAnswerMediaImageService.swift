import Foundation

nonisolated protocol DailyAnswerMediaImageProviding: Sendable {
    /// Returns the bytes for a revealed answer's media asset, fetching and caching a
    /// signed download the first time and serving from the local cache thereafter.
    func imageData(for mediaAssetID: UUID?, context: MediaReadContext) async -> Data?
}

/// Its `evict` also removes the copies a send left in the video cache and the memory cache.
nonisolated protocol DailyAnswerMediaImageCacheWriting: MediaCacheEvicting {
    /// Saves bytes this phone just uploaded, so showing them never downloads them again.
    func cacheImageData(
        _ data: Data, for mediaAssetID: UUID, context: MediaReadContext, generation: PurgeableImageCache.Generation
    ) async
}

nonisolated protocol DailyAnswerMediaCacheClearing: Sendable {
    /// Removes every cached reveal file. Used by the privacy cleanup when the user
    /// signs out, deletes their account, or loses access to the relationship.
    func clearAll() async
}

/// Fetches and caches revealed daily-answer media. Mirrors the profile photo image
/// service: check the on-disk cache first, otherwise resolve a signed URL through
/// `get_media_signed_url`, download, and cache by reader, source and media asset ID.
actor DailyAnswerMediaImageService: DailyAnswerMediaImageProviding, DailyAnswerMediaCacheClearing,
    MediaCacheEvicting, DailyAnswerMediaImageCacheWriting {
    nonisolated static let shared: DailyAnswerMediaImageService? = try? live()

    private let client: PaeoniaConvexClient
    private let directoryURL: URL
    private let fetchFile: EncryptedMediaDownload.FetchFile
    private let expiresInSeconds = 3_600
    /// Past this the files shown longest ago leave the cache.
    private static let maxBytes = 500_000_000
    private var inFlightDownloads: [MediaCacheKey: Task<Data?, Never>] = [:]
    private var misses = MediaMissLog()

    init(
        client: PaeoniaConvexClient,
        directoryURL: URL = DailyAnswerMediaImageService.defaultDirectoryURL(),
        fetchFile: @escaping EncryptedMediaDownload.FetchFile = EncryptedMediaDownload.network
    ) {
        self.client = client
        self.directoryURL = directoryURL
        self.fetchFile = fetchFile
    }

    nonisolated static func live() throws -> DailyAnswerMediaImageService {
        DailyAnswerMediaImageService(client: try PaeoniaConvexClientProvider.shared.client())
    }

    func imageData(for mediaAssetID: UUID?, context: MediaReadContext) async -> Data? {
        guard let mediaAssetID, [.daily, .chat, .voice].contains(context.purpose), context.mediaType != "video",
              let key = context.cacheKey(for: mediaAssetID, encryption: client.encryption) else {
            return nil
        }

        if let cached = try? Data(contentsOf: fileURL(for: key)) {
            if !MediaDownloadCheck.isWebPage(cached, mimeType: nil) {
                MediaCacheTrimming.markUsed(fileURL(for: key))
                return key.isCurrent(in: client.encryption) && !Task.isCancelled ? cached : nil
            }
            // A file that is a web page (for example a captive-portal page)
            // would otherwise stay cached under this asset ID for good.
            try? FileManager.default.removeItem(at: fileURL(for: key))
        }

        if misses.isRecentMiss(key.id) {
            return nil
        }

        let download: Task<Data?, Never>
        if let existing = inFlightDownloads[key] {
            download = existing
        } else {
            download = Task { await fetchAndCache(key: key) }
            inFlightDownloads[key] = download
        }
        let data = await download.value
        if inFlightDownloads[key] == download { inFlightDownloads[key] = nil }
        guard !Task.isCancelled, !download.isCancelled, key.isCurrent(in: client.encryption) else { return nil }
        return data
    }

    /// The photo if it is on this phone. It counts as not looked at, so it leaves the cache no later.
    func savedImageData(for mediaAssetID: UUID, context: MediaReadContext) -> Data? {
        guard [.daily, .chat].contains(context.purpose), context.mediaType == "image",
              let key = context.cacheKey(for: mediaAssetID, encryption: client.encryption) else { return nil }
        return try? Data(contentsOf: fileURL(for: key))
    }

    func cacheImageData(
        _ data: Data, for mediaAssetID: UUID, context: MediaReadContext,
        generation: PurgeableImageCache.Generation = PaeoniaImageMemoryCache.generation
    ) {
        guard !Task.isCancelled, generation == PaeoniaImageMemoryCache.generation else { return }
        guard [.daily, .chat, .voice].contains(context.purpose), context.mediaType != "video",
              let key = context.cacheKey(for: mediaAssetID, encryption: client.encryption) else { return }
        store(data, for: key)
    }

    /// A chat message may hold a video, so its file goes too.
    func evict(mediaAssetIDs: [UUID]) async {
        let ids = Set(mediaAssetIDs)
        for key in inFlightDownloads.keys where ids.contains(key.assetID) {
            inFlightDownloads.removeValue(forKey: key)?.cancel()
        }
        for id in ids { PaeoniaImageMemoryCache.remove(mediaAssetID: id) }
        MediaCacheKey.removeFiles(for: mediaAssetIDs, in: directoryURL)
        await VideoFileCache.shared?.evict(mediaAssetIDs: mediaAssetIDs)
    }

    func clearAll() {
        PaeoniaImageMemoryCache.removeAll()
        misses.removeAll()
        inFlightDownloads.values.forEach { $0.cancel() }
        inFlightDownloads.removeAll()

        try? FileManager.default.removeItem(at: directoryURL)
    }

    private func fetchAndCache(key: MediaCacheKey) async -> Data? {
        do {
            let link = try await MediaLinkPacing.shared.run { [client, expiresInSeconds] in
                try await client.authorizedMedia(
                    for: key.assetID, use: .attachment(key.context), expiresInSeconds: expiresInSeconds
                )
            }
            guard let link else { return nil }
            let data = try await link.download(fetch: fetchFile)
            try Task.checkCancellation()
            guard key.isCurrent(in: client.encryption) else { return nil }
            store(data, for: key)
            return data
        } catch let PaeoniaConvexError.http(status, _) {
            if MediaMissLog.isLasting(statusCode: status) { misses.record(key.id) }
            return nil
        } catch {
            if MediaMissLog.isLasting(error) { misses.record(key.id) }
            return nil
        }
    }

    private func store(_ data: Data, for key: MediaCacheKey) {
        let file = fileURL(for: key)
        do {
            try MediaCacheRotation.publish(key, to: file, encryption: client.encryption) {
                try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                try data.write(to: file, options: [.atomic, .completeFileProtection])
            }
            MediaCacheTrimming.trim(directoryURL, toBytes: Self.maxBytes)
        } catch { return }
    }

    private func fileURL(for key: MediaCacheKey) -> URL {
        directoryURL.appendingPathComponent(key.name, isDirectory: false)
    }

    /// In Caches, so the private files are not backed up and the system can reclaim
    /// the space. Anything removed is downloaded again when it's next shown.
    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DailyAnswerMedia", isDirectory: true)
    }
}
