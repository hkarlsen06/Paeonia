import Foundation
import ImageIO

nonisolated protocol ProfilePhotoImageCaching: Sendable {
    func profilePhotoData(for mediaAssetID: UUID) async -> Data?
    func storeProfilePhotoData(_ data: Data, for mediaAssetID: UUID) async throws
    func cachedPhoto(_ request: ProfilePhotoRequest) async -> Data?
    func storePhoto(_ data: Data, request: ProfilePhotoRequest) async throws
    func removePhoto(_ request: ProfilePhotoRequest) async throws
    func removeProfilePhotoData(for mediaAssetID: UUID) async throws
    func removeAllProfilePhotoData() async throws
}

nonisolated protocol ProfilePhotoImageProviding: Sendable {
    func profilePhotoData(for mediaAssetID: UUID?, ownerID: UUID?) async -> Data?
}

nonisolated extension ProfilePhotoImageProviding {
    func profilePhotoData(for mediaAssetID: UUID?) async -> Data? {
        await profilePhotoData(for: mediaAssetID, ownerID: nil)
    }
}

nonisolated protocol ProfilePhotoImageCacheClearing: Sendable {
    func clearAll() async
}

nonisolated protocol ProfilePhotoImageInvalidating: Sendable {
    func invalidate(mediaAssetID: UUID) async
}

nonisolated struct ProfilePhotoDownload: Sendable {
    let data: Data
    let statusCode: Int?
}

nonisolated protocol ProfilePhotoDataDownloading: Sendable {
    func download(from url: URL) async throws -> ProfilePhotoDownload
}

nonisolated struct URLSessionProfilePhotoDataDownloader: ProfilePhotoDataDownloading {
    func download(from url: URL) async throws -> ProfilePhotoDownload {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.timeoutInterval = 25
        return try await PaeoniaConvexClient.withDeadline(.seconds(35)) { [request] in
            let (file, response) = try await URLSession.paeonia.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            guard let status = (response as? HTTPURLResponse)?.statusCode else {
                throw URLError(.badServerResponse)
            }
            guard status == 200 else { return ProfilePhotoDownload(data: Data(), statusCode: status) }
            let data = try EncryptedMediaDownload.ciphertext(at: file, limit: MediaFileIdentity.profilePhotoLimit)
            return ProfilePhotoDownload(data: data, statusCode: status)
        }
    }
}

nonisolated enum ProfilePhotoImageProviderFactory {
    static let shared: (any ProfilePhotoImageProviding)? = ProfilePhotoImageService.shared
    static let cacheInvalidator: (any ProfilePhotoImageInvalidating)? = ProfilePhotoImageService.shared
}

/// Nonisolated so the file reads and writes run on the caller's actor instead
/// of the main actor. Cached files belong to a specific reader and relationship.
nonisolated final class FileProfilePhotoImageCache: ProfilePhotoImageCaching {
    private let directoryURL: URL
    private let encryption: PaeoniaEncryption

    init(
        directoryURL: URL = FileProfilePhotoImageCache.defaultDirectoryURL(),
        encryption: PaeoniaEncryption = .shared
    ) {
        self.directoryURL = directoryURL
        self.encryption = encryption
    }

    static func live() -> FileProfilePhotoImageCache {
        FileProfilePhotoImageCache()
    }

    // The protocol is async so other caches can suspend; file access does not.
    // swiftlint:disable async_without_await
    func profilePhotoData(for mediaAssetID: UUID) async -> Data? {
        await profilePhotoData(for: mediaAssetID, ownerID: nil)
    }

    func storeProfilePhotoData(_ data: Data, for mediaAssetID: UUID) async throws {
        guard let request = ProfilePhotoRequest.current(mediaAssetID, ownerID: nil, encryption: encryption)
        else { throw ContentProtectionError.locked }
        try await storePhoto(data, request: request)
    }

    func cachedPhoto(_ request: ProfilePhotoRequest) async -> Data? {
        guard let key = request.cacheKey,
              request == ProfilePhotoRequest.current(request.assetID, ownerID: request.ownerID, encryption: encryption)
        else { return nil }
        let data = try? Data(contentsOf: fileURL(for: key))
        guard request == ProfilePhotoRequest.current(request.assetID, ownerID: request.ownerID, encryption: encryption)
        else { return nil }
        return data
    }

    func storePhoto(_ data: Data, request: ProfilePhotoRequest) async throws {
        guard let key = request.cacheKey,
              request == ProfilePhotoRequest.current(request.assetID, ownerID: request.ownerID, encryption: encryption)
        else { throw ContentProtectionError.revoked }
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true
        )
        var folder = directoryURL
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let file = fileURL(for: key)
        try MediaCacheRotation.publish(key, to: file, encryption: encryption) {
            try data.write(to: file, options: [.atomic, .completeFileProtection])
        }
    }

    func removePhoto(_ request: ProfilePhotoRequest) async throws {
        guard let key = request.cacheKey else { return }
        try FileManager.default.removeItem(at: fileURL(for: key))
    }

    func removeProfilePhotoData(for mediaAssetID: UUID) async throws {
        MediaCacheKey.removeFiles(for: [mediaAssetID], in: directoryURL)
    }

    func removeAllProfilePhotoData() async throws {
        guard FileManager.default.fileExists(atPath: directoryURL.path) else {
            return
        }

        try FileManager.default.removeItem(at: directoryURL)
    }
    // swiftlint:enable async_without_await

    private func fileURL(for key: MediaCacheKey) -> URL {
        directoryURL.appending(path: "\(key.name).jpg")
    }

    static func defaultDirectoryURL() -> URL {
        let baseURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]

        return baseURL
            .appendingPathComponent("ProfilePhotos", isDirectory: true)
    }
}

/// The launch reads saved photos through this, so it never waits on the network.
extension FileProfilePhotoImageCache: ProfilePhotoImageProviding {
    func profilePhotoData(for mediaAssetID: UUID?, ownerID: UUID?) async -> Data? {
        guard let mediaAssetID,
              let request = ProfilePhotoRequest.current(mediaAssetID, ownerID: ownerID, encryption: encryption)
        else { return nil }
        return await cachedPhoto(request)
    }
}

actor ProfilePhotoImageService:
    ProfilePhotoImageProviding,
    ProfilePhotoImageCacheClearing,
    ProfilePhotoImageInvalidating,
    MediaCacheEvicting
{
    nonisolated static let shared: ProfilePhotoImageService? = try? live()

    private let cache: any ProfilePhotoImageCaching
    private let urlProvider: any ProfilePhotoFetching
    private let downloader: any ProfilePhotoDataDownloading
    private var inFlightDownloads: [ProfilePhotoRequest: Task<Data?, Never>] = [:]
    private var invalidatedMediaAssetIDs = Set<UUID>()
    private var cacheReads: [UUID: UUID] = [:]
    /// Avatars try a failed photo again (`ProfilePhotoRetry`), so a failure that
    /// retrying will not fix is remembered and costs no request for a while.
    private var misses = MediaMissLog()
    private var privacyGeneration: UInt64 = 0

    init(
        cache: any ProfilePhotoImageCaching = FileProfilePhotoImageCache.live(),
        urlProvider: any ProfilePhotoFetching,
        downloader: any ProfilePhotoDataDownloading = URLSessionProfilePhotoDataDownloader()
    ) {
        self.cache = cache
        self.urlProvider = urlProvider
        self.downloader = downloader
    }

    nonisolated static func live() throws -> ProfilePhotoImageService {
        try ProfilePhotoImageService(urlProvider: ProfilePhotoURLService.live())
    }

    func profilePhotoData(for mediaAssetID: UUID?, ownerID: UUID?) async -> Data? {
        guard let mediaAssetID, !invalidatedMediaAssetIDs.contains(mediaAssetID),
              let request = urlProvider.request(for: mediaAssetID, ownerID: ownerID) else { return nil }
        let generation = privacyGeneration
        let ticket = UUID()
        cacheReads[ticket] = mediaAssetID
        let cached = await cache.cachedPhoto(request)
        guard cacheReads.removeValue(forKey: ticket) != nil else { return nil }
        if let cached {
            guard isCurrent(request, generation: generation) else { return nil }
            if Self.isDecodableImage(cached) { return cached }
            try? await cache.removePhoto(request)
        }
        guard isCurrent(request, generation: generation), !misses.isRecentMiss(request.cacheID) else { return nil }
        if let download = inFlightDownloads[request] {
            let data = await download.value
            return !download.isCancelled && isCurrent(request, generation: generation) ? data : nil
        }
        let download = Task { await fetchAndCache(request, generation: generation) }
        inFlightDownloads[request] = download
        let data = await download.value
        if inFlightDownloads[request] == download { inFlightDownloads[request] = nil }
        return !download.isCancelled && isCurrent(request, generation: generation) ? data : nil
    }

    private func isCurrent(_ request: ProfilePhotoRequest, generation: UInt64) -> Bool {
        !Task.isCancelled && generation == privacyGeneration && !invalidatedMediaAssetIDs.contains(request.assetID)
            && request == urlProvider.request(for: request.assetID, ownerID: request.ownerID)
    }

    func clearAll() async {
        PaeoniaImageMemoryCache.removeAll()
        privacyGeneration &+= 1
        cacheReads.removeAll()
        misses.removeAll()
        let downloads = Array(inFlightDownloads.values)
        downloads.forEach { $0.cancel() }
        for download in downloads {
            _ = await download.value
        }
        inFlightDownloads.removeAll()
        try? await cache.removeAllProfilePhotoData()
    }

    func invalidate(mediaAssetID: UUID) async {
        invalidatedMediaAssetIDs.insert(mediaAssetID)
        await evict(mediaAssetIDs: [mediaAssetID])
    }

    /// A later request can download an evicted photo again if another screen still references it.
    func evict(mediaAssetIDs: [UUID]) async {
        let ids = Set(mediaAssetIDs)
        cacheReads = cacheReads.filter { !ids.contains($0.value) }
        for request in inFlightDownloads.keys where ids.contains(request.assetID) {
            if let download = inFlightDownloads.removeValue(forKey: request) {
                download.cancel()
                _ = await download.value
            }
        }
        for id in ids {
            PaeoniaImageMemoryCache.remove(mediaAssetID: id)
            try? await cache.removeProfilePhotoData(for: id)
        }
    }

    nonisolated static func isDecodableImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return false
        }

        return CGImageSourceGetType(source) != nil && CGImageSourceGetCount(source) > 0
    }

    private func fetchAndCache(_ request: ProfilePhotoRequest, generation: UInt64) async -> Data? {
        do {
            guard let download = try await urlProvider.fetch(request, using: downloader),
                  isCurrent(request, generation: generation) else { return nil }
            if let status = download.statusCode, status != 200 {
                if MediaMissLog.isLasting(statusCode: status) { misses.record(request.cacheID) }
                return nil
            }
            guard Self.isDecodableImage(download.data) else {
                misses.record(request.cacheID)
                return nil
            }
            try? await cache.storePhoto(download.data, request: request)
            guard isCurrent(request, generation: generation) else {
                try? await cache.removePhoto(request)
                return nil
            }
            return download.data
        } catch {
            if MediaMissLog.isLasting(error) { misses.record(request.cacheID) }
            return nil
        }
    }
}
