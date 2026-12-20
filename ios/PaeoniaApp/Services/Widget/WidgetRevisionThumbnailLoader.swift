import CoreGraphics
import Foundation

/// Renders small previews of past revisions for the history timeline. Abstracted
/// so the timeline can be tested and previewed without the network.
nonisolated protocol WidgetRevisionThumbnailLoading: Sendable {
    /// PNG data for a revision's thumbnail, or nil if it can't be built. Cached
    /// after the first successful render so re-scrolling is free.
    func thumbnailPNG(for drawing: WidgetDrawingReference, canvasSide: CGFloat) async -> Data?

    /// A full-quality PNG of a revision for saving to the device, rendered larger
    /// than the timeline thumbnail. Not cached: saving is a one-off action.
    func exportPNG(for drawing: WidgetDrawingReference, canvasSide: CGFloat) async -> Data?
}

/// Downloads a revision's payload and rasterizes it into a thumbnail. Loads are
/// lazy (driven per cell), deduped while in flight, and cached by revision, asset and author.
actor WidgetRevisionThumbnailLoader: WidgetRevisionThumbnailLoading {
    private let gateway: any WidgetCanvasGateway
    private let downloader: any WidgetPayloadDownloading
    private let rasterizer = WidgetDrawingRasterizer()
    private let pixelWidth: CGFloat
    private let exportPixelWidth: CGFloat
    private let encryption: PaeoniaEncryption
    private static let maxCachedThumbnails = 64
    private static let maxCachedPayloads = 16
    private var cache: [Key: Data] = [:]
    private var cacheOrder: [Key] = []
    private var payloads: [UUID: Data] = [:]
    private var payloadOrder: [UUID] = []
    private var cacheGeneration: UInt64?
    private var inFlight: [Key: Task<Data?, Never>] = [:]

    private struct Key: Hashable {
        let id: UUID
        let canvasSide: CGFloat
        let generation: UInt64
    }

    init(
        gateway: any WidgetCanvasGateway,
        downloader: any WidgetPayloadDownloading = URLSessionWidgetPayloadDownloader(),
        pixelWidth: CGFloat = 240,
        exportPixelWidth: CGFloat = 1_024,
        encryption: PaeoniaEncryption = .shared
    ) {
        self.gateway = gateway
        self.downloader = downloader
        self.pixelWidth = pixelWidth
        self.exportPixelWidth = exportPixelWidth
        self.encryption = encryption
    }

    private func key(_ drawing: WidgetDrawingReference, side: CGFloat) -> Key? {
        let generation = encryption.accessGeneration
        if generation != cacheGeneration {
            cache.removeAll()
            cacheOrder.removeAll()
            payloads.removeAll()
            payloadOrder.removeAll()
            cacheGeneration = generation
        }
        guard side.isFinite, side > 0,
              let id = drawing.scope?.cacheID(for: drawing.mediaAssetID, encryption: encryption) else { return nil }
        guard generation == encryption.accessGeneration else { return nil }
        return Key(id: id, canvasSide: side, generation: generation)
    }

    func thumbnailPNG(for drawing: WidgetDrawingReference, canvasSide: CGFloat) async -> Data? {
        guard let requested = key(drawing, side: canvasSide) else { return nil }
        if let cached = cache[requested] { return cached }
        let task: Task<Data?, Never>
        if let existing = inFlight[requested] {
            task = existing
        } else {
            task = Task { await self.render(drawing, requested: requested, pixelWidth: pixelWidth) }
            inFlight[requested] = task
        }
        let data = await task.value
        if inFlight[requested] == task { inFlight[requested] = nil }
        guard !Task.isCancelled, requested == key(drawing, side: canvasSide) else { return nil }
        if let data {
            if cache[requested] == nil {
                cacheOrder.append(requested)
                if cacheOrder.count > Self.maxCachedThumbnails {
                    let evicted = cacheOrder.removeFirst()
                    cache.removeValue(forKey: evicted)
                }
            }
            cache[requested] = data
        }
        return data
    }

    func exportPNG(for drawing: WidgetDrawingReference, canvasSide: CGFloat) async -> Data? {
        guard let requested = key(drawing, side: canvasSide) else { return nil }
        let data = await render(drawing, requested: requested, pixelWidth: exportPixelWidth)
        return !Task.isCancelled && requested == key(drawing, side: canvasSide) ? data : nil
    }

    private func render(_ drawing: WidgetDrawingReference, requested: Key, pixelWidth: CGFloat) async -> Data? {
        let canvasSide = requested.canvasSide
        guard !Task.isCancelled, requested == key(drawing, side: canvasSide) else { return nil }
        let payload: Data
        if let cached = payloads[requested.id] {
            payload = cached
        } else {
            guard let bytes = try? await gateway.downloadPayload(drawing, using: downloader),
                  !Task.isCancelled, requested == key(drawing, side: canvasSide) else { return nil }
            // The identifier also binds revision, author, installation, couple and key period.
            if payloads[requested.id] == nil {
                payloadOrder.append(requested.id)
                if payloadOrder.count > Self.maxCachedPayloads {
                    let evicted = payloadOrder.removeFirst()
                    payloads.removeValue(forKey: evicted)
                }
            }
            payloads[requested.id] = bytes
            payload = bytes
        }
        return await rasterizer.renderPNG(
            fromDrawingData: payload,
            canvasSide: max(canvasSide, 1),
            pixelWidth: pixelWidth
        )
    }
}

/// A loader that produces nothing — used as a default for previews and tests that
/// never exercise thumbnail or export rendering.
nonisolated struct NoOpWidgetRevisionThumbnailLoader: WidgetRevisionThumbnailLoading {
    func thumbnailPNG(for drawing: WidgetDrawingReference, canvasSide: CGFloat) -> Data? { nil }
    func exportPNG(for drawing: WidgetDrawingReference, canvasSide: CGFloat) -> Data? { nil }
}
