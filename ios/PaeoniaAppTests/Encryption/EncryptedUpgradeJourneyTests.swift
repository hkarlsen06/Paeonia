#if DEBUG && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp

private typealias Failure = SimulatorProofFailure

/// Run alone with scripts/encryption-proof/upgrade/run --simulator. Both owners
/// reopen from their original approved installations after import.
struct EncryptedUpgradeJourneyTests {
    @Test(.enabled(if: SimulatorProof.Journey.upgrade.directory != nil))
    func bothOwnersImportAndReopenTheirEarlierHistory() async throws {
        try await SimulatorProof.run(.upgrade, verify)
    }

    private func verify(_ pair: SimulatorProof) async throws {
        let history = try History(pair)
        let (first, second) = try await importHistory(pair)

        for (login, owner) in [(pair.first, first), (pair.second, second)] {
            let client = try await login.client(at: pair.host) { state in
                guard state.earlierContent == nil, state.ownImportRevision != nil,
                      state.partnerImportRevision != nil else { throw Failure.stage("import receipts") }
            }
            defer { client.encryption.lock() }
            guard try client.encryption.requireOnlineIdentity() == owner else { throw Failure.membership }
            try await history.checkProfiles(client, owner: owner)
            try await history.checkChat(client)
            try await history.checkStories(client, owner: owner)
        }
    }

    private func importHistory(_ pair: SimulatorProof) async throws -> (EncryptionIdentity, EncryptionIdentity) {
        func offered(_ state: EncryptionAccessState) throws {
            guard state.earlierContent == .offered, state.ownImportRevision == nil,
                  state.partnerImportRevision == nil else { throw Failure.stage("import offer") }
        }
        let first = try await pair.first.client(at: pair.host, check: offered)
        defer { first.encryption.lock() }
        let second = try await pair.second.client(at: pair.host, check: offered)
        defer { second.encryption.lock() }
        let author = try first.encryption.requireOnlineIdentity()
        let partner = try second.encryption.requireOnlineIdentity()
        guard author.partnerID == partner.userID, partner.partnerID == author.userID,
              author.coupleID != nil, author.coupleID == partner.coupleID,
              author.epochID != nil, author.epochID == partner.epochID else { throw Failure.membership }
        try checkImportFolders()
        for (client, owner) in [(first, author), (second, partner)] {
            let unavailable = try await client.importEarlierData(for: owner) { _ in }
            guard unavailable == 0 else { throw Failure.stage("incomplete import") }
            try checkImportFolders()
            try await client.shareProfileNameIfNeeded()
        }
        return (author, partner)
    }

    // The importer sweeps these two folders. Refuse an installation with another
    // job's data, then check that neither staged uploads nor readable files remain.
    private func checkImportFolders() throws {
        let files = FileManager.default
        let staging = URL.cachesDirectory.appending(path: "LegacyMedia")
        let scratch = URL.temporaryDirectory.appending(path: "LegacyMediaOpen")
        if files.fileExists(atPath: staging.path()), try !files.contentsOfDirectory(atPath: staging.path()).isEmpty {
            throw Failure.cleanup
        }
        if files.fileExists(atPath: scratch.path()) {
            for folder in try files.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil) {
                guard UUID(uuidString: folder.lastPathComponent) != nil,
                      try files.contentsOfDirectory(atPath: folder.path()).isEmpty else { throw Failure.cleanup }
            }
        }
    }

    private struct History {
        let author: UUID
        let partner: UUID
        let original: SimulatorProof.Upgrade
        let caption: String
        let photo: Data

        init(_ pair: SimulatorProof) throws {
            guard let ids = pair.upgrade, let marker = pair.marker, !marker.isEmpty,
                  let frame = pair.frame, !frame.isEmpty, !pair.first.local.isEmpty, !pair.second.local.isEmpty else {
                throw Failure.handoff
            }
            author = pair.first.id
            partner = pair.second.id
            original = ids
            caption = marker
            photo = frame
        }

        func checkProfiles(_ client: PaeoniaConvexClient, owner: EncryptionIdentity) async throws {
            let launch = try await LiveAuthGateway(client: client).loadLaunch()
            let (name, peer) = owner.userID == author ? ("Aster", "Juniper") : ("Juniper", "Aster")
            guard UUID(uuidString: launch.profile.userID) == owner.userID, launch.profile.displayName == name,
                  let pair = launch.access.relationshipState, pair.coupleID == owner.coupleID,
                  pair.partnerUserID == owner.partnerID, pair.partnerName.display == peer else {
                throw Failure.stage("imported names")
            }
        }

        func checkChat(_ client: PaeoniaConvexClient) async throws {
            let chat = LiveThreadChatGateway(client: client, isSignedIn: { true })
            let page = try await chat.loadMessages(
                threadID: original.thread, subjectID: ThreadChatSubject.coupleChatID, before: nil
            )
            guard let sent = page.messages.first(where: { $0.id == original.message }), sent.isImported == true,
                  sent.senderUserID == author, sent.body == "Catch the later ferry",
                  let reply = page.messages.last, reply.isImported == true, reply.senderUserID == partner,
                  reply.body == "At the pier" else { throw Failure.stage("imported chat") }
            let threads = try await chat.loadThreadSummaryPage(after: nil)
            guard let preview = threads.changes.first(where: { $0.threadID == original.thread })?.summary,
                  preview.lastMessageID == reply.id, preview.lastMessageSenderUserID == partner,
                  preview.lastMessagePreview == reply.body else { throw Failure.stage("imported chat preview") }
        }

        func checkStories(_ client: PaeoniaConvexClient, owner: EncryptionIdentity) async throws {
            let page: RemoteStories = try await client.query("stories:get_stories")
            var feed = StoriesSnapshot()
            feed.apply(page)
            guard page.coupleID == owner.coupleID, feed.note(of: author, at: .now)?.text == "Keep the map",
                  feed.note(of: partner, at: .now)?.text == "The harbor is quiet" else {
                throw Failure.stage("imported notes")
            }
            guard let story = feed.stories.first(where: { $0.id == original.story }),
                  story.authorUserID == author, story.mediaAssetID == original.media, story.caption == caption,
                  story.mediaType == .image, story.unreadable != true,
                  story.accessibilityText == "Synthetic beach dessert" else { throw Failure.stage("imported story") }
            let folder = URL.temporaryDirectory.appending(path: UUID().encryptionID)
            let images = MemoryMediaImageService(client: client, directoryURL: folder) { request in
                guard let url = request.url, url.scheme == "http", let host = url.host(),
                      ["127.0.0.1", "localhost"].contains(host), let port = client.deploymentURL.port,
                      url.port == port + 1, url.path() == "/media" else { throw Failure.wire }
                return try await EncryptedMediaDownload.network(request)
            }
            let downloaded = await images.imageData(for: story.mediaAssetID, context: story.mediaContext)
            await images.clearAll()
            guard !FileManager.default.fileExists(atPath: folder.path()) else { throw Failure.cleanup }
            guard downloaded == photo else { throw Failure.stage("imported photo") }
        }
    }
}
#endif
