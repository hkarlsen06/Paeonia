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
    static func shareable(for story: Story, people: StoryPeople) -> PaeoniaShareable? {
        guard let media = story.displayMedia, media.isCurrent else { return nil }
        let mediaAssetID = media.reference.assetID
        let title = String(localized: .shareTitleStory)
        let text = [story.caption, story.accessibilityText]
            .compactMap { $0?.trimmedNonEmpty }
            .joined(separator: "\n\n")
        if media.reference.isVideo {
            return PaeoniaShareable(
                title: title, text: text, allowsSharing: people.isOwn(story),
                makeVideo: {
                    guard media.isCurrent else { return nil }
                    let file = try? await VideoFileCache.shared?.fileURL(for: mediaAssetID, context: media.context)
                    return media.isCurrent ? file : nil
                },
                makeImage: { await poster(of: media) }
            )
        }
        return PaeoniaShareable(title: title, text: text, allowsSharing: people.isOwn(story)) {
            guard media.isCurrent,
                  let data = await MemoryMediaImageProviderFactory.shared?.imageData(
                      for: mediaAssetID, context: media.context
                  ),
                  let photo = await MemoryImageDecoding.downsample(
                      data, maxPixelSize: MemoryImageDecoding.fullScreenMaxPixelSize
                  ),
                  media.isCurrent
            else { return nil }
            return photo.jpegData(compressionQuality: 0.92).map { PaeoniaShareImage(data: $0, format: .jpeg) }
        }
    }

    /// A video's first frame as a JPEG, for the share sheet's preview.
    private static func poster(of media: Story.DisplayMedia) async -> PaeoniaShareImage? {
        guard media.isCurrent, let poster = await VideoPoster.image(
            forMediaAsset: media.reference.assetID, context: media.context,
            maxPixelSize: CGFloat(StoryPhotoView.maxPixelSize)
        ), media.isCurrent else { return nil }
        return poster.jpegData(compressionQuality: 0.9).map { PaeoniaShareImage(data: $0, format: .jpeg) }
    }
}
