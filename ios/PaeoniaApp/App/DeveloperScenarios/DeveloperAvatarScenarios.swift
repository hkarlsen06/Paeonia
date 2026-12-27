#if DEBUG
import SwiftUI
import UIKit

nonisolated extension DeveloperScenario {
    static let avatarStoriesNew = DeveloperScenario(
        "avatar-stories-new", "Avatars, new story",
        "Decorations, your story and plus, an unseen partner story", .localFlows
    ) { _ in DeveloperLocalFlowHost(seed: .paired, homeLaunch: .duringReveal, avatarStories: .unseen) }
    static let avatarStoriesSeen = DeveloperScenario(
        "avatar-stories-seen", "Avatars, seen story", "Decorations with an already viewed partner story", .localFlows
    ) { _ in DeveloperLocalFlowHost(seed: .paired, homeLaunch: .duringReveal, avatarStories: .seen) }
    static let avatarStoriesEmpty = DeveloperScenario(
        "avatar-stories-empty", "Avatars, no partner story", "Decorations without a partner story", .localFlows
    ) { _ in DeveloperLocalFlowHost(seed: .paired, homeLaunch: .duringReveal, avatarStories: .noStory) }
    static let storyViewerPartner = DeveloperScenario(
        "story-viewer-partner", "Stories · Robin's story",
        "Robin's story open full screen. Swipe up for its chat. `-paeonia-scenario-partner-here YES` adds the avatar",
        .localFlows
    ) { _ in storyViewer(DeveloperAvatarFixture.partnerStoryID) }
    static let storyViewerPartnerChat = DeveloperScenario(
        "story-viewer-partner-chat", "Stories · Robin's story with its chat", "The chat open under Robin's story",
        .localFlows
    ) { _ in storyViewer(DeveloperAvatarFixture.partnerStoryID, showsReplies: true) }
    static let storyViewerOwn = DeveloperScenario(
        "story-viewer-own", "Stories · your story", "Your own story open full screen, not seen yet", .localFlows
    ) { _ in storyViewer(DeveloperAvatarFixture.ownStoryID) }
    static let storyViewerOwnReplies = DeveloperScenario(
        "story-viewer-own-replies", "Stories · your story with replies", "A reply from Robin you have read",
        .localFlows
    ) { _ in storyViewer(DeveloperAvatarFixture.ownStoryID, chat: DeveloperStoryChatGateway(isRead: true)) }
    static let storyViewerOwnUnread = DeveloperScenario(
        "story-viewer-own-unread", "Stories · your story with a new reply", "A reply from Robin you haven't read",
        .localFlows
    ) { _ in storyViewer(DeveloperAvatarFixture.ownStoryID, chat: DeveloperStoryChatGateway(isRead: false)) }

    @MainActor
    private static func storyViewer(
        _ storyID: UUID, showsReplies: Bool = false, chat: DeveloperStoryChatGateway? = nil
    ) -> DeveloperLocalFlowHost {
        let replies = showsReplies ? "&replies=1" : ""
        return DeveloperLocalFlowHost(
            seed: .paired, launchLink: "paeonia://stories/story?storyId=\(storyID.uuidString)\(replies)",
            avatarStories: .unseen,
            // `-paeonia-scenario-partner-here YES` has Robin in the app, with the avatar over the story.
            presence: UserDefaults.standard.bool(forKey: "paeonia-scenario-partner-here")
                ? DeveloperPresenceFixture.model(partner: .at(.tab(.us))) : nil,
            storyChat: chat)
    }
}

enum DeveloperAvatarFixture {
    nonisolated static func decoration(for person: String, default fallback: AvatarDecoration) -> AvatarDecoration {
        let value = UserDefaults.standard.string(forKey: "avatar-frame-\(person)") ?? ""
        return AvatarDecoration(rawValue: value) ?? fallback
    }

    nonisolated static let ownPhoto = UUID(uuidString: "1e61a671-473d-421a-a881-420e6f148003") ?? UUID()
    nonisolated static let partnerPhoto = UUID(uuidString: "1e61a671-473d-421a-a881-420e6f148001") ?? UUID()
    nonisolated static let storyPhoto = UUID(uuidString: "1e61a671-473d-421a-a881-420e6f148002") ?? UUID()
    nonisolated static let ownStoryID = UUID(uuidString: "1e61a671-473d-421a-a881-420e6f148004") ?? UUID()
    nonisolated static let partnerStoryID = UUID(uuidString: "1e61a671-473d-421a-a881-420e6f148005") ?? UUID()

    static func storyDependencies(_ state: StoryRingState)
        -> (viewModel: StoriesViewModel, cache: DeveloperAvatarStoriesCache) {
        let now = Date()
        var stories = [Story(
            id: ownStoryID, authorUserID: DeveloperScenarioFixture.currentUserID,
            mediaAssetID: storyPhoto, caption: "A little moment from today", createdAt: now,
            seenAt: nil, mediaType: .image
        )]
        if state != .noStory {
            stories.append(Story(
                id: partnerStoryID, authorUserID: DeveloperScenarioFixture.partnerUserID,
                mediaAssetID: storyPhoto, caption: "Wish you were here", createdAt: now,
                seenAt: state == .seen ? now : nil, mediaType: .image
            ))
        }
        let snapshot = StoriesSnapshot(stories: stories, notes: [
            StoryNote(userID: DeveloperScenarioFixture.partnerUserID, text: "Thinking of you", createdAt: now)
        ])
        let defaults = UserDefaults(suiteName: "avatar-scenario-\(UUID().uuidString)") ?? .standard
        let cache = DeveloperAvatarStoriesCache(snapshot)
        let viewModel = StoriesViewModel(
            cache: cache, gateway: DeveloperAvatarStoriesGateway(),
            pendingOperationStore: InMemoryPendingSyncOperationRepository(),
            operationProvider: DeveloperScenarioOperationProvider(), defaults: defaults
        )
        return (viewModel, cache)
    }

    nonisolated static func photoData(for mediaAssetID: UUID?) -> Data? {
        let resource: (name: String, fileExtension: String)
        switch mediaAssetID {
        case ownPhoto: resource = ("scenario-memory-avatar-alex", "webp")
        case partnerPhoto: resource = ("scenario-memory-avatar-robin", "jpg")
        default: return nil
        }
        guard let url = Bundle.main.url(forResource: resource.name, withExtension: resource.fileExtension) else {
            return nil
        }
        return try? Data(contentsOf: url)
    }
}

struct DeveloperAvatarDecorationGateway: AvatarDecorationSaving {
    let store: DeveloperLocalFlowStore

    func save(_ decoration: AvatarDecoration) async throws {
        await store.setAvatarDecoration(decoration)
    }
}

/// The local flow has no signed-in owner. Only these fixture IDs and parents can
/// display bundled photos, without asking a server or seeding the app's private cache.
nonisolated struct DeveloperAttachmentPhotos: MemoryMediaImageProviding {
    @concurrent
    func imageData(for mediaAssetID: UUID?, context: MediaReadContext) async -> Data? {
        guard let mediaAssetID, let name = resource(for: mediaAssetID, context: context),
              let url = Bundle.main.url(forResource: name, withExtension: "jpg") else { return nil }
        return try? Data(contentsOf: url)
    }

    private func resource(for id: UUID, context: MediaReadContext) -> String? {
        let me = DeveloperScenarioFixture.currentUserID
        let partner = DeveloperScenarioFixture.partnerUserID
        if id == DeveloperAvatarFixture.storyPhoto,
           context == .init(.story, parentID: DeveloperAvatarFixture.ownStoryID, authorID: me)
            || context == .init(.story, parentID: DeveloperAvatarFixture.partnerStoryID, authorID: partner) {
            return "scenario-memory-oslo-opera"
        }
        if id == DeveloperMailFixture.photo,
           context == .init(.letter, parentID: DeveloperMailFixture.openedLetterID, authorID: partner)
            || context == .init(.letter, parentID: DeveloperMailFixture.waitingLetterID, authorID: partner) {
            return "scenario-memory-oslo-opera"
        }
        guard context == .init(.memory) else { return nil }
        return DeveloperCallFixture.cardPhotos.first { $0.0 == id }?.1
    }
}

nonisolated struct DeveloperAvatarPhotoProvider: ProfilePhotoImageProviding {
    // swiftlint:disable:next async_without_await
    func profilePhotoData(for mediaAssetID: UUID?, ownerID _: UUID?) async -> Data? {
        DeveloperAvatarFixture.photoData(for: mediaAssetID)
    }
}

actor DeveloperAvatarStoriesCache: StoriesCaching {
    private var value: StoriesSnapshot
    private(set) var purgeGeneration = 0

    init(_ value: StoriesSnapshot) { self.value = value }
    func snapshot(ownerUserID: UUID) -> StoriesSnapshot { value }
    func update(
        ownerUserID: UUID, ifGeneration generation: Int, _ change: @Sendable (inout StoriesSnapshot) -> Void
    ) -> Bool {
        guard generation == purgeGeneration else { return false }
        change(&value)
        return true
    }
    func clearAll() {
        purgeGeneration += 1
        value = StoriesSnapshot()
    }
}

// Protocol methods replace the network boundary with local results.
// swiftlint:disable async_without_await
struct DeveloperAvatarStoriesGateway: StoriesGateway {
    func post(id: UUID, mediaAssetID: UUID, caption: String?, operation: SyncClientOperation) async throws -> Story? {
        Story(id: id, authorUserID: DeveloperScenarioFixture.currentUserID,
              mediaAssetID: mediaAssetID, caption: caption, createdAt: .now, seenAt: nil, mediaType: .image)
    }
    func delete(id: UUID, operation: SyncClientOperation) async throws {}
    func markSeen(id: UUID) async throws {}
    func submitNote(
        _ text: String?, owner: UUID, couple: UUID, operation: SyncClientOperation
    ) async throws -> StoryNote? {
        text.map { StoryNote(userID: DeveloperScenarioFixture.currentUserID, text: $0, createdAt: .now) }
    }
}
// swiftlint:enable async_without_await

/// A server with one chat, where Robin replied to your story. It takes no new messages.
actor DeveloperStoryChatGateway: ThreadChatGateway {
    private let summary: ThreadChatSummary
    private let message: ThreadChatMessage

    init(isRead: Bool) {
        let subject = ThreadChatSubject.story(DeveloperAvatarFixture.ownStoryID)
        let threadID = UUID()
        let messageID = UUID()
        let now = Date.now
        summary = ThreadChatSummary(
            threadID: threadID, coupleID: DeveloperScenarioFixture.coupleID, subject: subject,
            createdAt: now, updatedAt: now, lastMessageID: messageID, lastMessageAt: now,
            lastMessageSenderUserID: DeveloperScenarioFixture.partnerUserID, lastMessageBody: "Take me there",
            viewerReadThroughAt: isRead ? now : nil, viewerReadThroughMessageID: isRead ? messageID : nil,
            lastMessageOpened: nil
        )
        message = ThreadChatMessage(
            id: messageID, threadID: threadID, subjectID: subject.id,
            senderUserID: DeveloperScenarioFixture.partnerUserID, body: "Take me there", createdAt: now,
            clientOperationID: nil, delivery: .sent
        )
    }

    nonisolated func service(pending: any PendingSyncOperationPersisting) -> ThreadChatService {
        let service = ThreadChatService(
            gateway: self, cache: InMemoryThreadChatCache(), pendingOperationStore: pending
        )
        // The app's sync does this once the couple is known.
        Task { try? await service.refreshThreadSummaries(ownerUserID: DeveloperScenarioFixture.currentUserID) }
        return service
    }

    func loadThreadSummaryPage(after cursor: ThreadSummaryCursor?) -> ThreadSummaryPage {
        guard cursor == nil else { return ThreadSummaryPage(changes: [], cursor: nil) }
        return ThreadSummaryPage(
            changes: [.init(threadID: summary.threadID, summary: summary)],
            cursor: ThreadSummaryCursor(
                coupleID: DeveloperScenarioFixture.coupleID, updatedAt: summary.updatedAt, threadID: summary.threadID
            )
        )
    }

    func loadMessages(
        threadID _: UUID, subjectID _: UUID, before: ThreadChatMessageCursor?
    ) -> ThreadChatMessagePage {
        ThreadChatMessagePage(messages: before == nil ? [message] : [], hasMore: false, oldestAt: message.createdAt)
    }

    func createThreadWithMessage(
        _: CreateChatThreadPayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        throw ThreadChatServiceError.unavailable
    }

    func sendMessage(
        threadID _: UUID, payload _: SendChatMessagePayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        throw ThreadChatServiceError.unavailable
    }
}
#endif
