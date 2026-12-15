#if os(iOS) || canImport(ConvexMobile)
import Foundation
import Synchronization
import Testing
#if os(iOS)
import SwiftUI
#endif
@testable import PaeoniaApp

/// Both accounts can read this note. Only the account that opened a particular
/// subscription or request may receive its response.
struct EncryptionLockoutTests {
    enum Transition: CaseIterable, Sendable {
        case lock, signOut, switchAccount, unlockAgain
    }

    private struct Notes: Decodable, Sendable {
        struct Note: Decodable, Sendable {
            let text: String
        }

        let notes: [Note]
    }

    private struct Device: Sendable {
        let keys = PaeoniaEncryption.inMemory()
        let owner: EncryptionSession
        let partner: EncryptionSession
        let page: Data

        var response: Data { Data(#"{"status":"success","value":"#.utf8) + page + Data("}".utf8) }

        init() throws {
            let pair = EncryptionFixture.Pair()
            let author = PaeoniaEncryption.inMemory()
            owner = pair.session(for: pair.bob)
            partner = pair.session(for: pair.alice)
            author.install(partner)
            keys.install(owner)
            let user = pair.alice.id.encryptionID
            let revision = UUID().encryptionID
            let text = try author.sealText(
                "Walk at sunset", for: ContentBinding("note", object: user, revision: revision)
            )
            page = try JSONSerialization.data(withJSONObject: [
                "couple_id": pair.couple.encryptionID, "stories": [],
                "notes": [[
                    "user_id": user, "text_revision": revision, "text": text,
                    "created_at": "2026-12-14T00:00:00.000Z",
                ]],
            ])
        }

        func change(_ transition: Transition) throws {
            switch transition {
            case .lock: keys.lock()
            case .signOut: try keys.purge()
            case .switchAccount: keys.install(partner)
            case .unlockAgain:
                keys.lock()
                keys.install(owner)
            }
        }
    }

    private static let feed = "stories:get_stories"

    @Test func cachedKeysCannotRequestAnotherPageOrStartAnUpload() async throws {
        let device = try Device()
        device.keys.installOffline(device.owner)
        let source = LiveSource()
        source.frames.continuation.yield(.value(device.page))
        source.frames.continuation.finish()
        let live = LiveQueryService(transport: source, encryption: device.keys)
        var pages = live.subscribe(Self.feed, as: Notes.self).makeAsyncIterator()
        #expect(await pages.next() == nil)
        let endpoint = try Endpoint { device.response }
        defer { endpoint.close() }
        let client = endpoint.client(encryption: device.keys)
        await #expect(throws: ContentProtectionError.locked) {
            let _: Notes = try await client.query(Self.feed)
        }
        await #expect(throws: ContentProtectionError.locked) {
            _ = try await client.upload(Data([1]), contentType: "application/octet-stream", to: endpoint.url)
        }
        await #expect(throws: ContentProtectionError.locked) {
            let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
            _ = try await client.upload(fromFile: file, contentType: "application/octet-stream", to: endpoint.url)
        }
        #expect(endpoint.requests == 0)
        device.keys.install(device.owner)
        let recovered: Notes = try await client.query(Self.feed)
        #expect(recovered.notes.count == 1)
        #expect(endpoint.requests == 1)
    }

    @Test(arguments: Transition.allCases)
    func aLivePageAlreadyWaitingForItsReaderCannotOutliveTheSession(_ transition: Transition) async throws {
        let device = try Device()
        let source = LiveSource()
        let drained = AsyncStream<Void>.makeStream()
        let live = LiveQueryService(transport: source, encryption: device.keys, sleep: { _ in
            // The service reached its reconnect delay after forwarding both pages.
            drained.continuation.finish()
            throw CancellationError()
        })
        var events = live.subscribe(Self.feed, as: Notes.self).makeAsyncIterator()
        source.frames.continuation.yield(.value(device.page))
        guard case let .value(first) = await events.next() else {
            Issue.record("The authorized session never received its first page")
            return
        }
        #expect(first.notes.map(\.text) == ["Walk at sunset"])
        source.frames.continuation.yield(.value(device.page))
        source.frames.continuation.finish()
        var end = drained.stream.makeAsyncIterator()
        _ = await end.next()

        try device.change(transition)

        let result = await events.next()
        #expect(result == nil)
    }

    @Test func aDirectoryRefreshKeepsTheSubscriptionButAReplacementAccountCannotUseIt() async throws {
        let device = try Device()
        let source = LiveSource()
        let live = LiveQueryService(
            transport: source, encryption: device.keys, sleep: { _ in throw CancellationError() }
        )
        var events = live.subscribe(Self.feed, as: Notes.self).makeAsyncIterator()
        device.keys.install(device.owner)
        source.frames.continuation.yield(.value(device.page))
        guard case let .value(first) = await events.next() else {
            Issue.record("Refreshing unchanged keys disconnected the reader")
            return
        }
        #expect(first.notes.first?.text == "Walk at sunset")

        try device.change(.switchAccount)
        source.frames.continuation.yield(.value(device.page))
        source.frames.continuation.finish()
        let late = await events.next()
        #expect(late == nil)
    }

    @Test(arguments: Transition.allCases)
    func aPendingHTTPReadCannotReturnAPreviousSessionsNote(_ transition: Transition) async throws {
        let device = try Device()
        let endpoint = try Endpoint {
            try device.change(transition)
            return device.response
        }
        defer { endpoint.close() }
        let client = endpoint.client(encryption: device.keys)

        await #expect(throws: ContentProtectionError.revoked) {
            let _: Notes = try await client.query(Self.feed)
        }
        #expect(endpoint.requests == 1)
    }

    @Test(arguments: [false, true]) func droppedReadRequiresTheSameSession(relock: Bool) async throws {
        let device = try Device()
        let first = Mutex(true)
        let endpoint = try Endpoint {
            let drop = first.withLock { pending in
                defer { pending = false }
                return pending
            }
            if !drop { return device.response }
            if relock { try device.change(.unlockAgain) }
            throw URLError(.networkConnectionLost)
        }
        defer { endpoint.close() }
        let client = endpoint.client(encryption: device.keys)
        if relock {
            await #expect(throws: ContentProtectionError.revoked) {
                let _: Notes = try await client.query(Self.feed)
            }
            #expect(endpoint.requests == 1)
        } else {
            let page: Notes = try await client.query(Self.feed)
            #expect(page.notes.first?.text == "Walk at sunset")
            #expect(endpoint.requests == 2)
        }
    }

    @Test func aDroppedNoteResponseCannotReplayTheMutation() async throws {
        let device = try Device()
        let endpoint = try Endpoint { throw URLError(.networkConnectionLost) }
        defer { endpoint.close() }
        let gateway = LiveStoriesGateway(client: endpoint.client(encryption: device.keys))
        await #expect(throws: URLError.self) {
            try await gateway.setNote("Walk at sunset", operation: .init(clientID: UUID(), clientSequence: 1))
        }
        #expect(endpoint.requests == 1)
    }

    @Test func aDirectoryRefreshPreservesAnAuthorizedHTTPRead() async throws {
        let device = try Device()
        let endpoint = try Endpoint {
            device.keys.install(device.owner)
            return device.response
        }
        defer { endpoint.close() }
        let page: Notes = try await endpoint.client(encryption: device.keys).query(Self.feed)
        #expect(page.notes.map(\.text) == ["Walk at sunset"])
        #expect(endpoint.requests == 1)
    }

    @Test func aQueuedNoteCannotLeaveAfterLockAndUnlockDuringTokenRefresh() async throws {
        let device = try Device()
        let endpoint = try Endpoint { Data(#"{"status":"success","value":null}"#.utf8) }
        defer { endpoint.close() }
        let refreshed = Mutex(false)
        let client = endpoint.client(encryption: device.keys) {
            try device.change(.unlockAgain)
            refreshed.withLock { $0 = true }
            return "synthetic"
        }
        let gateway = LiveStoriesGateway(client: client)
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)

        await #expect(throws: ContentProtectionError.revoked) {
            try await PaeoniaEncryption.$pendingIdentity.withValue(device.owner.identity) {
                try await gateway.setNote("Walk at sunset", operation: operation)
            }
        }
        #expect(refreshed.withLock { $0 })
        #expect(endpoint.requests == 0)
    }

    @Test func aQueuedReceiptCannotLeaveAfterLockAndUnlockDuringTokenRefresh() async throws {
        let device = try Device()
        let endpoint = try Endpoint { Data(#"{"status":"success","value":{"committed":true}}"#.utf8) }
        defer { endpoint.close() }
        let client = endpoint.client(encryption: device.keys) {
            try device.change(.unlockAgain)
            return "synthetic"
        }
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)

        await #expect(throws: ContentProtectionError.revoked) {
            try await PaeoniaEncryption.$pendingIdentity.withValue(device.owner.identity) {
                try await client.acknowledgment(operation, "set_note", UUID())
            }
        }
        #expect(endpoint.requests == 0)
    }
}

extension EncryptionLockoutTests {
    @Test(arguments: [false, true])
    func aLockDuringAFeedWriteDropsQueuedPagesAndTheirCursor(saveCursor: Bool) async throws {
        let device = try Device()
        let open = try ContentWire.live(device.page, path: Self.feed, encryption: device.keys)
        let page = try PaeoniaConvexClient.decoder.decode(Notes.self, from: open)
        let pager = LiveFeedOverlap.Pager<Int>(
            position: { LiveFeedPosition(updatedAt: Date(timeIntervalSince1970: 1), id: String($0)) },
            rereadingWindow: { $0 }
        )
        let pulled = Mutex(0)
        let forwarded = AsyncStream<Void>.makeStream()
        let input = AsyncStream<LiveResult<Notes>>(unfolding: {
            let index = pulled.withLock {
                $0 += 1
                return $0
            }
            guard index > 2 else { return .value(page) }
            // Asking for a third page means the reader already forwarded the second.
            forwarded.continuation.finish()
            return nil
        })
        let storedNotes = Mutex<[String]>([])
        let cursor = Mutex<Int?>(nil)
        await pager.follow(
            from: nil, encryption: device.keys,
            subscribe: { _ in input },
            apply: { result in
                storedNotes.withLock { $0.append(contentsOf: result.notes.map(\.text)) }
                var waiting = forwarded.stream.makeAsyncIterator()
                _ = await waiting.next()
                device.keys.lock()
                device.keys.install(device.owner)
                return .saved(last: saveCursor ? 1 : nil)
            },
            keep: { position in
                cursor.withLock { $0 = position }
                return true
            }
        )
        #expect(storedNotes.withLock { $0 } == ["Walk at sunset"])
        #expect(cursor.withLock { $0 } == nil)
    }
}

#if os(iOS)
extension EncryptionLockoutTests {
    @Test func anAccountChangeCannotRepopulateThePreviousOwnersStoryCache() async throws {
        let device = try Device()
        let source = LiveSource()
        let live = LiveQueryService(
            transport: source, encryption: device.keys, sleep: { _ in throw CancellationError() }
        )
        let cache = InMemoryStoriesCache()
        let owner = device.owner.identity
        let session = SyncSession(userID: owner.userID, activeCoupleID: owner.coupleID)
        let task = Task { await StoriesLiveFeed(cache: cache).run(session: session, live: live) }
        defer { task.cancel() }
        source.frames.continuation.yield(.value(device.page))
        try #require(await waitUntil {
            await cache.snapshot(ownerUserID: owner.userID).notes.first?.text == "Walk at sunset"
        })

        // Keep the cache generation unchanged. Only the session change can stop a late write.
        await cache.save(StoriesSnapshot(), ownerUserID: owner.userID)
        try device.change(.switchAccount)
        source.frames.continuation.yield(.value(device.page))
        source.frames.continuation.finish()
        await task.value

        #expect(await cache.snapshot(ownerUserID: owner.userID) == StoriesSnapshot())
        #expect(await cache.snapshot(ownerUserID: device.partner.identity.userID) == StoriesSnapshot())
    }

    @MainActor
    @Test func aPairedAccountWithoutKeysHoldsLinksAndManualRefresh() async throws {
        let sync = TestPaeoniaSyncService()
        let model = Self.pairedModel(sync: sync)
        await model.start(deferringSyncUntilLaunchCompletes: true)
        try #require(model.state == .paired)
        let root = RootView(
            deepLink: .constant(.memories),
            viewModel: model,
            locationViewModel: LocationMapViewModel(
                visibilityStore: InMemoryLocationVisibilityRepository(),
                ownLocationStore: InMemoryOwnLocationSnapshotRepository(),
                pendingOperationStore: InMemoryPendingSyncOperationRepository(),
                locationCapture: StubLocationCapture(error: CancellationError())
            ),
            widgetCanvasSync: NoOpWidgetCanvasSync(),
            widgetPushRegistration: NoOpWidgetPushRegistration(),
            featureDependencies: RootFeatureDependencies(settingsPrivacyService: nil)
        )
        #expect(!root.mayPresentProtectedContent)
        #expect(root.deepLinkDelivery.link == .memories)
        #expect(root.deepLinkDelivery.isHeldByAppLock)
        #expect(root.deepLinkForTabs.wrappedValue == nil)
        await model.refreshFromHomePull()
        #expect(await sync.runOnceReasons.isEmpty)
    }

    @MainActor private static func pairedModel(sync: TestPaeoniaSyncService) -> RootViewModel {
        let owner = UUID()
        let session = AuthSession.test(id: owner.uuidString, profileStatus: .complete)
        let remote = RemoteAuthSession.test(provider: .apple)
        let gateway = FakeAuthGateway(
            remoteSession: remote,
            profile: .test(userID: owner.uuidString, onboardingCompletedAt: Date()),
            launchAccess: .pairedForFlowTest(ownerUserID: owner)
        )
        let cache = FakeAuthSessionCache(session: session, accountID: remote.accountID)
        return RootViewModel(
            syncService: sync,
            authService: ClerkAuthService(gateway: gateway, sessionCache: cache),
            accessRouteService: ScriptedAccessRouteService([.pairedForFlowTest(ownerUserID: owner)]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            inviteStore: TestPairingInviteStore(),
            pairingCelebrationStore: TestPairingCelebrationStore(),
            systemSideEffects: NoOpRootSystemSideEffects(),
            deviceOwnerStore: InMemoryRootDeviceOwnerStore(ownerUserID: owner.uuidString),
            authProviderSessionIsActive: { true }
        )
    }
}
#endif

private nonisolated struct LiveSource: LiveQueryTransport {
    let frames = AsyncThrowingStream<LiveTransportEvent, any Error>.makeStream()

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        frames.stream
    }
}

private nonisolated final class Endpoint: Sendable {
    let url: URL
    let session: URLSession
    private let count = Mutex(0)
    var requests: Int { count.withLock { $0 } }

    init(response: @escaping @Sendable () throws -> Data) throws {
        let host = UUID().encryptionID + ".invalid"
        url = try #require(URL(string: "https://" + host))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LocalResponse.self]
        session = URLSession(configuration: configuration)
        LocalResponse.handlers.withLock { handlers in
            handlers[host] = { [weak self] in
                self?.count.withLock { $0 += 1 }
                return try response()
            }
        }
    }

    func client(
        encryption: PaeoniaEncryption,
        token: @escaping PaeoniaConvexClient.TokenProvider = { "synthetic" }
    ) -> PaeoniaConvexClient {
        PaeoniaConvexClient(deploymentURL: url, session: session, encryption: encryption, tokenProvider: token)
    }

    func close() {
        session.invalidateAndCancel()
        LocalResponse.handlers.withLock { $0[url.host ?? ""] = nil }
    }

    private final class LocalResponse: URLProtocol, @unchecked Sendable {
        static let handlers = Mutex<[String: @Sendable () throws -> Data]>([:])

        override static func canInit(with _: URLRequest) -> Bool { true }
        override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            do {
                guard let url = request.url, let host = url.host, let handle = Self.handlers.withLock({ $0[host] }),
                      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
                else {
                    throw URLError(.badURL)
                }
                let body = try handle()
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }
}
#endif
