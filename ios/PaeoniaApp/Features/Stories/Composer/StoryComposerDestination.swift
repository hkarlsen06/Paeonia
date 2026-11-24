import Foundation

/// Where the story camera and editor send what they make: a story (`StoriesViewModel`), or a
/// photo or video to view once in a chat (`ThreadChatViewOnceDestination`).
protocol StoryComposerDestination: AnyObject {
    /// True while a send is being saved. The composer stays open and its controls wait.
    var isPosting: Bool { get }
    /// What the composer opens with, such as a refused story to try again. Taken once.
    func takeComposerDraft() -> StoryDraft?
    /// The line above Share, or nil when there is nothing to explain.
    func explainer(partnerName: String) -> LocalizedStringResource?
    func shareLabel(partnerName: String) -> LocalizedStringResource
    /// The question before the photo or video is thrown away.
    var discardTitle: LocalizedStringResource { get }
    /// Returns true once the queue holds it. The composer then closes. On false the composer
    /// keeps the media, and the destination has said what went wrong.
    func post(_ media: StoryPostMedia, caption: String, accessibilityText: String) async -> Bool
}

extension StoriesViewModel: StoryComposerDestination {
    /// The first time, it explains that a story shows on Home for a day and then stays in Memories.
    func explainer(partnerName: String) -> LocalizedStringResource? {
        hasPostedBefore ? nil : .storiesComposerExplainer(partnerName)
    }

    func shareLabel(partnerName: String) -> LocalizedStringResource {
        .storiesComposerShare(partnerName)
    }

    var discardTitle: LocalizedStringResource { .storiesComposerDiscardTitle }
}
