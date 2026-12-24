import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

@MainActor
struct ThreadChatEditRetryTests {
    private let pair = EncryptionFixture.Pair()
    private let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
    private let host = "\(UUID().encryptionID).invalid"
    private let requests = LockedBox<[Data]>([])
    private let session: URLSession
    private let encryption: PaeoniaEncryption
    private let model: ThreadChatViewModel
    private let message: ThreadChatMessage

    init() throws {
        let url = try #require(URL(string: "https://\(host)"))
        MediaStubURLProtocol.register(host: host) { [requests] request in
            requests.mutate { $0.append(request.body) }
            // The server received the first edit but its reply never reached the composer.
            guard requests.value.count > 1 else { return nil }
            return Data(#"{"status":"success","value":null}"#.utf8)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MediaStubURLProtocol.self]
        session = URLSession(configuration: configuration)
        encryption = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        encryption.install(pair.session(for: pair.alice))
        let client = PaeoniaConvexClient(deploymentURL: url, session: session, encryption: encryption) { nil }
        let service = ThreadChatService(
            gateway: LiveThreadChatGateway(client: client, isSignedIn: { true }), cache: InMemoryThreadChatCache(),
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        let participants = DailyChallengeParticipants(
            currentUserID: pair.alice.id, currentDisplayName: "Alice",
            partnerUserID: pair.bob.id, partnerDisplayName: "Bob"
        )
        model = ThreadChatViewModel(
            subject: .couple, coupleID: pair.couple, participants: participants, service: service
        )
        message = ThreadChatMessage(
            id: UUID(), threadID: UUID(), subjectID: ThreadChatSubject.coupleChatID, senderUserID: pair.alice.id,
            body: "Se you soon", createdAt: .now, clientOperationID: nil, delivery: .sent, bodyRevision: UUID()
        )
        model.startEditing(message)
    }

    private func close() {
        session.invalidateAndCancel()
        MediaStubURLProtocol.register(host: host) { _ in nil }
        try? encryption.purge()
    }

    private func retryFiles() throws -> Set<String> {
        let folder = directory.appending(path: pair.alice.id.encryptionID)
        return try Set(FileManager.default.contentsOfDirectory(atPath: folder.path))
    }

    @Test func aLostReplyRetriesTheSameSealedEditAndRetiresItsFilesOnSuccess() async throws {
        defer { close() }
        #expect(await model.saveEdit("  See you soon  ") == .failed)
        #expect(try retryFiles().count == 2)
        #expect(await model.saveEdit("See you soon") == .saved)
        let sent = requests.value
        try #require(sent.count == 2)
        #expect(sent[0] == sent[1])
        #expect(!sent[0].contains(Data("See you soon".utf8)))
        #expect(try retryFiles().isEmpty)
        #expect(model.editTarget == nil)
    }

    @Test func aChangedCorrectionUsesNewNoncesAndStillChecksTheOriginalRevision() async throws {
        defer { close() }
        #expect(await model.saveEdit("See you soon") == .failed)
        let unconfirmed = try retryFiles()
        #expect(await model.saveEdit("See you tonight") == .saved)
        let sent = requests.value
        try #require(sent.count == 2)
        let first = try arguments(sent[0])
        let changed = try arguments(sent[1])
        #expect(first["p_body_revision"] != changed["p_body_revision"])
        for field in ["p_body", "p_message_auth"] {
            let old = try ContentCipher(#require(first[field]))
            let new = try ContentCipher(#require(changed[field]))
            #expect(old.payload.prefix(12) != new.payload.prefix(12))
        }
        #expect(try retryFiles() == unconfirmed)
    }

    private func arguments(_ data: Data) throws -> [String: String] {
        let envelope = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(envelope["path"] as? String == "threads:edit_thread_message")
        let args = try #require(envelope["args"] as? [String: String])
        #expect(args["p_message_id"] == message.id.uuidString)
        #expect(args["p_expected_revision"] == message.bodyRevision?.uuidString)
        return args
    }

    @Test func anOpenEditCannotFollowAnotherAccountOrKeyEpoch() async {
        defer { close() }
        #expect(await model.saveEdit("See you soon") == .failed)
        encryption.install(pair.session(for: pair.bob))
        #expect(await model.saveEdit("See you soon") == .failed)
        let original = pair.session(for: pair.alice)
        let epoch = UUID()
        encryption.install(EncryptionSession(
            identity: EncryptionIdentity(
                userID: pair.alice.id, deviceID: pair.alice.device, coupleID: pair.couple,
                partnerID: pair.bob.id, epochID: epoch
            ),
            archiveID: original.archiveID, archiveKey: original.archiveKey, signingKey: original.signingKey,
            archives: original.archives, epochs: [epoch: SymmetricKey(size: .bits256)], signers: original.signers
        ))
        #expect(await model.saveEdit("See you tonight") == .failed)
        #expect(requests.value.count == 1)
        #expect(model.editTarget?.id == message.id)
    }
}
