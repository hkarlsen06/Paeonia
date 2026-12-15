import Foundation
import ImageIO
import UIKit
import WidgetKit

enum PaeoniaWidgetContent: Sendable {
    case placeholder
    case drawing(PaeoniaWidgetDrawingContent)
    case redacted
}

struct PaeoniaWidgetDrawingContent: Sendable {
    let image: UIImage
    let authorName: String?
    let savedAt: Date?
    var accessibilityText: String?
}

enum PaeoniaWidgetStore {
    static let appGroupIdentifier = "group.no.paeonia.app"

    private static let currentPayloadPath = "Widget/current.json"

    /// Shipped MVP privacy policy: only an explicitly normal, current-version
    /// payload with a safe preview path that decodes as an image may show the
    /// saved drawing.
    /// Missing, malformed, future-version, redacted, or incomplete state always
    /// degrades to a neutral placeholder; it never falls back to older content.
    /// `maxPixelSide` is the most pixels the widget can show across the drawing. A preview can be
    /// bigger, and WidgetKit refuses to show an image much bigger than the widget.
    static func loadContent(for family: WidgetFamily, maxPixelSide: CGFloat) -> PaeoniaWidgetContent {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupIdentifier
        ), WidgetProjectionApproval.permitsPreview(
            in: containerURL, defaults: UserDefaults(suiteName: appGroupIdentifier), drawing: true
        ) else {
            return .placeholder
        }

        let payloadURL = containerURL.appendingPathComponent(currentPayloadPath)
        guard let payloadData = try? WidgetProjection.read(payloadURL, in: containerURL),
              let payload = try? payloadDecoder.decode(
                PaeoniaWidgetCurrentPayload.self,
                from: payloadData
              ),
              payload.schemaVersion == 1,
              payload.rendererVersion == 1
        else {
            return .placeholder
        }

        if payload.isRedacted || payload.privacyMode == .redacted {
            return .redacted
        }

        guard !payload.contentHash.isEmpty,
              let previewPath = payload.previewPath(for: family),
              isSafeRelativePath(previewPath)
        else {
            return .placeholder
        }

        // A missing or corrupt image must not fall back to the doodle while the
        // real author and time stay visible, so decode it before choosing content.
        let previewURL = containerURL.appendingPathComponent(previewPath)
        guard let imageData = try? WidgetProjection.read(previewURL, in: containerURL),
              let image = image(from: imageData, maxPixelSide: maxPixelSide) else {
            return .placeholder
        }

        return .drawing(
            PaeoniaWidgetDrawingContent(
                image: image,
                authorName: nil,
                savedAt: payload.createdAt,
                accessibilityText: payload.accessibilityText
            )
        )
    }

    private static func image(from bytes: Data, maxPixelSide: CGFloat) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSide.rounded(.up),
        ]
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else {
            return nil
        }
        return UIImage(cgImage: image)
    }

    private static var payloadDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
    }
}

private struct PaeoniaWidgetCurrentPayload: Decodable {
    let schemaVersion: Int
    let authorName: String?
    let createdAt: Date?
    let renderedAt: Date?
    let rendererVersion: Int
    let privacyMode: PaeoniaWidgetPrivacyMode
    let isRedacted: Bool
    let contentHash: String
    let previews: [String: String]
    let accessibilityText: String?

    func previewPath(for family: WidgetFamily) -> String? {
        switch family {
        case .systemSmall, .systemMedium:
            // The medium widget draws the square at about the small widget's size.
            previews["systemSmall"]
        case .systemLarge:
            previews["systemLarge"]
        default:
            nil
        }
    }
}

private enum PaeoniaWidgetPrivacyMode: String, Decodable {
    case normal
    case redacted
}
