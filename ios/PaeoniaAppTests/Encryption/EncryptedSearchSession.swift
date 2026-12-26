#if DEBUG && targetEnvironment(simulator)
import Foundation
import Synchronization
@testable import PaeoniaApp

/// Observe only the Convex session behind Search's chat service. Its private URLProtocol
/// answers every request locally, including the deliberate refresh after searching.
@MainActor
enum EncryptedSearchSession {
    private typealias Failure = SimulatorProofFailure

    static func check(story: Story, encryption: PaeoniaEncryption, files: URL) async throws {
        let identity = try encryption.requireOnlineIdentity()
        let host = "\(UUID().encryptionID).invalid"
        guard let couple = identity.coupleID, let caption = story.caption, !caption.isEmpty,
              let url = URL(string: "https://\(host)") else { throw Failure.stage("search input") }
        let captured = Mutex<[MediaStubRequest]>([])
        MediaStubURLProtocol.register(host: host) { request in
            captured.withLock { $0.append(request) }
            return Data(#"{"status":"success","value":[]}"#.utf8)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MediaStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer {
            session.invalidateAndCancel()
            MediaStubURLProtocol.register(host: host) { _ in nil }
        }
        let client = PaeoniaConvexClient(deploymentURL: url, session: session, encryption: encryption) { nil }
        let cache = InMemoryThreadChatCache()
        let service = ThreadChatService(
            gateway: LiveThreadChatGateway(client: client, isSignedIn: { true }), cache: cache,
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        let loader = SearchLocalContentLoader(
            chatService: service, snapshotCache: InMemoryDailyChallengeSnapshotCache(),
            topicsCache: FileTopicsCache(directoryURL: files.appending(path: "topics")),
            storyChainCache: FileStoryChainCache.inMemory()
        )
        let privateQuery = "private" + UUID().encryptionID.suffix(12)
        await cache.saveSummaries([reply(to: story, body: privateQuery)], ownerUserID: identity.userID)
        try await search(loader, story: story, owner: identity.userID, couple: couple, privateQuery: privateQuery)
        guard captured.withLock({ $0.isEmpty }) else { throw Failure.stage("search request") }
        _ = try await service.refreshThreadSummaries(ownerUserID: identity.userID)
        let requests = captured.withLock { $0 }
        guard requests.count == 1, let control = requests.first, control.path == "/api/query",
              control.body.contains(Data("threads:get_conversation_threads".utf8)),
              !control.body.contains(Data(caption.utf8)),
              !control.body.contains(Data(privateQuery.utf8)) else { throw Failure.stage("search capture") }
    }

    // Use the same story ID so the reply would have a valid destination if the couple filter failed.
    private static func reply(to story: Story, body: String) -> ThreadChatSummary {
        ThreadChatSummary(
            threadID: UUID(), coupleID: UUID(), subject: .story(story.id), createdAt: .now, updatedAt: .now,
            lastMessageID: UUID(), lastMessageAt: .now, lastMessageSenderUserID: UUID(), lastMessageBody: body
        )
    }

    private static func search(
        _ loader: SearchLocalContentLoader, story: Story, owner: UUID, couple: UUID, privateQuery: String
    ) async throws {
        let model = SearchViewModel()
        defer { model.end() }
        await model.begin(source: .init(load: { _ in
            await loader.load(
                ownerUserID: owner, coupleID: couple, names: SearchNames(), memories: [], stories: [story]
            )
        }))
        model.query = story.caption ?? ""
        try await waitForResults(model)
        guard model.results.all.map(\.destination) == [.story(story.id)] else {
            throw Failure.stage("search partner caption")
        }
        model.query = privateQuery
        try await waitForResults(model)
        guard model.results.isEmpty else { throw Failure.stage("search earlier couple") }
    }

    private static func waitForResults(_ model: SearchViewModel) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while model.phase != .finished {
            guard ContinuousClock.now < deadline else { throw Failure.stage("search timeout") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
#endif
