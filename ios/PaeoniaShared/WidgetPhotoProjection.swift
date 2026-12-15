import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Only downsampled, authenticated previews reach the shared container. The
/// account key and the full-resolution image remain in the foreground app.
nonisolated struct WidgetPhotoProjection {
    let assetID: UUID
    let sentAt: Date
    let images: [String: Data]

    init(bytes: Data, assetID: UUID, sentAt: Date) throws {
        self.assetID = assetID
        self.sentAt = sentAt
        images = try Dictionary(uniqueKeysWithValues: WidgetPhotoFiles.sizes.map { size in
            (size.name, try Self.downsample(bytes, maxPixelSize: size.maxPixelSize))
        })
    }

    static func isShowing(_ assetID: UUID, in container: URL) -> Bool {
        guard let payload = WidgetPhotoPayload.load(in: container),
              payload.mediaAssetID == assetID.uuidString.lowercased() else { return false }
        return WidgetPhotoFiles.sizes.allSatisfy { size in
            guard let path = payload.path(for: size.name) else { return false }
            return (try? WidgetProjection.read(container.appending(path: path), in: container)) != nil
        }
    }

    /// The caller holds WidgetPayloadFileLock and has rechecked the privacy epoch.
    func publish(in container: URL) throws {
        let directory = container.appending(path: WidgetPhotoFiles.directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let revision = UUID().uuidString.lowercased()
        var files: [String: String] = [:]
        do {
            for (size, bytes) in images {
                let path = "\(WidgetPhotoFiles.directory)/\(size)-\(revision).jpg"
                try WidgetProjection.write(bytes, to: container.appending(path: path), in: container)
                files[size] = path
            }
            let payload = WidgetPhotoPayload(
                mediaAssetID: assetID.uuidString.lowercased(), senderName: nil, sentAt: sentAt, files: files
            )
            let data = try WidgetPhotoPayload.encoder().encode(payload)
            try WidgetProjection.write(data, to: container.appending(path: WidgetPhotoFiles.payloadPath), in: container)
        } catch {
            for path in files.values { try? FileManager.default.removeItem(at: container.appending(path: path)) }
            throw error
        }
        let previous = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for file in previous where !files.values.contains("\(WidgetPhotoFiles.directory)/\(file)") {
            try? FileManager.default.removeItem(at: directory.appending(path: file))
        }
    }

    static func remove(in container: URL) {
        for path in [WidgetPhotoFiles.payloadPath, WidgetPhotoFiles.directory] {
            try? FileManager.default.removeItem(at: container.appending(path: path))
        }
    }

    private static func downsample(_ data: Data, maxPixelSize: Int) throws -> Data {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        let output = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithData(
                output as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
              ) else { throw CocoaError(.fileReadCorruptFile) }
        let quality = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(destination, image, quality)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return output as Data
    }
}
