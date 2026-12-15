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
