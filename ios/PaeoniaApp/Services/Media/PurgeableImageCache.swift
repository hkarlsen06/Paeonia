import UIKit

/// Decoded images kept in memory, which a privacy purge empties for good. A decode that
/// started before the purge finishes after it, so a writer reads `generation` before it
/// starts loading and `store` refuses its image once a purge ran since.
nonisolated final class PurgeableImageCache: @unchecked Sendable {
    /// Read before loading an image, and handed to `store` with it.
    struct Generation: Equatable, Sendable {
        fileprivate let count: Int
        fileprivate let access: UInt64
    }

    // NSCache is thread safe. `lock` guards `purges`, and holds while a store checks it
    // and while a purge empties the cache, so no store lands between the two.
    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private let encryption: PaeoniaEncryption
    private var purges = 0
    /// NSCache retains each key only while its image exists.
    private let keys = NSHashTable<NSString>.weakObjects()

    init(totalCostLimit: Int = 64 * 1_024 * 1_024, encryption: PaeoniaEncryption = .shared) {
        self.encryption = encryption
        cache.totalCostLimit = totalCostLimit
    }

    var generation: Generation {
        lock.withLock { Generation(count: purges, access: encryption.accessGeneration) }
    }

    func image(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, forKey key: String, generation: Generation) {
        // Cost is the decoded size in bytes, which is what the limit counts.
        let cost = image.cgImage.map { $0.width * $0.height * 4 } ?? 0
        lock.withLock {
            guard generation.count == purges, generation.access == encryption.accessGeneration else { return }
            let name = key as NSString
            cache.setObject(image, forKey: name, cost: cost)
            keys.add(name)
        }
    }

    func remove(forKey key: String) {
        cache.removeObject(forKey: key as NSString)
    }

    func removeVariants(of asset: UUID) {
        lock.withLock {
            let id = asset.encryptionID
            for key in keys.allObjects where key.lowercased.contains(id) {
                cache.removeObject(forKey: key)
            }
        }
    }

    /// Photo and poster keys may have a chat prefix or a pixel-size suffix.
    /// Leave local, still-sending previews and unrelated accounts alone.
    func removeObsolete(for scope: MediaCacheScope) {
        lock.withLock {
            guard let current = try? encryption.requireIdentity(), MediaCacheScope(current) == scope else { return }
            let owner = "." + scope.owner.encryptionID + "."
            let retained = "." + scope.suffix
            for key in keys.allObjects where key.contains(owner) && !key.contains(retained) {
                cache.removeObject(forKey: key)
            }
        }
    }

    func removeAll() {
        lock.withLock {
            purges &+= 1
            cache.removeAllObjects()
            keys.removeAllObjects()
        }
    }
}
