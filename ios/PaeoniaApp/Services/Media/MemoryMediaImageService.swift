import Foundation

nonisolated protocol MemoryMediaImageProviding: Sendable {
    /// Returns the bytes for a memory's photo asset, fetching and caching a signed
    /// download the first time and serving from the local cache thereafter.
    func imageData(for mediaAssetID: UUID?, context: MediaReadContext) async -> Data?
}

nonisolated protocol MemoryMediaImageCacheWriting: Sendable {
    /// Stores bytes for a media asset that was just uploaded by this device, so the UI
    /// can render it immediately without waiting for a signed download retry.
    func cacheImageData(_ data: Data, for mediaAssetID: UUID, context: MediaReadContext) async
}

nonisolated protocol MemoryMediaImageCacheClearing: Sendable {
    /// Removes every cached memory photo. Used by the privacy cleanup when the user
    /// signs out, deletes their account, or loses access to the relationship.
    func clearAll() async
}

actor MemoryMediaImageDiskCache: MemoryMediaImageCacheWriting {
    /// Past this the photos shown longest ago leave the cache.
    private static let maxBytes = 500_000_000
    let directoryURL: URL

    init(directoryURL: URL = MemoryMediaImageDiskCache.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    func imageData(for key: MediaCacheKey) -> Data? {
        let file = fileURL(for: key)
        guard let data = try? Data(contentsOf: file) else { return nil }
        MediaCacheTrimming.markUsed(file)
        return data
    }

    func cacheImageData(_ data: Data, for mediaAssetID: UUID, context: MediaReadContext) {
        guard let key = context.cacheKey(for: mediaAssetID) else { return }
        store(data, for: key, encryption: .shared)
    }

    func store(_ data: Data, for key: MediaCacheKey, encryption: PaeoniaEncryption) {
        let file = fileURL(for: key)
        do {
            try MediaCacheRotation.publish(key, to: file, encryption: encryption) {
                try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
                try data.write(to: file, options: [.atomic, .completeFileProtection])
            }
            MediaCacheTrimming.trim(directoryURL, toBytes: Self.maxBytes)
        } catch { return }
    }

    func remove(for key: MediaCacheKey) {
        try? FileManager.default.removeItem(at: fileURL(for: key))
    }

    func evict(_ assetIDs: [UUID]) {
        MediaCacheKey.removeFiles(for: assetIDs, in: directoryURL)
    }

    func clearAll() {
        try? FileManager.default.removeItem(at: directoryURL)
    }

    nonisolated func fileURL(for key: MediaCacheKey) -> URL {
        directoryURL.appendingPathComponent(key.name, isDirectory: false)
    }

    /// In Caches, so the private photos are not backed up and the system can reclaim
    /// the space. Anything removed is downloaded again when it's next shown.
    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MemoryMedia", isDirectory: true)
    }
}

/// Fetches and caches memory photos. Mirrors the daily-answer media service: check
/// the on-disk cache first, otherwise resolve a signed URL through
/// `get_media_signed_url`, download, and cache by media asset id. A separate cache
/// directory keeps memory photos isolated from daily-answer media.
actor MemoryMediaImageService: MemoryMediaImageProviding, MemoryMediaImageCacheClearing, MediaCacheEvicting {
    nonisolated static let shared: MemoryMediaImageService? = try? live()

    private let client: PaeoniaConvexClient
    private let cache: MemoryMediaImageDiskCache
    private let fetchFile: EncryptedMediaDownload.FetchFile
    private let expiresInSeconds = 3_600
    private var inFlightDownloads: [MediaCacheKey: Task<Data?, Never>] = [:]
    private var misses = MediaMissLog()
    /// Bumped by every purge, so a download that started before it can tell and drop
    /// its photo instead of saving it.
    private var privacyGeneration: UInt64 = 0

    init(
        client: PaeoniaConvexClient,
        directoryURL: URL = MemoryMediaImageDiskCache.defaultDirectoryURL(),
        fetchFile: @escaping EncryptedMediaDownload.FetchFile = EncryptedMediaDownload.network
    ) {
        self.client = client
        self.fetchFile = fetchFile
        self.cache = MemoryMediaImageDiskCache(directoryURL: directoryURL)
    }

    nonisolated static func live() throws -> MemoryMediaImageService {
        MemoryMediaImageService(client: try PaeoniaConvexClientProvider.shared.client())
    }

    /// Cancelling the photo's download keeps it from saving the photo again, because the
    /// download checks for cancellation after the network call and after it saves. Only
    /// `clearAll` bumps the shared generation, so other photos keep loading. A memory or a
    /// story may hold a video, so its file goes too.
    func evict(mediaAssetIDs: [UUID]) async {
        let ids = Set(mediaAssetIDs)
        for key in inFlightDownloads.keys where ids.contains(key.assetID) {
            inFlightDownloads.removeValue(forKey: key)?.cancel()
        }
        for id in ids {
            PaeoniaImageMemoryCache.remove(mediaAssetID: id)
            MemoryImageDecoding.remove(id)
        }
        await cache.evict(mediaAssetIDs)
        await VideoFileCache.shared?.evict(mediaAssetIDs: mediaAssetIDs)
    }

    func imageData(for mediaAssetID: UUID?, context: MediaReadContext) async -> Data? {
        await imageData(for: mediaAssetID, context: context, fetch: fetchFile)
    }

    /// Search restricts the download to an unmetered connection. A photo the person opens can use any network.
    func imageData(
        for mediaAssetID: UUID?, context: MediaReadContext, fetch: @escaping EncryptedMediaDownload.FetchFile
    ) async -> Data? {
        guard let mediaAssetID, context.mediaType == "image",
              let key = context.cacheKey(for: mediaAssetID, encryption: client.encryption) else {
            return nil
        }

        let requested = privacyGeneration
        let download: Task<Data?, Never>
        if let existing = inFlightDownloads[key] {
            download = existing
        } else {
            // A targeted eviction must also cancel a pending disk read of that same asset.
            download = Task { await fetchAndCache(key: key, privacyGeneration: requested, fetch: fetch) }
            inFlightDownloads[key] = download
        }
        let data = await download.value
        if inFlightDownloads[key] == download { inFlightDownloads[key] = nil }
        guard !Task.isCancelled, !download.isCancelled, requested == privacyGeneration,
              key.isCurrent(in: client.encryption) else { return nil }
        return data
    }

    /// The photo if it is on this phone. It counts as not looked at, so it leaves the cache no later.
    func savedImageData(for mediaAssetID: UUID, context: MediaReadContext) -> Data? {
        guard context.mediaType == "image",
              let key = context.cacheKey(for: mediaAssetID, encryption: client.encryption) else { return nil }
        return try? Data(contentsOf: cache.fileURL(for: key))
    }

    func clearAll() async {
        privacyGeneration &+= 1
        misses.removeAll()
        let downloads = Array(inFlightDownloads.values)
        downloads.forEach { $0.cancel() }
        inFlightDownloads.removeAll()
        // A download that is saving its photo right now finishes first, and sees the
        // new generation, so nothing it wrote survives the delete below.
        for download in downloads {
            _ = await download.value
        }

        await cache.clearAll()
    }

    private func fetchAndCache(
        key: MediaCacheKey, privacyGeneration requested: UInt64, fetch: @escaping EncryptedMediaDownload.FetchFile
    ) async -> Data? {
        if let cached = await cache.imageData(for: key) {
            guard !Task.isCancelled, requested == privacyGeneration,
                  key.isCurrent(in: client.encryption) else { return nil }
            if ProfilePhotoImageService.isDecodableImage(cached) { return cached }
            await cache.remove(for: key)
        }
        guard !Task.isCancelled, requested == privacyGeneration, key.isCurrent(in: client.encryption),
              !misses.isRecentMiss(key.id),
              let data = await download(key: key, privacyGeneration: requested, fetch: fetch) else { return nil }

        await cache.store(data, for: key, encryption: client.encryption)
        guard !Task.isCancelled, requested == privacyGeneration, key.isCurrent(in: client.encryption) else {
            await cache.remove(for: key)
            return nil
        }
        return data
    }

    /// The photo's bytes, or nil. Remembers a failure that retrying will not fix.
    private func download(
        key: MediaCacheKey, privacyGeneration requested: UInt64, fetch: @escaping EncryptedMediaDownload.FetchFile
    ) async -> Data? {
        do {
            let link = try await MediaLinkPacing.shared.run { [client, expiresInSeconds] in
                try await client.authorizedMedia(
                    for: key.assetID, use: .attachment(key.context), expiresInSeconds: expiresInSeconds
                )
            }
            guard let link else { return nil }
            let data = try await link.download(fetch: fetch)
            guard !Task.isCancelled, requested == privacyGeneration,
                  key.isCurrent(in: client.encryption) else { return nil }
            guard ProfilePhotoImageService.isDecodableImage(data) else {
                if !MediaDownloadCheck.isWebPage(data, mimeType: nil) { misses.record(key.id) }
                return nil
            }
            return data
        } catch let PaeoniaConvexError.http(status, _) {
            if MediaMissLog.isLasting(statusCode: status) { misses.record(key.id) }
            return nil
        } catch {
            if MediaMissLog.isLasting(error) { misses.record(key.id) }
            return nil
        }
    }
}
