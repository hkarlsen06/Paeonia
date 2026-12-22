import CoreGraphics
import Foundation

/// The app publishes authenticated previews in the App Group for WidgetKit and
/// removes both the files and their scoped key on a privacy purge.
nonisolated enum WidgetPhotoFiles {
    /// The photo widget's kind, for reloads and the push token lookup.
    static let kind = "PaeoniaPhotoWidget"
    /// The file that makes a photo visible. It is written last.
    static let payloadPath = "Widget/photo.json"
    /// The downsampled JPEGs the payload names.
    static let directory = "Widget/photo"
    /// A small and a large copy, like the drawing widget's previews. The medium widget uses the large one.
    static let sizes: [(name: String, maxPixelSize: Int)] = [("small", 520), ("large", 1_100)]

    /// How many pixels the long side of a `photo` needs to fill a `widget`, both in pixels. Never more
    /// than the photo has. WidgetKit shows nothing when an image is much bigger than the widget.
    static func maxPixelSize(of photo: CGSize, filling widget: CGSize) -> CGFloat {
        guard photo.width > 0, photo.height > 0 else { return 0 }
        let scale = max(widget.width / photo.width, widget.height / photo.height)
        return (max(photo.width, photo.height) * min(scale, 1)).rounded(.up)
    }
}

/// `Widget/photo.json`: the partner's photo the widget shows now.
nonisolated struct WidgetPhotoPayload: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion = Self.currentSchemaVersion
    /// The photo's media asset, so a refresh that finds the same one downloads nothing.
    var mediaAssetID: String
    /// What this person calls the sender, as the server named them.
    var senderName: String?
    var sentAt: Date
    /// Relative paths of the copies, by size name (`WidgetPhotoFiles.sizes`).
    var files: [String: String]

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// The payload on disk, or nil when there is none or it is from another version.
    static func load(in containerURL: URL) -> Self? {
        let url = containerURL.appendingPathComponent(WidgetPhotoFiles.payloadPath)
        guard let data = try? WidgetProjection.read(url, in: containerURL),
              let payload = try? decoder().decode(Self.self, from: data),
              payload.schemaVersion == currentSchemaVersion
        else {
            return nil
        }
        return payload
    }

    /// The path of the copy called `size`, when it is a safe relative path.
    func path(for size: String) -> String? {
        guard let path = files[size], !path.isEmpty, !path.hasPrefix("/"),
              !path.split(separator: "/").contains("..")
        else {
            return nil
        }
        return path
    }
}
