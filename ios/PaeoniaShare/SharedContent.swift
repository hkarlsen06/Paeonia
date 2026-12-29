import AVFoundation
import ImageIO
import Observation
import UIKit
import UniformTypeIdentifiers

/// What the other app shares.
struct SharedContent {
    var media: [SharedMedia] = []
    /// A link, with its title over it when the other app gives one, or a text. Nothing is fetched from the page.
    /// With photos and videos it is a link or nothing, because the texts some apps send along say what the picture is.
    var text: String?

    /// As long as a message in a chat can be.
    static let longestText = 4_000

    /// iOS lets people pick far more than anyone sends at once. The menu lists Paeonia for all of them, so the
    /// person is told why instead of not finding it.
    static let mostMedia = 20

    /// Nil when there is nothing to send.
    static func read(_ items: [NSExtensionItem]) async -> SharedContent? {
        var media: [SharedMedia] = []
        var others: [NSItemProvider] = []
        for provider in items.flatMap({ $0.attachments ?? [] }) {
            if let item = SharedMedia(provider) { media.append(item) } else { others.append(provider) }
        }
        let title = title(of: items)
        if let link = await link(in: others, title: title) { return SharedContent(media: media, text: link) }
        if !media.isEmpty { return SharedContent(media: media) }
        for provider in others where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = await provider.text() { return SharedContent(text: text) }
        }
        return title.isEmpty ? nil : SharedContent(text: title)
    }

    private static func title(of items: [NSExtensionItem]) -> String {
        let title = items.lazy.compactMap { ($0.attributedTitle ?? $0.attributedContentText)?.string }.first ?? ""
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func link(in providers: [NSItemProvider], title: String) async -> String? {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            guard let url = await provider.link() else { continue }
            let isPlain = title.isEmpty || title.contains(url.absoluteString)
            return isPlain ? (title.isEmpty ? url.absoluteString : title) : "\(title)\n\(url.absoluteString)"
        }
        return nil
    }

    /// iOS puts a copy of some files in the extension's own temporary folder and deletes it after use. When iOS
    /// closes the share menu in the middle it can't, so the next one does.
    static func removeLeftovers(now: Date = .now) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files {
            let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            // Another share menu may be open beside this one.
            guard changed.map({ $0 < now.addingTimeInterval(-600) }) ?? true else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// One photo or video, still with the other app.
@Observable
final class SharedMedia: Identifiable {
    enum State {
        case loading, ready, unreadable
        /// A GIF that a chat can't hold.
        case tooBig
    }

    let id = UUID()
    let isVideo: Bool
    private(set) var state = State.loading
    private(set) var picture: CGImage?
    private(set) var durationMs = 0
    @ObservationIgnored let provider: NSItemProvider

    /// A Live Photo is its photo, because iOS lists that first.
    init?(_ provider: NSItemProvider) {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            isVideo = false
        } else if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
            isVideo = true
        } else {
            return nil
        }
        self.provider = provider
    }

    func fits(_ limit: SharedParcel.VideoLimit) -> Bool {
        durationMs <= limit.rawValue + VideoTranscoder.durationToleranceMs
    }

    /// A small picture and, for a video, how long it is.
    func look() async {
        do {
            if isVideo {
                let look = try await provider.withFile(.movie) { try await Self.look(atVideo: $0) }
                (picture, durationMs) = (look.picture, look.durationMs)
            } else {
                let look = try await provider.withFile(.image) { file in
                    let source = if let unarchived = try HandedPicture.unarchived(file) {
                        CGImageSourceCreateWithData(unarchived as CFData, nil)
                    } else {
                        CGImageSourceCreateWithURL(file as CFURL, nil)
                    }
                    guard let source, let picture = Self.small(source) else { throw CocoaError(.fileReadCorruptFile) }
                    let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    return (picture: picture, isTooBig: Self.isTooBigGIF(source, bytes: bytes))
                }
                picture = look.picture
                guard !look.isTooBig else {
                    state = .tooBig
                    return
                }
            }
            state = .ready
        } catch {
            state = .unreadable
        }
    }

    /// The chat's own limits (`ImageCompressor.maxAnimatedGIFBytes`, `EncryptedMediaMetadata.canDecode`). A GIF that
    /// doesn't move is an ordinary picture.
    nonisolated private static func isTooBigGIF(_ source: CGImageSource, bytes: Int) -> Bool {
        let frames = CGImageSourceGetCount(source)
        guard CGImageSourceGetType(source) == UTType.gif.identifier as CFString, frames > 1 else { return false }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        return bytes > 8_000_000 || frames > 512 || width * height * frames > 100_000_000
    }

    /// ImageIO makes the small one without opening the whole picture.
    nonisolated private static func small(_ source: CGImageSource?) -> CGImage? {
        source.flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 300,
            ] as CFDictionary)
        }
    }

    nonisolated private static func look(atVideo file: URL) async throws -> (picture: CGImage?, durationMs: Int) {
        let asset = AVURLAsset(url: file)
        let duration = try await asset.load(.duration)
        guard duration.isNumeric else { throw VideoTranscodeError.unreadable }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 300, height: 300)
        return (try? await generator.image(at: .zero).image, Int((duration.seconds * 1_000).rounded()))
    }
}
