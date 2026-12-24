import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// A signed-in, paired launch whose `identity:launch` reply this phone throws away. The server
/// answered, so the person stays on Home with the profile this phone checked before.
@MainActor
struct RootViewModelLaunchReplyTests {
    enum Reply: CaseIterable, Sendable {
        /// The first key check installs this phone's keys while the launch call is open.
        case keysArriveDuringTheCall
        /// The reply carries a name the partner sealed in this person's place.
        case forgedName
    }

    @Test(arguments: Reply.allCases)
    func aLaunchReplyThePhoneCannotOpenKeepsTheSignedInPersonOnHome(_ reply: Reply) async throws {
        let pair = EncryptionFixture.Pair()
        let me = pair.alice
        let keys = PaeoniaEncryption.inMemory()
        let author = PaeoniaEncryption.inMemory()
        let revision = UUID()
        let name: String
        switch reply {
        case .keysArriveDuringTheCall:
            author.install(pair.session(for: me))
            name = try author.sealText("Ada", for: ProfileProtection.nameBinding(me.id, revision))
        case .forgedName:
            keys.install(pair.session(for: me))
            author.install(pair.session(for: pair.bob))
            name = try author.sealText("Mallory", for: ProfileProtection.nameBinding(me.id, revision))
        }
        let body = try Self.launchReply(user: me.id, name: name, revision: revision)
        let endpoint = try LaunchEndpoint {
            if reply == .keysArriveDuringTheCall { keys.install(pair.session(for: me)) }
            return body
        }
        defer { endpoint.close() }

        let session = AuthSession.test(id: me.id.uuidString, profileStatus: .complete)
        let remote = RemoteAuthSession.test(provider: .apple)
        let launch = LiveAuthGateway(client: endpoint.client(encryption: keys))
        let gateway = FakeAuthGateway(
            remoteSession: remote,
            profile: .test(userID: me.id.uuidString, onboardingCompletedAt: Date()),
            launch: { try await launch.loadLaunch() }
        )
        let cache = FakeAuthSessionCache(session: session, accountID: remote.accountID)
        let viewModel = try await Self.savedPairedLaunch(
            user: me.id, auth: ClerkAuthService(gateway: gateway, sessionCache: cache)
        )

        await viewModel.start()

        #expect(endpoint.requests == 1)
        #expect(viewModel.state == .paired)
        #expect(viewModel.notice == nil)
        #expect(viewModel.currentSession?.displayName == session.displayName)
        #expect(await cache.currentSession == session)
    }

    /// The saved paired state on this phone shows Home while the launch call is open.
    private static func savedPairedLaunch(user: UUID, auth: ClerkAuthService) async throws -> RootViewModel {
        let saved = InMemoryAccessSyncSnapshotRepository()
        try await saved.save(.testPaired(ownerUserID: user, partnerDisplayName: "Riley"))
        return RootViewModel(
            syncService: TestPaeoniaSyncService(),
            authService: auth,
            accessRouteService: ScriptedAccessRouteService([.pairedForFlowTest(ownerUserID: user)]),
            accessSnapshotStore: saved,
            inviteStore: TestPairingInviteStore(),
            pairingCelebrationStore: TestPairingCelebrationStore(),
            systemSideEffects: NoOpRootSystemSideEffects(),
            deviceOwnerStore: InMemoryRootDeviceOwnerStore(ownerUserID: user.uuidString)
        )
    }

    private static func launchReply(user: UUID, name: String, revision: UUID) throws -> Data {
        let encoder = PaeoniaConvexClient.encoder
        let profileData = try encoder.encode(
            RemoteProfile.test(userID: user.uuidString, displayName: name, onboardingCompletedAt: Date())
        )
        var profile = try #require(try JSONSerialization.jsonObject(with: profileData) as? [String: Any])
        profile["name_revision"] = revision.uuidString
        let access = try JSONSerialization.jsonObject(
            with: encoder.encode(RemoteAccessSnapshot.pairedForFlowTest(ownerUserID: user))
        )
        return try JSONSerialization.data(withJSONObject: [
            "status": "success", "value": ["profile": profile, "access": access],
        ])
    }
}

/// Answers every call on its own host with one reply.
private nonisolated final class LaunchEndpoint: Sendable {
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

    func client(encryption: PaeoniaEncryption) -> PaeoniaConvexClient {
        PaeoniaConvexClient(deploymentURL: url, session: session, encryption: encryption) { "synthetic" }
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
