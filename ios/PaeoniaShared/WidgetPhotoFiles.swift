import Foundation

/// Where the photo widget keeps the partner's photo in the App Group container. The widget
/// extension writes the files, and the app reloads the widget and removes the files in every
/// privacy purge (`WidgetPreviewFiles.removeWidgetVisibleFiles`).
nonisolated enum WidgetPhotoFiles {
    /// The photo widget's kind, for reloads and the push token lookup.
    static let kind = "PaeoniaPhotoWidget"
    /// The file that makes a photo visible. It is written last.
    static let payloadPath = "Widget/photo.json"
    /// The downsampled JPEGs the payload names.
    static let directory = "Widget/photo"
    /// A small and a large copy, like the drawing widget's previews. The medium widget uses the large one.
    static let sizes: [(name: String, maxPixelSize: Int)] = [("small", 520), ("large", 1_100)]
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
        guard let data = try? Data(contentsOf: containerURL.appendingPathComponent(WidgetPhotoFiles.payloadPath)),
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
