#if DEBUG && targetEnvironment(simulator)
import Combine
@preconcurrency import ConvexMobile
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

private typealias Failure = SimulatorProofFailure

/// Opt in with scripts/encryption-proof/app-live after running the local encryption proof.
/// The helper waits for a positive acknowledgement, so a skipped test cannot count as evidence.
struct StoriesLiveConvexIntegrationTests {
    @Test(.enabled(if: SimulatorProof.Journey.live.directory != nil))
    func livePartnerNoteReachesDiskAndLockStopsFurtherDelivery() async throws {
        try await SimulatorProof.run(.live, verify)
    }

    private func verify(_ config: SimulatorProof) async throws {
        let sender = try await config.first.client(at: config.host)
        let recipient = try await config.second.client(at: config.host)
        defer {
            sender.encryption.lock()
            recipient.encryption.lock()
        }
        let author = try sender.encryption.requireOnlineIdentity()
        let reader = try recipient.encryption.requireOnlineIdentity()
        guard let couple = reader.coupleID, author.coupleID == couple, reader.partnerID == author.userID,
              author.partnerID == reader.userID, reader.epochID != nil, reader.epochID == author.epochID else {
            throw Failure.membership
        }

        guard let rotated = config.rotated,
              (try recipient.encryption.readerProof(for: "stories:get_stories") != nil) == rotated else {
            throw Failure.stage("reader policy")
        }
        try await ViewOnceLiveSession(sender: sender, recipient: recipient).check()
        let socket = try ProofSocket(config: config, author: author, rotated: rotated)
        try await socket.login()
        let gateway = LiveStoriesGateway(client: sender)
        let session = SyncSession(userID: reader.userID, activeCoupleID: couple)
        try await runFeed(socket, gateway, session, recipient)
    }

    private func runFeed(
        _ socket: ProofSocket, _ gateway: LiveStoriesGateway, _ session: SyncSession, _ recipient: PaeoniaConvexClient
    ) async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stories = directory.appending(path: "stories")
        let photos = directory.appending(path: "photos")
        let cache = FileStoriesCache(directoryURL: stories, mediaCache: nil)
        let service = LiveQueryService(transport: socket, encryption: recipient.encryption)
        try await socket.initial.send(using: gateway)
        let feed = Task {
            await StoriesLiveFeed(cache: cache).run(session: session, live: service)
            socket.ended.withLock { $0 = true }
        }
        defer { feed.cancel() }

        try await checkUpdates(socket, gateway, session, cache, directory)
        let fresh = FileStoriesCache(directoryURL: stories, mediaCache: nil)
        let saved = await fresh.snapshot(ownerUserID: session.userID)
        guard saved.note(of: socket.author.userID, at: .now)?.text == socket.update.text else {
            throw Failure.persistence
        }
        let images = try await socket.photo.checkDownload(saved, recipient: recipient, at: photos)
        recipient.encryption.lock()
        try await socket.photo.checkLocked(images)
        try await socket.afterLock.send(using: gateway)
        try await wait(for: .lock) { socket.observed(socket.afterLock) && socket.ended.withLock { $0 } }
        guard !socket.rejectedFrame.withLock({ $0 }) else { throw Failure.wire }
        guard await cache.snapshot(ownerUserID: session.userID) == saved else { throw Failure.lock }
        await cache.clearAll()
        await images.clearAll()
        guard !FileManager.default.fileExists(atPath: stories.path()),
              !FileManager.default.fileExists(atPath: photos.path()) else { throw Failure.cleanup }
    }

    private func checkUpdates(
        _ socket: ProofSocket, _ gateway: LiveStoriesGateway, _ session: SyncSession,
        _ cache: FileStoriesCache, _ directory: URL
    ) async throws {
        let author = socket.author.userID
        do {
            try await wait(for: .initialPage) {
                let page = await cache.snapshot(ownerUserID: session.userID)
                return socket.observed(socket.initial) && page.note(of: author, at: .now)?.text == socket.initial.text
            }
        } catch {
            if socket.rejectedFrame.withLock({ $0 }) { throw Failure.wire }
            if socket.ended.withLock({ $0 }) { throw Failure.stage("subscription ended") }
            if socket.observed(socket.initial) { throw Failure.stage("initial note not applied") }
            if socket.connectionFailed.withLock({ $0 }) { throw Failure.stage("subscription refused") }
            throw error
        }
        try await socket.photo.send(using: gateway, at: directory.appending(path: "uploads"))
        try await wait(for: .livePhoto) {
            let page = await cache.snapshot(ownerUserID: session.userID)
            return socket.followedPhoto && socket.photo.matches(page)
        }
        try await socket.update.send(using: gateway)
        try await wait(for: .liveUpdate) {
            let page = await cache.snapshot(ownerUserID: session.userID)
            return socket.observed(socket.update) && page.note(of: author, at: .now)?.text == socket.update.text
        }
    }

    private func wait(for failure: Failure, until condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw failure }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// The app's LiveConvexConnection owns the current Clerk SDK login. Supply the existing ephemeral
/// proof session directly to the same native client without changing the app's signed-in account.
private struct ProofAuth: ConvexMobile.AuthProvider {
    let token: String
    func login(onIdToken: @Sendable @escaping (String?) -> Void) -> Bool { true }
    func loginFromCache(onIdToken: @Sendable @escaping (String?) -> Void) -> Bool { true }
    func extractIdToken(from authResult: Bool) -> String { token }
    func logout() {}
}

private struct Note: Sendable {
    let text = UUID().encryptionID
    let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)

    func send(using gateway: LiveStoriesGateway) async throws {
        let note = try await gateway.setNote(text, operation: operation)
        guard note?.text == text else { throw Failure.write }
    }
}

private final class ProofSocket: LiveQueryTransport, @unchecked Sendable {
    private let client: ConvexClientWithAuth<Bool>
    private let rotated: Bool
    let author: EncryptionIdentity
    let photo: StoriesLivePhoto
    let initial = Note()
    let update = Note()
    let afterLock = Note()
    let ended = Mutex(false)
    let rejectedFrame = Mutex(false)
    let connectionFailed = Mutex(false)
    private enum Observation: Hashable {
        case note(UUID), photo, listeningAfterPhoto
    }
    private let received = Mutex<Set<Observation>>([])

    init(config: SimulatorProof, author: EncryptionIdentity, rotated: Bool) throws {
        client = ConvexClientWithAuth(
            deploymentUrl: config.host.absoluteString, authProvider: ProofAuth(token: config.second.token)
        )
        self.author = author
        self.rotated = rotated
        photo = try StoriesLivePhoto(author: author)
    }

    func login() async throws {
        guard case .success = await client.loginFromCache() else { throw Failure.login }
    }

    func observed(_ note: Note) -> Bool { received.withLock { $0.contains(.note(note.operation.id)) } }

    var followedPhoto: Bool {
        received.withLock { $0.contains(.photo) && $0.contains(.listeningAfterPhoto) }
    }

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        AsyncThrowingStream { stream in
            let task = Task {
                do {
                    guard path == "stories:get_stories", (args["p_reader"] != nil) == rotated else {
                        rejectedFrame.withLock { $0 = true }
                        throw Failure.wire
                    }
                    let encoded = args.mapValues {
                        ConvexLiveTransport.PreEncodedArgument(json: $0) as ConvexEncodable?
                    }
                    let frames = client.subscribe(to: path, with: encoded, yielding: LiveJSON.self).removeDuplicates()
                    let followsPhoto = try args["p_cursor_story_id"] == photo.id.encryptionID.convexEncode()
                    var subscribed = false
                    for try await frame in frames.values {
                        let data = try frame.normalizedData()
                        let event = try checkedFrame(data)
                        if event == .note(initial.operation.id) {
                            subscribed = true
                            if followsPhoto { received.withLock { _ = $0.insert(.listeningAfterPhoto) } }
                        }
                        if subscribed, let event { received.withLock { _ = $0.insert(event) } }
                        stream.yield(.value(data))
                    }
                    stream.finish()
                } catch {
                    connectionFailed.withLock { $0 = true }
                    stream.finish(throwing: Failure.wire)
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    /// A reconnect must not turn a failed check of an earlier frame into a pass.
    private func checkedFrame(_ data: Data) throws -> Observation? {
        do {
            return try inspect(data)
        } catch {
            rejectedFrame.withLock { $0 = true }
            throw Failure.wire
        }
    }

    /// Wait until the pager reaches its listening page. A fresh HTTP read or resubscription after
    /// the mutation must never satisfy the assertion for an update on the original subscription.
    private func inspect(_ data: Data) throws -> Observation? {
        for note in [initial, update, afterLock] {
            guard !data.contains(Data(note.text.utf8)) else { throw Failure.wire }
        }
        try photo.checkForPlaintext(data)
        guard let page = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stories = page["stories"] as? [[String: Any]] else { throw Failure.wire }
        if !stories.isEmpty {
            guard let row = stories.first(where: { $0["id"] as? String == photo.id.encryptionID }) else { return nil }
            try photo.checkWire(row)
            return .photo
        }
        guard let notes = page["notes"] as? [[String: Any]],
              let note = notes.first(where: { $0["user_id"] as? String == author.userID.encryptionID }),
              let text = note["text"] as? String, let revision = note["text_revision"] as? String else {
            throw Failure.wire
        }
        let header = try ContentCipher.inspect(text)
        guard header.author == author.userID, header.couple == author.coupleID, header.epoch == author.epochID,
              header.binding == ContentBinding("note", object: author.userID.encryptionID, revision: revision) else {
            throw Failure.wire
        }
        return UUID(uuidString: revision).map(Observation.note)
    }
}
#endif
