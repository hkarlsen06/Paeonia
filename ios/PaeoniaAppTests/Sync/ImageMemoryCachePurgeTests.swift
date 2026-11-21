import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// A picture that started loading before a privacy purge finishes after it, and must not
/// go back into the memory caches the purge emptied.
struct ImageMemoryCachePurgeTests {
    @Test func aChatPhotoDecodedAcrossAPurgeIsNotKept() async throws {
        let key = "chat-\(UUID().uuidString)"
        let generation = PaeoniaImageMemoryCache.generation
        PaeoniaImageMemoryCache.removeAll()

        let decoded = await ThreadChatAttachmentLayout.decodeAndCache(Self.png, key: key, generation: generation)

        try #require(decoded != nil)
        #expect(PaeoniaImageMemoryCache.image(forKey: key) == nil)
    }

    @Test func aMemoryPhotoDecodedAcrossAPurgeIsNotKept() async throws {
        let mediaAssetID = UUID()
        let generation = MemoryImageDecoding.generation
        MemoryImageDecoding.removeAll()
        let decoded = try #require(await MemoryImageDecoding.downsample(Self.png, maxPixelSize: 64))

        MemoryImageDecoding.store(decoded, for: mediaAssetID, maxPixelSize: 64, generation: generation)

        #expect(MemoryImageDecoding.cachedImage(for: mediaAssetID, maxPixelSize: 64) == nil)
    }

    /// A valid 1x1 PNG.
    private static let png = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA"
            + "60e6kgAAAABJRU5ErkJggg=="
    ) ?? Data()
}

/// A picture from the partner or the server never decodes at the pixel size its file names.
struct MemoryImageDecodingBoundsTests {
    @Test func aLargePhotoDecodesNoLargerThanAsked() async throws {
        let png = try #require(Self.png(width: 4_000, height: 3_000))

        let image = try #require(await MemoryImageDecoding.downsample(png, maxPixelSize: 1_024))

        let cgImage = try #require(image.cgImage)
        #expect(max(cgImage.width, cgImage.height) == 1_024)
        #expect(cgImage.height == 768)
    }

    /// A 35-byte GIF that names a canvas of 60,000 by 60,000 pixels.
    @Test func aFileThatClaimsHugeDimensionsIsRefused() async throws {
        let gif = try #require(Data(base64Encoded: "R0lGODlhYOpg6oAAAAAAAP///ywAAAAAAQABAAACAkQBADs="))

        #expect(await MemoryImageDecoding.downsample(gif, maxPixelSize: 1_024) == nil)
        #expect(!MemoryImageDecoding.playsAnimated(gif))
    }

    private static func png(width: Int, height: Int) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.pngData { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        }
    }
}
