import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// A name sealed before Alice starts over stays authentic but unreadable. Only then may her device
/// replace that exact revision with the provider's name. A readable name is never replaced.
@Suite(.serialized)
nonisolated struct ProfileNameContinuityTests {
    typealias Row = [String: Any]

    struct Login {
        let encryption: PaeoniaEncryption
        let device: UUID
        let signer: VerifiedSigner
    }

    struct Fixture {
        let pair = EncryptionFixture.Pair()
        let original: String
        let revision = UUID()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

        init() throws {
            let before = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "old")))
            before.install(pair.session(for: pair.alice))
            original = try before.sealText(
                "Ada Original", for: ProfileProtection.nameBinding(pair.alice.id, revision)
            )
        }

        /// Alice's next login after reacceptance. A started-over key cannot open the earlier archive,
        /// a rotation or recovered earlier key still can. The earlier device stays a historical signer.
        func after(keepsEarlierKey: Bool, knowsEarlierDevice: Bool = true) -> Login {
            let archive = UUID()
            let key = SymmetricKey(size: .bits256)
            let device = UUID()
            let signing = P256.Signing.PrivateKey()
            let alice = pair.alice
            let signer = VerifiedSigner(author: alice.id, archive: archive, key: signing.publicKey)
            var signers = [device: signer, pair.bob.device: pair.bob.signer]
            if knowsEarlierDevice {
                signers[alice.device] = VerifiedSigner(
                    author: alice.id, archive: alice.archive, key: alice.signing.publicKey, retired: true
                )
            }
            let encryption = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "new")))
            encryption.install(EncryptionSession(
                identity: EncryptionIdentity(
                    userID: alice.id, deviceID: device, coupleID: pair.couple, partnerID: pair.bob.id,
                    epochID: pair.epoch
                ),
                archiveID: archive, archiveKey: key, signingKey: signing,
                archives: keepsEarlierKey ? [archive: key, alice.archive: alice.key] : [archive: key],
                epochs: [pair.epoch: pair.shared], signers: signers, hasReplacedKeys: true
            ))
            return Login(encryption: encryption, device: device, signer: signer)
        }

        /// Bob after reacceptance, who knows Alice's new device.
        func bob(knowing login: Login) -> PaeoniaEncryption {
            let base = pair.session(for: pair.bob)
            var signers = base.signers
            signers[login.device] = login.signer
            let bob = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "bob")))
            bob.install(EncryptionSession(
                identity: base.identity, archiveID: base.archiveID, archiveKey: base.archiveKey,
                signingKey: base.signingKey, archives: base.archives, epochs: base.epochs, signers: signers
            ))
            return bob
        }

        var originalState: Row { state(name: original, revision: revision) }

        func state(name: String?, revision: UUID?, shared: Bool = false) -> Row {
            [
                "user_id": pair.alice.id.uuidString, "display_name": name.map { $0 as Any } ?? NSNull(),
                "name_revision": revision.map { $0.uuidString as Any } ?? NSNull(), "couple_id": pair.couple.uuidString,
                "shared": shared,
            ]
        }
    }

    private func connect(_ encryption: PaeoniaEncryption, state: Row) throws -> (PaeoniaConvexClient, URLSession) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NameTransport.self]
        let session = URLSession(configuration: configuration)
        NameTransport.reset(state: try JSONSerialization.data(withJSONObject: ["status": "success", "value": state]))
        let client = PaeoniaConvexClient(
            deploymentURL: try #require(URL(string: "https://names.test")), session: session, encryption: encryption,
            tokenProvider: { "test" }
        )
        return (client, session)
    }

    @Test func startingOverReplacesOnlyTheVerifiedUnreadableRevision() async throws {
        let fixture = try Fixture()
        let login = fixture.after(keepsEarlierKey: false)
        let alice = login.encryption
        #expect(try ProfileProtection.ownNameIsLost(fixture.original, revision: fixture.revision, encryption: alice))
        let (client, session) = try connect(alice, state: fixture.originalState)
        defer { session.invalidateAndCancel() }

        // The lost name is not shared, then the provider's name replaces it.
        try await client.shareProfileNameIfNeeded()
        #expect(try await client.seedProfileNameIfAbsent("  Ada \n Provider "))
        let requests = try NameTransport.messages()
        #expect(requests.compactMap { $0["path"] as? String } == [
            "identity:get_profile_name_share", "identity:get_profile_name_share", "identity:set_profile_name",
        ])
        let args = try #require(requests.last?["args"] as? Row)
        #expect(Set(args.keys) == [
            "p_display_name", "p_name_revision", "p_shared_display_name", "p_replaces_revision",
        ])
        #expect(args["p_replaces_revision"] as? String == fixture.revision.encryptionID)
        let revision = try #require(UUID(uuidString: args["p_name_revision"] as? String ?? ""))
        #expect(revision != fixture.revision)
        let personal = try #require(args["p_display_name"] as? String)
        #expect(try ProfileProtection.openOwnName(personal, revision: revision, encryption: alice) == "Ada Provider")
        let shared = try #require(args["p_shared_display_name"] as? String)
        let bob = fixture.bob(knowing: login)
        let binding = ProfileProtection.sharedNameBinding(fixture.pair.alice.id, revision, epoch: fixture.pair.epoch)
        #expect(try bob.openText(shared, for: binding, author: fixture.pair.alice.id) == "Ada Provider")

        let text = try #require(String(data: JSONSerialization.data(withJSONObject: requests), encoding: .utf8))
        #expect(!text.contains("Ada Provider") && !text.contains("Ada Original"))
    }

    @Test func aRotationOrRecoveredEarlierKeyKeepsTheOriginalName() async throws {
        let fixture = try Fixture()
        let login = fixture.after(keepsEarlierKey: true)
        let alice = login.encryption
        #expect(try !ProfileProtection.ownNameIsLost(fixture.original, revision: fixture.revision, encryption: alice))
        let (client, session) = try connect(alice, state: fixture.originalState)
        defer { session.invalidateAndCancel() }
        #expect(try await client.seedProfileNameIfAbsent("Ada Provider") == false)

        // The original, not the provider's name, goes to the partner for the new epoch.
        try await client.shareProfileNameIfNeeded()
        let requests = try NameTransport.messages()
        #expect(requests.compactMap { $0["path"] as? String } == [
            "identity:get_profile_name_share", "identity:get_profile_name_share", "identity:share_profile_name",
        ])
        let shared = try #require((requests.last?["args"] as? Row)?["p_shared_display_name"] as? String)
        let bob = fixture.bob(knowing: login)
        let binding = ProfileProtection.sharedNameBinding(
            fixture.pair.alice.id, fixture.revision, epoch: fixture.pair.epoch
        )
        #expect(try bob.openText(shared, for: binding, author: fixture.pair.alice.id) == "Ada Original")
    }

    @Test func anUnverifiableOrLockedNameIsNeverTreatedAsLost() async throws {
        let fixture = try Fixture()
        let stranger = fixture.after(keepsEarlierKey: false, knowsEarlierDevice: false).encryption
        #expect(throws: ContentProtectionError.unverified) {
            _ = try ProfileProtection.ownNameIsLost(fixture.original, revision: fixture.revision, encryption: stranger)
        }
        let swapped = fixture.after(keepsEarlierKey: false).encryption
        #expect(throws: ContentProtectionError.self) {
            _ = try ProfileProtection.ownNameIsLost(fixture.original, revision: UUID(), encryption: swapped)
        }
        let (client, session) = try connect(stranger, state: fixture.originalState)
        defer { session.invalidateAndCancel() }
        await #expect(throws: ContentProtectionError.unverified) { try await client.seedProfileNameIfAbsent("Ada") }
        swapped.lock()
        #expect(throws: ContentProtectionError.locked) {
            _ = try ProfileProtection.ownNameIsLost(fixture.original, revision: fixture.revision, encryption: swapped)
        }
        #expect(try NameTransport.messages().compactMap { $0["path"] as? String } == [
            "identity:get_profile_name_share",
        ])
    }

    @Test func withoutAnyNameTheSeedOnlyFillsAnEmptyAccount() async throws {
        let fixture = try Fixture()
        let alice = fixture.after(keepsEarlierKey: false).encryption
        let (client, session) = try connect(alice, state: fixture.state(name: nil, revision: nil))
        defer { session.invalidateAndCancel() }
        #expect(try await client.seedProfileNameIfAbsent("   ") == false)
        #expect(try await client.seedProfileNameIfAbsent("Ada"))
        let args = try #require(try NameTransport.messages().last?["args"] as? Row)
        #expect(args["p_if_absent"] as? Bool == true && args["p_replaces_revision"] == nil)
    }

    @Test func aNicknameSealedToTheLostKeyShowsAsNoneAndIsNotRestored() throws {
        let fixture = try Fixture()
        let before = PaeoniaEncryption(retries: ContentRetryStore(directory: fixture.directory.appending(path: "nick")))
        before.install(fixture.pair.session(for: fixture.pair.alice))
        let revision = UUID()
        let nickname = try before.sealText(
            "Bobby", for: ProfileProtection.nicknameBinding(fixture.pair.couple, revision)
        )
        let state: Row = [
            "couple_id": fixture.pair.couple.uuidString, "partner_user_id": fixture.pair.bob.id.uuidString,
            "partner_account_name": NSNull(), "partner_name_revision": NSNull(),
            "partner_nickname": nickname, "partner_nickname_revision": revision.uuidString,
        ]
        func shown(_ encryption: PaeoniaEncryption) throws -> Any? {
            var value: Any = [["relationship_state": state]]
            try ProfileProtection.reveal(path: "access:get_access_snapshot", value: &value, encryption: encryption)
            return ((value as? [Row])?.first?["relationship_state"] as? Row)?["partner_nickname"]
        }
        #expect(try shown(fixture.after(keepsEarlierKey: false).encryption) is NSNull)
        #expect(try shown(fixture.after(keepsEarlierKey: true).encryption) as? String == "Bobby")
    }
}

/// Answers every query with one profile name state and every mutation with null.
nonisolated private final class NameTransport: URLProtocol, @unchecked Sendable {
    private struct State: Sendable {
        var state = Data()
        var requests: [Data] = []
    }

    private static let shared = Mutex(State())

    static func reset(state: Data) {
        shared.withLock { $0 = State(state: state) }
    }

    static func messages() throws -> [[String: Any]] {
        try shared.withLock { $0.requests }.map { data in
            try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    // swiftlint:disable static_over_final_class
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    // swiftlint:enable static_over_final_class

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: nil, headerFields: nil
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let body = requestBody()
        let reply = Self.shared.withLock { state -> Data in
            state.requests.append(body)
            return url.lastPathComponent == "query" ? state.state : Data(#"{"status":"success","value":null}"#.utf8)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func requestBody() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&bytes, maxLength: bytes.count)
            if count <= 0 { break }
            result.append(bytes, count: count)
        }
        return result
    }
}
