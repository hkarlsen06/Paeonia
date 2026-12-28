import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

/// Fresh signing devices and an epoch for each live feed test. Match the IDs of the
/// feature fixtures without changing the app-wide encryption session or writing retries.
nonisolated struct LivePageKeys {
    let reader = PaeoniaEncryption()
    let writer = PaeoniaEncryption()
    let priorWriter = PaeoniaEncryption.inMemory()

    init(owner: UUID, partner: UUID, couple: UUID) {
        let pair = EncryptionFixture.Pair()
        func signer(_ member: EncryptionFixture.Member, user: UUID) -> VerifiedSigner {
            VerifiedSigner(author: user, archive: member.archive, key: member.signing.publicKey)
        }
        let signers = [
            pair.alice.device: signer(pair.alice, user: owner),
            pair.bob.device: signer(pair.bob, user: partner)
        ]
        func session(_ member: EncryptionFixture.Member, user: UUID, peer: UUID) -> EncryptionSession {
            EncryptionSession(
                identity: EncryptionIdentity(
                    userID: user, deviceID: member.device, coupleID: couple, partnerID: peer, epochID: pair.epoch
                ),
                archiveID: member.archive, archiveKey: member.key, signingKey: member.signing,
                archives: [member.archive: member.key], epochs: [pair.epoch: pair.shared], signers: signers
            )
        }
        reader.install(session(pair.alice, user: owner, peer: partner))
        writer.install(session(pair.bob, user: partner, peer: owner))
        let prior = UUID()
        priorWriter.install(EncryptionSession(
            identity: EncryptionIdentity(
                userID: partner, deviceID: pair.bob.device, coupleID: couple, partnerID: owner, epochID: prior
            ),
            archiveID: pair.bob.archive, archiveKey: pair.bob.key, signingKey: pair.bob.signing,
            archives: [pair.bob.archive: pair.bob.key], epochs: [prior: SymmetricKey(size: .bits256)], signers: signers
        ))
    }
}

extension MemoryRemoteRow {
    static func fixture(
        ownerUserID: UUID,
        memoryID: UUID,
        coupleID: UUID,
        title: String?,
        memoryDate: String = "2026-06-30",
        revision: Int = 1,
        deletedAt: Date? = nil,
        ownNoteRevision: Int? = nil,
        memoryMediaIDs: [UUID] = [],
        memoryMediaStates: [MemoryMediaStateRow] = [],
        syncUpdatedAt: Date
    ) -> MemoryRemoteRow {
        MemoryRemoteRow(
            memoryID: memoryID, coupleID: coupleID, title: title, memoryDate: memoryDate, place: nil,
            createdByUserID: ownerUserID, lastEditedByUserID: ownerUserID,
            revision: revision, moderationStatus: .visible, deletedAt: deletedAt,
            createdAt: Date(timeIntervalSince1970: 50), updatedAt: syncUpdatedAt, syncUpdatedAt: syncUpdatedAt,
            ownNoteID: nil, ownNoteBody: nil, ownNoteRevision: ownNoteRevision,
            ownNoteUpdatedAt: nil, ownNoteDeletedAt: nil, ownNoteModerationStatus: nil,
            partnerNoteID: nil, partnerNoteUserID: nil, partnerNoteBody: nil, partnerNoteRevision: nil,
            partnerNoteUpdatedAt: nil, partnerNoteDeletedAt: nil, partnerNoteModerationStatus: nil,
            memoryMediaIDs: memoryMediaIDs, mediaAssetIDs: memoryMediaIDs,
            memoryMediaStates: memoryMediaStates,
            threadID: nil
        )
    }
}

/// Keeps every subscription open so the test decides what each one yields. Each
/// subscription is recorded in one step with its continuation, and the accessors
/// wait for a subscription to open (or throw), so a slow machine fails a test
/// instead of crashing the test host on an out-of-range index.
private final class MemoryPushTransport: LiveQueryTransport, @unchecked Sendable {
    struct Subscription {
        let path: String
        let args: [String: String]
        let continuation: AsyncThrowingStream<LiveTransportEvent, any Error>.Continuation
    }

    struct SubscriptionNeverOpened: Error {
        let index: Int
    }

    private let subscriptions = LockedBox<[Subscription]>([])
    private let keys: LivePageKeys

    init(keys: LivePageKeys) {
        self.keys = keys
    }

    var openCount: Int {
        subscriptions.value.count
    }

    func subscription(_ index: Int) async throws -> Subscription {
        _ = await waitUntil(timeout: .seconds(10)) { self.subscriptions.value.count > index }
        let opened = subscriptions.value
        guard opened.indices.contains(index) else { throw SubscriptionNeverOpened(index: index) }
        return opened[index]
    }

    func args(ofSubscription index: Int) async throws -> [String: String] {
        try await subscription(index).args
    }

    func path(ofSubscription index: Int) async throws -> String {
        try await subscription(index).path
    }

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        AsyncThrowingStream { continuation in
            subscriptions.mutate { $0.append(Subscription(path: path, args: args, continuation: continuation)) }
        }
    }

    func send(
        _ rows: [MemoryRemoteRow], toSubscription index: Int, wrongRevisionOf id: UUID? = nil, earlier: UUID? = nil
    ) async throws {
        let page = try rows.map { source -> [String: Any] in
            let writer = source.memoryID == earlier ? keys.priorWriter : keys.writer
            let encoded = try PaeoniaConvexClient.encoder.encode(source)
            var row = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            row["last_edited_by_user_id"] = try writer.requireIdentity().userID.encryptionID
            guard source.deletedAt == nil, let title = source.title else {
                row["title"] = NSNull()
                return row
            }
            let revision = UUID()
            let field = ContentBinding(
                "memory_title", object: source.memoryID.encryptionID, revision: revision.encryptionID
            )
            row["title"] = try writer.sealEphemeral(Data(title.utf8), for: field)
            row["title_revision"] = (id == source.memoryID ? UUID() : revision).encryptionID
            row["title_object"] = NSNull()
            return row
        }
        let data = try JSONSerialization.data(withJSONObject: page)
        try await subscription(index).continuation.yield(.value(data))
    }
}

struct MemoryLiveFeedTests {
    private struct Environment {
        let feed: MemoryLiveFeed
        let live: LiveQueryService
        let transport: MemoryPushTransport
        let memoryStore: InMemoryMemoryRecordRepository
        let stateStore: InMemorySyncStateRepository
        let session: SyncSession
    }

    private static let userID = UUID(uuidString: "11111111-1111-1111-1111-111111111111") ?? UUID()
    private static let coupleID = UUID(uuidString: "22222222-2222-2222-2222-222222222222") ?? UUID()
    private static let firstID = UUID(uuidString: "33333333-3333-3333-3333-333333333333") ?? UUID()
    private static let secondID = UUID(uuidString: "44444444-4444-4444-4444-444444444444") ?? UUID()
    private static let thirdID = UUID(uuidString: "55555555-5555-5555-5555-555555555555") ?? UUID()

    private static func makeEnvironment(
        readAgainAfter: Duration = .seconds(LiveFeedOverlap.window)
    ) -> Environment {
        let memoryStore = InMemoryMemoryRecordRepository()
        let stateStore = InMemorySyncStateRepository()
        let keys = LivePageKeys(owner: userID, partner: UUID(), couple: coupleID)
        let transport = MemoryPushTransport(keys: keys)
        return Environment(
            feed: MemoryLiveFeed(
                memoryStore: memoryStore,
                stateStore: stateStore,
                retryDelay: .milliseconds(5),
                readAgainAfter: readAgainAfter
            ),
            live: LiveQueryService(transport: transport, encryption: keys.reader),
            transport: transport,
            memoryStore: memoryStore,
            stateStore: stateStore,
            session: SyncSession(userID: userID, activeCoupleID: coupleID)
        )
    }

    private static func row(
        _ id: UUID,
        title: String,
        at seconds: TimeInterval,
        revision: Int = 1,
        deletedAt: Date? = nil
    ) -> MemoryRemoteRow {
        .fixture(
            ownerUserID: userID,
            memoryID: id,
            coupleID: coupleID,
            title: title,
            revision: revision,
            deletedAt: deletedAt,
            syncUpdatedAt: Date(timeIntervalSince1970: seconds)
        )
    }

    private static func storedCursor(_ env: Environment) async -> SyncCursor? {
        try? await env.stateStore.cursor(
            ownerUserID: userID,
            scope: SyncStreamScope(kind: .couple, id: coupleID),
            streamKey: .memories
        )
    }

    private static func stop(_ task: Task<Void, Never>) async {
        task.cancel()
        await task.value
    }

    @Test func firstSubscriptionStartsFromTheBeginningAndSavesTheRows() async throws {
        let env = Self.makeEnvironment()
        let task = Task { await env.feed.run(session: env.session, live: env.live) }

        #expect(await waitUntil { env.transport.openCount == 1 })
        #expect(try await env.transport.path(ofSubscription: 0) == "memories:get_memories")
        #expect(try await env.transport.args(ofSubscription: 0).isEmpty)
        try await env.transport.send(
            [Self.row(Self.firstID, title: "First", at: 100), Self.row(Self.secondID, title: "Second", at: 200)],
            toSubscription: 0
        )

        #expect(await waitUntil {
            ((try? await env.memoryStore.load(ownerUserID: Self.userID, includeHidden: true)) ?? []).count == 2
        })
        await Self.stop(task)
    }

    private static let windowTieID = "\"00000000-0000-0000-0000-000000000000\""

    @Test func oneMismatchedTitleRejectsTheWholePageWithoutAdvancingTheCursor() async throws {
        let env = Self.makeEnvironment()
        let task = Task { await env.feed.run(session: env.session, live: env.live) }
        defer { task.cancel() }
        try await env.transport.send(
            [Self.row(Self.firstID, title: "First", at: 200), Self.row(Self.secondID, title: "Second", at: 300)],
            toSubscription: 0, wrongRevisionOf: Self.secondID
        )
        // A valid earlier update on the same subscription must still reach the cache.
        try await env.transport.send([Self.row(Self.thirdID, title: "Recovered", at: 100)], toSubscription: 0)
        #expect(await waitUntil { env.transport.openCount == 2 })
        let stored = try await env.memoryStore.load(ownerUserID: Self.userID, includeHidden: true)
        #expect(stored.map(\.snapshot.title) == ["Recovered"])
        let expected = SyncCursor(updatedAt: Date(timeIntervalSince1970: 100), tieID: Self.thirdID)
        #expect(await Self.storedCursor(env) == expected)
        await Self.stop(task)
    }

    @Test func pagesThroughHistoryByResubscribingFromTheLastRow() async throws {
        let env = Self.makeEnvironment()
        let task = Task { await env.feed.run(session: env.session, live: env.live) }
        #expect(await waitUntil { env.transport.openCount == 1 })

        try await env.transport.send([Self.row(Self.firstID, title: "First", at: 100)], toSubscription: 0)
        #expect(await waitUntil { env.transport.openCount == 2 })
        try await env.transport.send([Self.row(Self.secondID, title: "Second", at: 200)], toSubscription: 1)
        #expect(await waitUntil { env.transport.openCount == 3 })

        let args = try await env.transport.args(ofSubscription: 2)
        #expect(args["p_updated_after"] == "\"1970-01-01T00:03:20.000Z\"")
        #expect(args["p_cursor_memory_id"] == "\"\(Self.secondID.uuidString)\"")
        #expect(await Self.storedCursor(env) == SyncCursor(
            updatedAt: Date(timeIntervalSince1970: 200),
            tieID: Self.secondID
        ))
        await Self.stop(task)
    }

    @Test func resumesFromTheStoredCursorAfterARestart() async throws {
        let env = Self.makeEnvironment()
        try await env.stateStore.markSucceeded(
            ownerUserID: Self.userID,
            scope: SyncStreamScope(kind: .couple, id: Self.coupleID),
            streamKey: .memories,
            cursor: SyncCursor(updatedAt: Date(timeIntervalSince1970: 1_000.123), tieID: Self.firstID),
            at: Date()
        )
        let task = Task { await env.feed.run(session: env.session, live: env.live) }

        #expect(await waitUntil { env.transport.openCount == 1 })
        let args = try await env.transport.args(ofSubscription: 0)
        #expect(args["p_updated_after"] == "\"1970-01-01T00:16:20.123Z\"")
        #expect(args["p_cursor_memory_id"] == Self.windowTieID)
        await Self.stop(task)
    }

    /// A partner's write that started before the newest row but committed after the feed read past
    /// it arrives when the feed reads the window again, and the cursor stays where it was.
    @Test func aWriteThatCommitsLateInsideTheWindowIsSavedWithoutMovingTheCursorBack() async throws {
        let env = Self.makeEnvironment(readAgainAfter: .milliseconds(50))
        let task = Task { await env.feed.run(session: env.session, live: env.live) }
        #expect(await waitUntil { env.transport.openCount == 1 })
        try await env.transport.send(
            [Self.row(Self.firstID, title: "First", at: 100), Self.row(Self.secondID, title: "Second", at: 200)],
            toSubscription: 0
        )
        #expect(await waitUntil { env.transport.openCount == 2 })
        try await env.transport.send([], toSubscription: 1)

        #expect(await waitUntil { env.transport.openCount == 3 })
        let window = try await env.transport.args(ofSubscription: 2)
        #expect(window["p_updated_after"] == "\"1970-01-01T00:03:10.000Z\"")
        #expect(window["p_cursor_memory_id"] == Self.windowTieID)
        try await env.transport.send(
            [Self.row(Self.thirdID, title: "Late", at: 195), Self.row(Self.secondID, title: "Second", at: 200)],
            toSubscription: 2
        )
        #expect(await waitUntil {
            let late = try? await env.memoryStore.load(ownerUserID: Self.userID, memoryID: Self.thirdID)
            return late?.snapshot.title == "Late"
        })
        let kept = SyncCursor(updatedAt: Date(timeIntervalSince1970: 200), tieID: Self.secondID)
        #expect(await Self.storedCursor(env) == kept)
        await Self.stop(task)
    }

    /// The window read after a relaunch returns a page that ends at the stored cursor. More rows
    /// may follow it, so the feed reads on from the cursor until a page comes back empty.
    @Test func aPageThatEndsAtTheStoredCursorIsReadPast() async throws {
        let env = Self.makeEnvironment()
        try await env.stateStore.markSucceeded(
            ownerUserID: Self.userID,
            scope: SyncStreamScope(kind: .couple, id: Self.coupleID),
            streamKey: .memories,
            cursor: SyncCursor(updatedAt: Date(timeIntervalSince1970: 200), tieID: Self.secondID),
            at: Date()
        )
        let task = Task { await env.feed.run(session: env.session, live: env.live) }
        #expect(await waitUntil { env.transport.openCount == 1 })
        try await env.transport.send(
            [Self.row(Self.firstID, title: "First", at: 195), Self.row(Self.secondID, title: "Second", at: 200)],
            toSubscription: 0
        )
        #expect(await waitUntil { env.transport.openCount == 2 })
        let exact = try await env.transport.args(ofSubscription: 1)
        #expect(exact["p_updated_after"] == "\"1970-01-01T00:03:20.000Z\"")
        #expect(exact["p_cursor_memory_id"] == "\"\(Self.secondID.uuidString)\"")

        try await env.transport.send([Self.row(Self.thirdID, title: "Third", at: 300)], toSubscription: 1)
        #expect(await waitUntil { env.transport.openCount == 3 })
        try await env.transport.send([], toSubscription: 2)
        #expect(await waitUntil {
            await Self.storedCursor(env) == SyncCursor(updatedAt: Date(timeIntervalSince1970: 300), tieID: Self.thirdID)
        })
        #expect(env.transport.openCount == 3)
        await Self.stop(task)
    }

    @Test func aLiveUpdateFromThePartnerIsSavedAndAHiddenMemoryLeavesTheTimeline() async throws {
        let env = Self.makeEnvironment()
        let task = Task { await env.feed.run(session: env.session, live: env.live) }
        #expect(await waitUntil { env.transport.openCount == 1 })
        try await env.transport.send([Self.row(Self.firstID, title: "First", at: 100)], toSubscription: 0)
        #expect(await waitUntil { env.transport.openCount == 2 })

        try await env.transport.send([Self.row(Self.thirdID, title: "Partner's", at: 300)], toSubscription: 1)
        #expect(await waitUntil {
            ((try? await env.memoryStore.load(ownerUserID: Self.userID, includeHidden: false)) ?? []).count == 2
        })

        try await env.transport.send(
            [
                Self.row(
                    Self.thirdID,
                    title: "Partner's",
                    at: 400,
                    revision: 2,
                    deletedAt: Date(timeIntervalSince1970: 400)
                )
            ],
            toSubscription: 2
        )
        #expect(await waitUntil {
            ((try? await env.memoryStore.load(ownerUserID: Self.userID, includeHidden: false)) ?? []).count == 1
        })
        await Self.stop(task)
    }

    @Test func rowsNeverOverwriteALocalRecordWithQueuedChanges() async throws {
        let env = Self.makeEnvironment()
        try await env.memoryStore.saveRemote(
            [Self.row(Self.firstID, title: "Mine", at: 50)],
            ownerUserID: Self.userID,
            mergePolicy: .overwriteLocalChanges
        )
        var local = try #require(await env.memoryStore.load(ownerUserID: Self.userID, memoryID: Self.firstID))
        local.syncStatus = .dirty
        try await env.memoryStore.saveLocal(local)
        let task = Task { await env.feed.run(session: env.session, live: env.live) }
        #expect(await waitUntil { env.transport.openCount == 1 })

        try await env.transport.send(
            [
                Self.row(Self.firstID, title: "Server", at: 100, revision: 2),
                Self.row(Self.secondID, title: "Other", at: 200)
            ],
            toSubscription: 0
        )
        #expect(await waitUntil { env.transport.openCount == 2 })

        let kept = try #require(await env.memoryStore.load(ownerUserID: Self.userID, memoryID: Self.firstID))
        #expect(kept.snapshot.title == "Mine")
        #expect(kept.syncStatus == .dirty)
        let added = try await env.memoryStore.load(ownerUserID: Self.userID, memoryID: Self.secondID)
        #expect(added?.snapshot.title == "Other")
        await Self.stop(task)
    }

    @Test func stopsWritingAfterCancellation() async throws {
        let env = Self.makeEnvironment()
        let task = Task { await env.feed.run(session: env.session, live: env.live) }
        #expect(await waitUntil { env.transport.openCount == 1 })

        await Self.stop(task)
        try await env.transport.send([Self.row(Self.firstID, title: "Late", at: 100)], toSubscription: 0)
        try? await Task.sleep(for: .milliseconds(50))

        #expect(try await env.memoryStore.load(ownerUserID: Self.userID, includeHidden: true).isEmpty)
        #expect(await Self.storedCursor(env) == SyncCursor())
        #expect(env.transport.openCount == 1)
    }
}

extension MemoryLiveFeedTests {
    @Test func missingPriorKeyDoesNotStopTheNextSubscriptionOrKeepAnOldTitle() async throws {
        let env = Self.makeEnvironment()
        let old = Self.row(Self.firstID, title: "Old title", at: 100)
        try await env.memoryStore.saveRemote([old], ownerUserID: Self.userID)
        let task = Task { await env.feed.run(session: env.session, live: env.live) }
        defer { task.cancel() }
        try await env.transport.send([old], toSubscription: 0, earlier: Self.firstID)
        try await env.transport.send([Self.row(Self.secondID, title: "Now", at: 200)], toSubscription: 1)
        #expect(await waitUntil { env.transport.openCount == 3 })
        let first = try await env.memoryStore.load(ownerUserID: Self.userID, memoryID: Self.firstID)
        let second = try await env.memoryStore.load(ownerUserID: Self.userID, memoryID: Self.secondID)
        #expect(first?.snapshot.isUnavailable == true && first?.snapshot.title == nil)
        #expect(second?.snapshot.title == "Now")
        let expected = SyncCursor(updatedAt: Date(timeIntervalSince1970: 200), tieID: Self.secondID)
        #expect(await Self.storedCursor(env) == expected)
        await Self.stop(task)
    }
}
