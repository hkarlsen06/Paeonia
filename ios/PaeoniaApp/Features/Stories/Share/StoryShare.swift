import SwiftUI
import UIKit

/// What the share sheet offers for a story: the photo or the video file as it was posted.
/// Its words are part of the picture.
///
/// A story is a small check-in that one partner makes for the other, so only its
/// author can send it on. The partner can save it to their own Photos, like a
/// photo in the chat, but the share sheet is not offered, because that would pass
/// the author's photo to other people in one tap.
enum StoryShare {
    static func shareable(for story: Story, people: StoryPeople) -> PaeoniaShareable {
        let mediaAssetID = story.mediaAssetID
        let title = String(localized: .shareTitleStory)
        let text = [story.caption, story.accessibilityText]
            .compactMap { $0?.trimmedNonEmpty }
            .joined(separator: "\n\n")
        if story.isVideo {
            return PaeoniaShareable(
                title: title, text: text, allowsSharing: people.isOwn(story),
                makeVideo: { try? await VideoFileCache.shared?.fileURL(for: mediaAssetID) },
                makeImage: { await poster(of: mediaAssetID) }
            )
        }
        return PaeoniaShareable(title: title, text: text, allowsSharing: people.isOwn(story)) {
            guard let data = await MemoryMediaImageProviderFactory.shared?.imageData(for: mediaAssetID),
                  let photo = await MemoryImageDecoding.downsample(
                      data, maxPixelSize: MemoryImageDecoding.fullScreenMaxPixelSize
                  )
            else { return nil }
            return photo.jpegData(compressionQuality: 0.92).map { PaeoniaShareImage(data: $0, format: .jpeg) }
        }
    }

    /// A video's first frame as a JPEG, for the share sheet's preview.
    private static func poster(of mediaAssetID: UUID) async -> PaeoniaShareImage? {
        guard let poster = await VideoPoster.image(
            forMediaAsset: mediaAssetID, maxPixelSize: CGFloat(StoryPhotoView.maxPixelSize)
        ) else { return nil }
        return poster.jpegData(compressionQuality: 0.9).map { PaeoniaShareImage(data: $0, format: .jpeg) }
    }
}
