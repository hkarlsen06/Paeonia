import UIKit

/// The one path a profile photo takes from its asset id to a decoded picture, for the
/// avatar and the You tab's icon.
enum ProfilePhotoLoader {
    /// The photo's decoded picture, kept in `PaeoniaImageMemoryCache` for the next view.
    /// Tries again after a failed download until the calling task is cancelled, then
    /// returns nil. Without an asset id only a custom provider has a photo, such as an
    /// invite preview's link, and it gets one try.
    static func load(assetID: UUID?, provider: any ProfilePhotoImageProviding) async -> UIImage? {
        let generation = PaeoniaImageMemoryCache.generation
        let load = { () async -> UIImage? in
            guard let data = await provider.profilePhotoData(for: assetID) else {
                return nil
            }
            // One decoded copy serves every avatar size, from this asset's cache entry.
            return await MemoryImageDecoding.downsample(
                data, maxPixelSize: MemoryImageDecoding.uploadedPhotoMaxPixelSize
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
            PaeoniaImageMemoryCache.store(image, for: assetID, generation: generation)
        }
        return image
    }
}
