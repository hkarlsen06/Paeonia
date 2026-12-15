import Foundation
import Observation

/// The replies to the story on screen. It holds the story's chat, the shared chat that
/// memory comments and question chats also use.
@Observable
final class StoryReplies {
    private(set) var chat: ThreadChatViewModel?
    struct Target: Equatable {
        let id: UUID
        let media: Story.DisplayMedia?
    }

    private var target: Target?
    private var privacySession = UUID()

    func clearForPrivacy() {
        privacySession = UUID()
        target = nil
        chat = nil
    }

    /// Opens the chat of `story` from this phone's copy. Does nothing for the story already open.
    /// A story still sending gets no chat, because a reply would name a story the server does
    /// not have.
    func load(for story: Story, header: ThreadChatHeader, context: ThreadChatContext) async {
        guard context.isAvailable, !story.isSending else {
            target = nil
            chat = nil
            return
        }
        let requested = Target(id: story.id, media: story.displayMedia)
        guard target != requested || chat == nil else { return }
        target = requested
        chat = nil
        let session = privacySession
        let loaded = await context.makeViewModel(subject: .story(story.id), header: header)
        guard !Task.isCancelled, target == requested, privacySession == session else { return }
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
            media: story.media, mediaContext: story.mediaContext
        )
    }
}
