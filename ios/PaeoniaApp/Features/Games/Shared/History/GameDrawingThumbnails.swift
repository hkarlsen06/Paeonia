import PencilKit
import Synchronization
import UIKit

/// Transparent pictures of the canonical canvas, drawn once for the history grids.
nonisolated enum GameDrawingThumbnails {
    static let side: CGFloat = 240
    private static let scale: CGFloat = 2
    private static let renderer = Renderer()

    private struct Cache {
        let images = NSCache<NSString, UIImage>()
        var generation = 0

        init() {
            images.totalCostLimit = 48 * 1_024 * 1_024
        }
    }

    private static let cache = Mutex(Cache())

    static func cachedImage(for mediaAssetID: UUID) -> UIImage? {
        cache.withLock { $0.images.object(forKey: mediaAssetID.uuidString as NSString) }
    }

    /// Invalidate pending work as well as the pictures already in memory.
    static func removeAll() {
        cache.withLock {
            $0.generation += 1
            $0.images.removeAllObjects()
        }
    }

    static func thumbnail(for id: UUID, load: () async -> Data?) async -> UIImage? {
        let generation = cache.withLock { $0.generation }
        if let cached = cachedImage(for: id) { return cached }
        guard !Task.isCancelled, let data = await load() else { return nil }
        return await renderer.render(data, id: id, generation: generation)
    }

    /// PencilKit waits synchronously for its Metal textures. Rendering a whole grid
    /// on the cooperative pool can leave no worker to finish loading those textures.
    private actor Renderer {
        private let queue = DispatchSerialQueue(
            label: "no.paeonia.app.gameThumbnails", qos: .userInitiated, autoreleaseFrequency: .workItem
        )

        nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

        func render(_ data: Data, id: UUID, generation: Int) -> UIImage? {
            guard !Task.isCancelled, cache.withLock({ $0.generation == generation }) else { return nil }
            // Another cell may have finished the same picture while we waited.
            if let cached = cachedImage(for: id) { return cached }
            guard let drawing = try? PKDrawing(data: data) else { return nil }
            let canvas = GameCanvas.canonicalSide
            var image: UIImage?
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                image = drawing.image(
                    from: CGRect(x: 0, y: 0, width: canvas, height: canvas),
                    scale: scale * side / canvas
                )
            }
            guard let image, !Task.isCancelled else { return nil }
            let cost = image.cgImage.map { $0.width * $0.height * 4 } ?? 0
            return cache.withLock {
                guard $0.generation == generation else { return nil }
                $0.images.setObject(image, forKey: id.uuidString as NSString, cost: cost)
                return image
            }
        }
    }
}
