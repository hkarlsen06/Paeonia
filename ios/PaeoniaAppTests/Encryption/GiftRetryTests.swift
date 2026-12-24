import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct GiftRetryTests {
    @Test(arguments: [false, true])
    func anAnswerRetryUsesTheCurrentlyVerifiedPair(ownerChangedKeys: Bool) async throws {
        let account = Account()
        defer { account.removeCache() }
        let pair = account.pair
        let owner = account.owner()
        let revision = UUID().encryptionID
        let version = UUID().encryptionID
        let answer = UUID().encryptionID
        let question = UUID().encryptionID
        let text = "Something just for us"
        let personal = try owner.sealText(
            text, for: ContentBinding("first_day_answer", object: version, revision: revision, audience: .personal)
        )
        let pending: Row = [
            "couple_id": pair.couple.encryptionID, "partner_user_id": pair.bob.id.encryptionID,
            "question_version_id": version, "answer_revision": revision, "instance_id": question,
            "answer_id": answer, "answer_text": personal
        ]
        let server = try Transport(pending: pending, done: NSNull())
        defer { server.session.invalidateAndCancel() }
        let first = try server.client(owner)
        await #expect(throws: URLError.self) { try await first.grantFirstDayAnswer() }
        let relaunched = try server.client(account.owner())
        await #expect(throws: URLError.self) { try await relaunched.grantFirstDayAnswer() }
        let replacement = try server.client(account.rotatedOwner(replacingSelf: ownerChangedKeys))
        server.allowDelivery()
        try await replacement.grantFirstDayAnswer()
        try await replacement.grantFirstDayAnswer()
        let attempts = try server.attempts("firstDay:grant_first_day_answer")
        try #require(attempts.count == 3)
        let original = try #require(attempts[0]["p_text"] as? String)
        let latest = try #require(attempts[2]["p_text"] as? String)
        #expect(attempts[1]["p_text"] as? String == original)
        #expect(latest != original && latest != personal)
        #expect(attempts[2]["p_answer_revision"] as? String == revision)
        #expect(try owner.inspect(latest).epoch == account.epoch)
        let object = answer + ":" + question
        let binding = ContentBinding("daily_text", object: object, revision: revision, audience: .gated)
        #expect(try account.partner.openText(latest, for: binding, author: pair.alice.id) == text)
        let data = try JSONSerialization.data(withJSONObject: attempts)
        #expect(!data.contains(Data(text.utf8)) && !data.contains(Data(personal.utf8)))
    }

    @Test(arguments: [false, true])
    func theDrawingGrantRewrapsEveryFieldAndKeepsTheOriginalFile(ownerChangedKeys: Bool) async throws {
        let account = Account()
        defer { account.removeCache() }
        let media = try Drawing(account.owner())
        let server = try Transport(pending: ["items": [try media.row()]], done: ["items": []])
        defer { server.session.invalidateAndCancel() }
        for _ in 0..<2 {
            let first = try server.client(account.owner())
            await #expect(throws: URLError.self) { try await first.rewrapPrePairMedia() }
        }
        let owner = account.rotatedOwner(replacingSelf: ownerChangedKeys)
        let replacement = try server.client(owner)
        server.allowDelivery()
        try await replacement.rewrapPrePairMedia()
        try await replacement.rewrapPrePairMedia()
        let attempts = try server.attempts("media:share_pre_pair_media")
        try #require(attempts.count == 3)
        #expect(NSDictionary(dictionary: attempts[0]).isEqual(to: attempts[1]))
        let old = try #require(attempts[0]["p_shared_descriptor"] as? String)
        let shared = try #require(attempts[2]["p_shared_descriptor"] as? String)
        #expect(shared != old)
        let bounds = try media.bounds(from: attempts[2])
        let prior = try media.bounds(from: attempts[0])
        #expect(prior.sealed != bounds.sealed && prior.accessibilityText != bounds.accessibilityText)
        let description = try #require(bounds.accessibilityText)
        for wire in [shared, bounds.sealed, description] {
            #expect(try owner.inspect(wire).epoch == account.epoch)
        }
        try media.verify(transfer: shared, bounds: bounds, partner: account.partner)
    }

    @Test func aDeliveredDrawingIsNotRewrittenAfterALostReplyAndAKeyChange() async throws {
        let account = Account()
        defer { account.removeCache() }
        let media = try Drawing(account.owner())
        let server = try Transport(pending: ["items": [try media.row()]], done: ["items": []])
        defer { server.session.invalidateAndCancel() }
        let first = try server.client(account.owner())
        server.allowDelivery(loseReply: true)
        await #expect(throws: URLError.self) { try await first.rewrapPrePairMedia() }
        let replacement = try server.client(account.rotatedOwner(replacingSelf: true))
        try await replacement.rewrapPrePairMedia()
        #expect(try server.attempts("media:share_pre_pair_media").count == 1)
    }

    @Test func anOlderPhotoWithoutItsKeyDoesNotBlockAReadableGift() async throws {
        let account = Account()
        defer { account.removeCache() }
        let former = account.owner()
        let author = account.pair.alice.id
        let old = try EncryptedMedia.seal(
            EncryptedMediaTests.photo(), metadata: EncryptedMediaTests.jpeg,
            item: .init(id: UUID(), ownerUserID: author, parentID: author, reserveOperationID: UUID(),
                        purpose: "profile_photo", mediaType: "image"), audience: .personal, encryption: former
        )
        let owner = account.rotatedOwner(replacingSelf: true, keepHistory: false)
        let drawing = try Drawing(owner)
        let photo: Row = ["media": try JSONSerialization.jsonObject(with: JSONEncoder().encode(old.reference))]
        let server = try Transport(pending: ["items": [photo, try drawing.row()]], done: ["items": []])
        defer { server.session.invalidateAndCancel() }
        let client = try server.client(owner)
        server.allowDelivery()
        await #expect(throws: ContentProtectionError.missingKey) { try await client.rewrapPrePairMedia() }
        let sent = try server.attempts("media:share_pre_pair_media")
        try #require(sent.count == 1)
        #expect((sent[0]["p_media_asset_id"] as? String)?.lowercased() == drawing.item.id.encryptionID)
    }

    @Test func aRetryAlwaysStatesWhichDrawingItReadIncludingAnEmptyCanvas() throws {
        let draft = FirstDayDraft(
            startedOn: nil, question: nil, drawing: FirstDayDrawingReference(mediaAssetID: UUID(), revisionID: UUID())
        )
        func encoded(_ draft: FirstDayDraft?) throws -> Row {
            let data = try JSONEncoder().encode(FirstDayDrawingPrecondition(draft))
            return try #require(JSONSerialization.jsonObject(with: data) as? Row)
        }
        #expect(try encoded(nil)["p_expected_revision"] is NSNull)
        #expect(try encoded(draft)["p_expected_revision"] as? String == draft.drawing?.revisionID.uuidString)
        var lost = draft
        lost.drawingUnreadable = true
        #expect(throws: ContentProtectionError.missingKey) { try encoded(lost) }
    }
}

private extension GiftRetryTests {
    typealias Row = [String: Any]

    struct Account {
        let pair = EncryptionFixture.Pair()
        let epoch = UUID()
        let partner = PaeoniaEncryption.inMemory()
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

        func removeCache() { try? FileManager.default.removeItem(at: directory) }

        func owner() -> PaeoniaEncryption {
            let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
            service.install(pair.session(for: pair.alice))
            return service
        }

        func rotatedOwner(replacingSelf: Bool, keepHistory: Bool = true) -> PaeoniaEncryption {
            let replacement = EncryptionFixture.Member()
            let sender = replacingSelf ? replacement : pair.alice
            let reader = replacingSelf ? pair.bob : replacement
            var known = pair.session(for: pair.alice).signers
            known[replacement.device] = VerifiedSigner(
                author: replacingSelf ? pair.alice.id : pair.bob.id,
                archive: replacement.archive, key: replacement.signing.publicKey
            )
            let shared = SymmetricKey(size: .bits256)
            func keys(_ device: EncryptionFixture.Member, account: EncryptionFixture.Member) -> EncryptionSession {
                let other = account.id == pair.alice.id ? pair.bob : pair.alice
                var archives = [device.archive: device.key]
                if keepHistory { archives[account.archive] = account.key }
                var keys = EncryptionSession(
                    identity: EncryptionIdentity(
                        userID: account.id, deviceID: device.device, coupleID: pair.couple,
                        partnerID: other.id, epochID: epoch
                    ),
                    archiveID: device.archive, archiveKey: device.key, signingKey: device.signing,
                    archives: archives, epochs: [epoch: shared], signers: known
                )
                keys.hasReplacedKeys = device.device != account.device
                return keys
            }
            partner.install(keys(reader, account: pair.bob))
            let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
            service.install(keys(sender, account: pair.alice))
            return service
        }
    }

    struct Drawing {
        let original = Data("a synthetic drawing".utf8)
        let item: MediaFileIdentity
        let upload: EncryptedMedia.Upload
        let personal: SealedWidgetBounds
        let geometry = WidgetDrawingGeometry(
            x: 5, y: 7, width: 20, height: 40, canvasSide: 320, strokeCount: 4, pointCount: 25
        )

        init(_ service: PaeoniaEncryption) throws {
            item = MediaFileIdentity(
                id: UUID(), ownerUserID: try service.requireIdentity().userID, parentID: UUID(),
                reserveOperationID: UUID(), purpose: "widget_drawing_payload", mediaType: "drawing_payload"
            )
            upload = try EncryptedMedia.seal(
                original, metadata: .init(mimeType: "application/octet-stream", fileExtension: "pkdrawing"),
                item: item, audience: .personal, encryption: service
            )
            personal = try SealedWidgetBounds.seal(
                geometry, description: "A little boat",
                scope: .init(mediaID: item.id, revisionID: item.parentID, author: item.ownerUserID, personal: true),
                operation: UUID(), encryption: service
            )
        }

        func row() throws -> Row {
            [
                "media": try JSONSerialization.jsonObject(with: JSONEncoder().encode(upload.reference)),
                "bounds": try JSONSerialization.jsonObject(with: JSONEncoder().encode(personal))
            ]
        }

        func bounds(from args: Row) throws -> SealedWidgetBounds {
            let value = try #require(args["p_bounds"] as? Row)
            let data = try JSONSerialization.data(withJSONObject: value)
            return try JSONDecoder().decode(SealedWidgetBounds.self, from: data)
        }

        func verify(transfer: String, bounds: SealedWidgetBounds, partner: PaeoniaEncryption) throws {
            let reference = EncryptedMediaReference(
                item: item, byteSize: upload.reference.byteSize,
                sha256: upload.reference.sha256, encryptedDescriptor: transfer
            )
            #expect(try EncryptedMedia.open(upload.data, reference: reference, encryption: partner) == original)
            let opened = try bounds.open(
                scope: .init(mediaID: item.id, revisionID: item.parentID, author: item.ownerUserID, personal: false),
                encryption: partner
            )
            #expect(opened.geometry == geometry && opened.description == "A little boat")
        }
    }
}

private extension GiftRetryTests {
    nonisolated final class Transport: Sendable {
        private struct State: Sendable {
            var accepting = false
            var loseReply = true
            var delivered = false
            var writes = [Data]()
        }

        let session: URLSession
        private let host = UUID().encryptionID + ".test"
        private let pendingReply: Data
        private let doneReply: Data
        private let state = Mutex(State())

        init(pending: Any, done: Any) throws {
            pendingReply = try JSONSerialization.data(withJSONObject: ["status": "success", "value": pending])
            doneReply = try JSONSerialization.data(withJSONObject: ["status": "success", "value": done])
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [MediaStubURLProtocol.self]
            session = URLSession(configuration: config)
            MediaStubURLProtocol.register(host: host) { [weak self] request in self?.reply(request) }
        }

        func client(_ service: PaeoniaEncryption) throws -> PaeoniaConvexClient {
            PaeoniaConvexClient(
                deploymentURL: try #require(URL(string: "https://" + host)), session: session,
                encryption: service, tokenProvider: { "fixture" }
            )
        }

        func allowDelivery(loseReply: Bool = false) {
            state.withLock {
                $0.accepting = true
                $0.loseReply = loseReply
            }
        }

        private func reply(_ request: MediaStubRequest) -> Data? {
            state.withLock { current in
                if request.path.hasSuffix("/query") {
                    return current.delivered ? doneReply : pendingReply
                }
                current.writes.append(request.body)
                if current.accepting { current.delivered = true }
                if current.loseReply { return nil }
                return Data(#"{"status":"success","value":null}"#.utf8)
            }
        }

        func attempts(_ route: String) throws -> [Row] {
            try state.withLock { $0.writes }.map { body in
                let envelope = try #require(JSONSerialization.jsonObject(with: body) as? Row)
                #expect(envelope["path"] as? String == route)
                return try #require(envelope["args"] as? Row)
            }
        }
    }
}
