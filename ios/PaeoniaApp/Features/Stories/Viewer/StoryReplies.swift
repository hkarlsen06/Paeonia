import Foundation
import Observation

/// The replies to the story on screen. It holds the story's chat, the shared chat that
/// memory comments and question chats also use.
@Observable
final class StoryReplies {
    private(set) var chat: ThreadChatViewModel?
    private var storyID: UUID?
    private var privacySession = UUID()

    func clearForPrivacy() {
        privacySession = UUID()
        storyID = nil
        chat = nil
    }

    /// Opens the chat of `story` from this phone's copy. Does nothing for the story already open.
    /// A story still sending gets no chat, because a reply would name a story the server does
    /// not have.
    func load(for story: Story, header: ThreadChatHeader, context: ThreadChatContext) async {
        guard context.isAvailable, !story.isSending else {
            storyID = nil
            chat = nil
            return
        }
        guard story.id != storyID || chat == nil else { return }
        storyID = story.id
        chat = nil
        let session = privacySession
        let loaded = await context.makeViewModel(subject: .story(story.id), header: header)
        guard !Task.isCancelled, storyID == story.id, privacySession == session else { return }
        chat = loaded
    }
}

extension ThreadChatHeader {
    /// The card at the top of a story's replies, so the conversation shows which story it is about.
    static func story(_ story: Story, people: StoryPeople) -> ThreadChatHeader {
        ThreadChatHeader(
            eyebrow: people.isOwn(story)
                ? String(localized: .chatHeaderYourStory)
                : String(localized: .chatHeaderStory(people.partnerName)),
            title: story.caption ?? "",
            detail: story.createdAt.formatted(date: .abbreviated, time: .shortened),
            media: story.media
        )
    }
}
