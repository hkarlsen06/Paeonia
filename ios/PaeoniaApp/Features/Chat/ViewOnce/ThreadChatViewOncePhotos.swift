import UIKit

/// Gets the partner's unopened view-once files onto this phone as their cards appear, and keeps
/// each photo decoded in memory, so the viewer shows it without a wait. A photo is dropped when
/// its viewer closes, and all of them go with the chat screen.
@MainActor
final class ThreadChatViewOncePhotos {
    private var images: [UUID: (key: MediaCacheKey, image: UIImage)] = [:]
    private var loading: [UUID: UUID] = [:]

    func key(for message: ThreadChatMessage) -> MediaCacheKey? {
        guard message.viewOnce == .unopened, !message.isDeleted, message.delivery == .sent,
              let attachment = message.attachments?.first, let assetID = attachment.mediaAssetID else { return nil }
        let context = MediaReadContext(.chat, parentID: message.id, authorID: message.senderUserID)
        guard attachment.mediaContext == context else { return nil }
        return (attachment.kind == .video ? context.video : context).cacheKey(for: assetID)
    }

    /// Fetches the message's file into this phone's cache. A photo is also decoded for the viewer.
    func prepare(_ message: ThreadChatMessage) async {
        guard let requested = key(for: message), let attachment = message.attachments?.first else { return }
        if attachment.kind == .video {
            await Self.fetchVideo(attachment)
            return
        }
        guard images[message.id]?.key != requested else { return }
        let ticket = UUID()
        loading[message.id] = ticket
        defer { if loading[message.id] == ticket { loading[message.id] = nil } }
        guard let image = await Self.decodedPhoto(attachment), !Task.isCancelled,
              requested == key(for: message), loading[message.id] == ticket else { return }
        images[message.id] = (requested, image)
    }

    func image(for message: ThreadChatMessage) -> UIImage? {
        guard let cached = images[message.id], cached.key == key(for: message) else { return nil }
        return cached.image
    }

    func forget(_ messageID: UUID) {
        loading[messageID] = nil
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
