import Foundation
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
        let endpoint = try Endpoint {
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
