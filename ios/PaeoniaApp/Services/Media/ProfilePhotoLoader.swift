import UIKit

/// The one path a profile photo takes from its asset id to a decoded picture, for the
/// avatar and the You tab's icon.
enum ProfilePhotoLoader {
    /// Covers every avatar surface (up to ~106pt @3x) at ~0.4 MB RGBA instead of ~9.8 MB at 1568px.
    nonisolated static let avatarMaxPixelSize = 320

    /// The photo's decoded picture, from `PaeoniaImageMemoryCache` or loaded and kept there.
    /// Tries again after a failed download until the calling task is cancelled, then
    /// returns nil. Without an asset id only a custom provider has a photo, such as an
    /// invite preview's link, and it gets one try.
    static func load(
        assetID: UUID?, ownerID: UUID? = nil, provider: any ProfilePhotoImageProviding
    ) async -> UIImage? {
        let context = MediaReadContext(.profile, parentID: ownerID, authorID: ownerID)
        let key = assetID.flatMap { context.cacheKey(for: $0) }
        let generation = PaeoniaImageMemoryCache.generation
        // The bytes behind an asset id never change, and the key holds the reader's session, so a
        // kept picture needs no second read. A cancelled load must still return nil.
        if let key, !Task.isCancelled, let kept = PaeoniaImageMemoryCache.image(forKey: key.name) {
            return kept
        }
        let load = { () async -> UIImage? in
            guard let data = await provider.profilePhotoData(for: assetID, ownerID: ownerID) else {
                return nil
            }
            // One decoded copy serves every avatar size, from this asset's cache entry.
            return await MemoryImageDecoding.downsample(
                data, maxPixelSize: Self.avatarMaxPixelSize
            )
        }
        let image = if assetID == nil {
            await load()
        } else {
            await ProfilePhotoRetry.load(load)
        }
        guard let image, !Task.isCancelled else {
            return nil
        }

        if let assetID {
            guard key == context.cacheKey(for: assetID) else { return nil }
            if let key { PaeoniaImageMemoryCache.store(image, forKey: key.name, generation: generation) }
        }
        return image
    }
}
