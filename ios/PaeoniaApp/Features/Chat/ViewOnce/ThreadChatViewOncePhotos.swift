import UIKit

/// Gets the partner's unopened view-once files onto this phone as their cards appear, and keeps
/// each photo decoded in memory, so the viewer shows it without a wait. A photo is dropped when
/// its viewer closes, and all of them go with the chat screen.
@MainActor
final class ThreadChatViewOncePhotos {
    private var images: [UUID: UIImage] = [:]

    /// Fetches the message's file into this phone's cache. A photo is also decoded for the viewer.
    func prepare(_ message: ThreadChatMessage) async {
        guard let attachment = message.attachments?.first else { return }
        if attachment.kind == .video {
            await Self.fetchVideo(attachment)
            return
        }
        guard images[message.id] == nil, let image = await Self.decodedPhoto(attachment) else { return }
        images[message.id] = image
    }

    func image(for messageID: UUID) -> UIImage? {
        images[messageID]
    }

    func forget(_ messageID: UUID) {
        images[messageID] = nil
    }

    @concurrent
    private nonisolated static func fetchVideo(_ attachment: ThreadChatAttachment) async {
        guard attachment.mediaAssetID != nil else { return }
        // Use `.poster` priority for unopened view-once preloads so they respect the
        // concurrency cap instead of saturating weak cellular links before the user taps.
        _ = try? await ThreadChatAttachmentLayout.videoFile(of: attachment, priority: .poster)
    }

    @concurrent
    private nonisolated static func decodedPhoto(_ attachment: ThreadChatAttachment) async -> UIImage? {
        guard let data = await ThreadChatAttachmentLayout.imageData(of: attachment) else { return nil }
        return await MemoryImageDecoding.downsample(data, maxPixelSize: MemoryImageDecoding.fullScreenMaxPixelSize)
    }
}
