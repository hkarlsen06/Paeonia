import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PaeoniaApp

struct WidgetPhotoProjectionTests {
    @Test func appPublishesOnlyEncryptedDownsampledImagesAndDeletesStaleOnes() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? WidgetProjectionKeychain.previews(in: root).remove()
            try? FileManager.default.removeItem(at: root)
        }
        let id = UUID()
        let image = try Self.image()
        let projection = try WidgetPhotoProjection(bytes: image, assetID: id, sentAt: .now)
        try projection.publish(in: root)
        let payload = try #require(WidgetPhotoPayload.load(in: root))
        #expect(payload.senderName == nil)
        #expect(WidgetPhotoProjection.isShowing(id, in: root))
        #expect(!WidgetPhotoProjection.isShowing(UUID(), in: root))
        let header = try Data(contentsOf: root.appending(path: WidgetPhotoFiles.payloadPath))
        #expect(!header.contains(Data(id.uuidString.lowercased().utf8)))
        for size in WidgetPhotoFiles.sizes {
            let path = try #require(payload.path(for: size.name))
            let url = root.appending(path: path)
            let bytes = try Data(contentsOf: url)
            let undecodable = CGImageSourceCreateWithData(bytes as CFData, nil)
            #expect(undecodable.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } == nil)
            let jpeg = try WidgetProjection.read(url, in: root)
            let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == size.maxPixelSize)
        }
        let first = try #require(payload.path(for: "small"))
        try Data([1, 2, 3]).write(to: root.appending(path: first))
        #expect(!WidgetPhotoProjection.isShowing(id, in: root))
        WidgetPhotoProjection.remove(in: root)
        #expect(WidgetPhotoPayload.load(in: root) == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: first).path))
        #expect(throws: (any Error).self) {
            try WidgetPhotoProjection(bytes: Data("invalid".utf8), assetID: id, sentAt: .now)
        }
    }

    /// The limits WidgetKit logged for an 11-inch iPad's small and medium widgets (issue #22).
    @Test(arguments: [
        (widget: CGSize(width: 310, height: 310), limit: 682.0 * 620, copy: 520.0),
        (widget: CGSize(width: 684, height: 310), limit: 1_504.4 * 620, copy: 1_100.0)
    ])
    func aPhotoFillsTheWidgetWithinWhatWidgetKitAccepts(widget: CGSize, limit: Double, copy: Double) {
        for aspect in [0.25, 0.5, 9.0 / 16, 0.75, 1, 4.0 / 3, 16.0 / 9, 3] {
            let photo = CGSize(width: copy * min(aspect, 1), height: copy / max(aspect, 1))
            let side = WidgetPhotoFiles.maxPixelSize(of: photo, filling: widget)
            let shown = CGSize(width: side * min(aspect, 1), height: side / max(aspect, 1))
            #expect(shown.width * shown.height <= limit)
            // As sharp as the widget can show it, unless the copy itself has fewer pixels.
            #expect(side == copy || (shown.width >= widget.width - 1 && shown.height >= widget.height - 1))
        }
    }

    private static func image() throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 1_200, height: 610, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.fill(CGRect(x: 0, y: 0, width: 1_200, height: 610))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil
        ))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
