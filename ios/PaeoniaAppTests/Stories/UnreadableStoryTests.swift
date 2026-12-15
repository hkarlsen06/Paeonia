import AVFoundation
import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct UnreadableStoryTests {
    @Test func anUnreadableStoryCannotStartPlaybackOrOfferSharingEvenForTheAuthor() {
        let author = UUID()
        let people = StoryPeople(
            currentUserID: author, currentName: "Me", currentPhotoAssetID: nil,
            partnerUserID: UUID(), partnerName: "Partner", partnerPhotoAssetID: nil
        )
        let playback = StoryVideoPlayback()
        var story = Story(id: UUID(), authorUserID: author, mediaAssetID: UUID(), caption: nil, createdAt: .now)
        story.unreadable = true
        for type in [StoryMediaType.image, .video] {
            story.mediaType = type
            #expect(StoryShare.shareable(for: story, people: people) == nil)
            #expect(ThreadChatHeader.story(story, people: people).media == nil)
            playback.load(story)
            #expect(playback.phase == .idle)
            #expect(!playback.isReady(story))
            #expect(playback.player.currentItem == nil)
        }
    }
}
