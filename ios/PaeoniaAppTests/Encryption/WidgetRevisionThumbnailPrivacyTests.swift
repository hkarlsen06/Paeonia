import Foundation
import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

@MainActor
struct WidgetRevisionThumbnailPrivacyTests {
    private let pair = EncryptionFixture.Pair()
    private let encryption = PaeoniaEncryption.inMemory()
    private let gateway = SyncGatewaySpy()
    private let downloader = SyncSuspendingDownloaderSpy(data: SyncEnvironment.makeDrawing().dataRepresentation())
    private let drawing: WidgetDrawingReference
    private let loader: WidgetRevisionThumbnailLoader

    init() {
        encryption.install(pair.session(for: pair.alice))
        gateway.signedURL = URL.temporaryDirectory.appending(path: "drawing")
        drawing = WidgetDrawingReference(revisionID: UUID(), mediaAssetID: UUID(), authorUserID: pair.bob.id)
        loader = WidgetRevisionThumbnailLoader(
            gateway: gateway, downloader: downloader, pixelWidth: 64, exportPixelWidth: 256, encryption: encryption
        )
    }

    @Test func onePayloadRendersDifferentThumbnailAndExportSizesUntilLock() async throws {
        let first = Task { await loader.thumbnailPNG(for: drawing, canvasSide: 64) }
        await downloader.waitUntilDownloadStarted()
        await downloader.resume()
        let thumbnail = try #require(await first.value)

        // With no URL available, only the verified payload can supply a larger render.
        gateway.signedURL = nil
        let larger = try #require(await loader.thumbnailPNG(for: drawing, canvasSide: 128))
        let export = try #require(await loader.exportPNG(for: drawing, canvasSide: 128))
        let smallWidth = try #require(UIImage(data: thumbnail)?.cgImage?.width)
        let largeWidth = try #require(UIImage(data: larger)?.cgImage?.width)
        let exportWidth = try #require(UIImage(data: export)?.cgImage?.width)
        #expect(smallWidth < largeWidth)
        #expect(largeWidth < exportWidth)
        #expect(await downloader.downloadCount == 1)

        let other = WidgetDrawingReference(revisionID: UUID(), mediaAssetID: drawing.mediaAssetID,
                                           authorUserID: drawing.authorUserID)
        #expect(await loader.exportPNG(for: other, canvasSide: 128) == nil)
        encryption.lock()
        #expect(await loader.thumbnailPNG(for: drawing, canvasSide: 64) == nil)
        #expect(await loader.exportPNG(for: drawing, canvasSide: 128) == nil)
        encryption.install(pair.session(for: pair.alice))
        #expect(await loader.thumbnailPNG(for: drawing, canvasSide: 64) == nil)
        #expect(await loader.exportPNG(for: drawing, canvasSide: 128) == nil)
        gateway.signedURL = URL.temporaryDirectory.appending(path: "drawing")
        #expect(await loader.thumbnailPNG(for: drawing, canvasSide: 64) != nil)
        #expect(await downloader.downloadCount == 2)
    }

    @Test func aLateThumbnailCannotWarmTheCacheAfterReinstallingTheSameKeys() async {
        let previous = Task { await loader.thumbnailPNG(for: drawing, canvasSide: 64) }
        await downloader.waitUntilDownloadStarted()
        // No cache lookup runs while locked. Only the access generation distinguishes these reads.
        encryption.lock()
        encryption.install(pair.session(for: pair.alice))
        await downloader.resume()

        #expect(await previous.value == nil)
        #expect(await loader.exportPNG(for: drawing, canvasSide: 128) != nil)
        #expect(await downloader.downloadCount == 2)
        #expect(await loader.thumbnailPNG(for: drawing, canvasSide: 64) != nil)
        #expect(await downloader.downloadCount == 2)
    }

    @Test func aNewReaderCanRenderWhileThePreviousReadersExportIsStillInFlight() async {
        let previous = Task { await loader.exportPNG(for: drawing, canvasSide: 128) }
        await downloader.waitUntilDownloadStarted()
        // Both accounts may read this revision. The new reader needs a separate download.
        encryption.install(pair.session(for: pair.bob))
        let current = await loader.thumbnailPNG(for: drawing, canvasSide: 64)
        await downloader.resume()

        #expect(await previous.value == nil)
        #expect(current != nil)
        #expect(await downloader.downloadCount == 2)
        #expect(await loader.exportPNG(for: drawing, canvasSide: 128) != nil)
        #expect(await downloader.downloadCount == 2)
    }
}
