import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Plays pushed JSON into every subscription the feed opens, and records them.
final class RecordingLiveTransport: LiveQueryTransport, @unchecked Sendable {
    let paths = LockedBox<[String]>([])
    let args = LockedBox<[[String: String]]>([])
    private let continuations = LockedBox<[AsyncThrowingStream<LiveTransportEvent, any Error>.Continuation]>([])

    var subscriptionCount: Int {
        // A sender can use a subscription only once its continuation is installed.
        continuations.value.count
    }

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        paths.mutate { $0.append(path) }
        self.args.mutate { $0.append(args) }
        return AsyncThrowingStream { continuation in
            self.continuations.mutate { $0.append(continuation) }
        }
    }

    /// Sends to the newest subscription, like the server pushes to the live one.
    func send(_ value: some Encodable) throws {
        sendEncoded(try PaeoniaConvexClient.encoder.encode(value))
    }

    func sendEncoded(_ data: Data) {
        continuations.value.last?.yield(.value(data))
    }

    /// Fails the newest subscription, like the server refusing it.
    func fail(_ error: any Error) {
        continuations.value.last?.finish(throwing: error)
    }
}

struct AccessLiveFeedTests {
    private let pair = EncryptionFixture.Pair()
    private var ownerUserID: UUID { pair.alice.id }
    private var coupleID: UUID { pair.couple }

    @Test func writesTheSnapshotIntoTheStore() async throws {
        let env = AccessFeedEnv(pair: pair)
        await env.start()

        try env.sendProtected()

        #expect(await waitUntil { (try? await env.store.load(ownerUserID: ownerUserID)) != nil })
        let stored = try await env.store.load(ownerUserID: ownerUserID)
        #expect(stored?.relationshipState?.coupleID == coupleID)
        #expect(stored?.relationshipState?.partnerName.display == "Alex")
        #expect(stored?.coupleEntitlement?.isEntitled == true)
        #expect(stored?.userEntitlement?.userID == ownerUserID)
        #expect(env.transport.paths.value == ["access:get_access_snapshot"])
        await env.stop()
    }

    @Test func aNewNicknameReplacesTheStoredSnapshot() async throws {
        let env = AccessFeedEnv(pair: pair)
        await env.start()
        try env.sendProtected()
        #expect(await waitUntil { (try? await env.store.load(ownerUserID: ownerUserID)) != nil })

        try env.sendProtected(nickname: "Babe")

        #expect(await waitUntil {
            (try? await env.store.load(ownerUserID: ownerUserID))?.relationshipState?.partnerName.display == "Babe"
        })
        await env.stop()
    }

    @Test func partnerChangesReplaceTheStoredSnapshot() async throws {
        let env = AccessFeedEnv(pair: pair)
        await env.start()
        try env.sendProtected()
        #expect(await waitUntil { (try? await env.store.load(ownerUserID: ownerUserID)) != nil })

        try env.sendProtected(name: "Alexandra", startedOn: "2025-01-02")

        #expect(await waitUntil {
            (try? await env.store.load(ownerUserID: ownerUserID))?.relationshipState?.startedOn == "2025-01-02"
        })
        let stored = try await env.store.load(ownerUserID: ownerUserID)
        #expect(stored?.relationshipState?.partnerName.display == "Alexandra")
        await env.stop()
    }

    @Test func storesAnEndedRelationshipAndLostEntitlement() async throws {
        let env = AccessFeedEnv(pair: pair)
        await env.start()

        try env.transport.send([
            RemoteAccessSnapshot.paired(
                ownerUserID: ownerUserID,
                coupleID: coupleID,
                status: .ended,
                memberStatus: .endedNoticePending,
                coupleEntitled: false
            )
        ])

        #expect(await waitUntil { (try? await env.store.load(ownerUserID: ownerUserID)) != nil })
        let stored = try await env.store.load(ownerUserID: ownerUserID)
        #expect(stored?.relationshipState?.needsEndedNotice == true)
        #expect(stored?.coupleEntitlement?.isEntitled == false)
        await env.stop()
    }

    @Test func anUnprotectedNameCannotReachTheLocalStore() async throws {
        let env = AccessFeedEnv(pair: pair)
        await env.start()
        try env.transport.send([
            RemoteAccessSnapshot.paired(ownerUserID: ownerUserID, coupleID: coupleID, partnerNickname: "Unverified")
        ])
        #expect(await waitUntil { (try? await env.store.load(ownerUserID: ownerUserID)) != nil })
        let stored = try await env.store.load(ownerUserID: ownerUserID)
        #expect(stored?.relationshipState?.partnerName.display == nil)
        await env.stop()
    }

    @Test func anUnchangedSnapshotIsNotWrittenAgain() async throws {
        let env = AccessFeedEnv(pair: pair)
        let writes = LockedBox(0)
        let ownerUserID = ownerUserID
        let changes = LocalStoreChanges.changes(in: .access)
        let observer = Task {
            for await change in changes where change.ownerUserID == ownerUserID {
                writes.mutate { $0 += 1 }
            }
        }
        await env.start()
        let snapshot = try env.snapshot()

        env.transport.sendEncoded(snapshot)
        #expect(await waitUntil { writes.value == 1 })
        env.transport.sendEncoded(snapshot)
        env.transport.sendEncoded(snapshot)
        try? await Task.sleep(for: .milliseconds(80))

        #expect(writes.value == 1)
        await env.stop()
        observer.cancel()
    }

    @Test func anEmptyResultStoresAnEmptySnapshot() async throws {
        let env = AccessFeedEnv(pair: pair)
        await env.start()

        try env.transport.send([RemoteAccessSnapshot]())

        #expect(await waitUntil { (try? await env.store.load(ownerUserID: ownerUserID)) != nil })
        let stored = try await env.store.load(ownerUserID: ownerUserID)
        #expect(stored?.relationshipState == nil)
        #expect(stored?.userEntitlement == nil)
        await env.stop()
    }

    @Test func stopsWritingAfterCancel() async throws {
        let env = AccessFeedEnv(pair: pair)
        await env.start()
        await env.stop()

        try env.sendProtected()
        try? await Task.sleep(for: .milliseconds(80))

        #expect(try await env.store.load(ownerUserID: ownerUserID) == nil)
    }
}

private final class AccessFeedEnv: @unchecked Sendable {
    let transport = RecordingLiveTransport()
    let store = InMemoryAccessSyncSnapshotRepository()
    let session: SyncSession
    private let feed: AccessLiveFeed
    private let live: LiveQueryService
    private var task: Task<Void, Never>?

    private let pair: EncryptionFixture.Pair
    private let viewer: PaeoniaEncryption
    private let partner: PaeoniaEncryption
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

    init(pair: EncryptionFixture.Pair) {
        self.pair = pair
        session = SyncSession(userID: pair.alice.id)
        feed = AccessLiveFeed(snapshotStore: store)
        viewer = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "viewer")))
        partner = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "partner")))
        viewer.install(pair.session(for: pair.alice))
        partner.install(pair.session(for: pair.bob))
        live = LiveQueryService(transport: transport, encryption: viewer)
    }

    func sendProtected(name: String = "Alex", nickname: String? = nil, startedOn: String = "2024-06-24") throws {
        transport.sendEncoded(try snapshot(name: name, nickname: nickname, startedOn: startedOn))
    }

    func snapshot(name: String = "Alex", nickname: String? = nil, startedOn: String = "2024-06-24") throws -> Data {
        let source = RemoteAccessSnapshot.paired(
            ownerUserID: pair.alice.id, coupleID: pair.couple, startedOn: startedOn
        )
        let encoded = try PaeoniaConvexClient.encoder.encode(source)
        var row = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var state = try #require(row["relationship_state"] as? [String: Any])
        let revision = UUID()
        let binding = ProfileProtection.sharedNameBinding(pair.bob.id, revision, epoch: pair.epoch)
        state["partner_user_id"] = pair.bob.id.encryptionID
        state["partner_name_revision"] = revision.encryptionID
        state["partner_account_name"] = try partner.sealText(name, for: binding)
        if let nickname {
            let edit = UUID()
            state["partner_nickname_revision"] = edit.encryptionID
            state["partner_nickname"] = try viewer.sealText(
                nickname, for: ProfileProtection.nicknameBinding(pair.couple, edit)
            )
        }
        row["relationship_state"] = state
        return try JSONSerialization.data(withJSONObject: [row])
    }

    func start() async {
        task = Task { [feed, session, live] in await feed.run(session: session, live: live) }
        _ = await waitUntil { [transport] in transport.subscriptionCount == 1 }
    }

    func stop() async {
        task?.cancel()
        await task?.value
        try? FileManager.default.removeItem(at: directory)
    }
}

extension RemoteAccessSnapshot {
    private static let partnerUserID = UUID()

    static func paired(
        ownerUserID: UUID,
        coupleID: UUID,
        partnerDisplayName: String = "Alex",
        partnerNickname: String? = nil,
        startedOn: String = "2024-06-24",
        status: RemoteRelationshipStatus = .active,
        memberStatus: RemoteRelationshipMemberStatus = .active,
        coupleEntitled: Bool = true
    ) -> RemoteAccessSnapshot {
        RemoteAccessSnapshot(
            userEntitlement: RemoteUserEntitlement(
                userID: ownerUserID,
                isEntitled: true,
                source: "storekit",
                status: "active",
                productID: nil,
                billingPeriod: nil,
                currentPeriodEnd: Date(timeIntervalSince1970: 2_000_000_000),
                updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
            ),
            coupleEntitlement: RemoteCoupleEntitlement(
                coupleID: coupleID,
                isEntitled: coupleEntitled,
                coveringUserID: ownerUserID,
                source: "storekit",
                status: coupleEntitled ? "active" : "expired",
                productID: nil,
                billingPeriod: nil,
                currentPeriodEnd: Date(timeIntervalSince1970: 2_000_000_000),
                updatedAt: Date(timeIntervalSince1970: 1_800_000_000)
            ),
            relationshipState: RemoteRelationshipState(
                coupleID: coupleID,
                relationshipStatus: status,
                memberStatus: memberStatus,
                acceptedInvite: false,
                partnerUserID: partnerUserID,
                partnerAccountName: partnerDisplayName,
                partnerNickname: partnerNickname,
                partnerProfilePhotoAssetID: nil,
                startedOn: startedOn,
                endedAt: nil,
                deleteAfter: nil,
                endedNoticeSeenAt: nil
            )
        )
    }
}
