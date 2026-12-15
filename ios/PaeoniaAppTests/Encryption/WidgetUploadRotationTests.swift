import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

struct WidgetUploadRotationTests {
    @Test(arguments: [true, false])
    func lostWidgetResponseIsResolvedByTheSubmitOperation(committed: Bool) async throws {
        let pair = EncryptionFixture.Pair()
        let server = WidgetReceiptStub(couple: pair.couple, committed: committed)
        let media = try MediaUploadStub(widgetResponse: server.answer)
        let service = media.alice
        service.install(pair.session(for: pair.alice))
        let store = WidgetPendingUploadStore(defaults: UserDefaults(suiteName: UUID().uuidString))
        let live = LiveWidgetCanvasGateway(client: try media.makeClient(as: service))
        let uploader = WidgetCanvasUploadService(
            gateway: live, operationFactory: WidgetCanvasOperationFactorySpy(), pendingStore: store,
            localStore: WidgetCanvasServiceSpy()
        )
        let payload = drawing()
        _ = try await uploader.markPending(payload)
        defer { store.clearAll() }
        #expect(await uploader.send(payload) == .waiting)
        let saved = try #require(store.pendingSnapshot?.progress)
        let original = try #require(media.uploadedBody)
        let submitted = try #require(saved.submitOperation)
        let before = media.requestLabels.count
        #expect(saved.isFinalized)
        service.install(rotatingPartner(pair))
        server.acceptRetries(for: saved.revisionID)
        try await uploader.uploadPending(payload)
        #expect(!store.hasPending)
        #expect(server.checkedOperation == submitted.id)
        #expect(server.previous == pair.epoch)
        #expect(media.requestLabels[before] == "mutation operationReceipts:was_committed")
        if committed {
            #expect(media.requestLabels.count == before + 1)
            #expect(server.submissions == [submitted.id])
            #expect(media.uploadedBody == original)
        } else {
            #expect(server.submissions == [submitted.id, submitted.id])
            #expect(media.uploadedBody != original)
            #expect(media.reserveArgs["p_encrypted_rotation"] != nil)
            #expect(media.mediaAssetID == saved.reservation?.mediaAssetID)
        }
    }

    @Test func aMarkedDrawingNeverChangesAccountsOrPartnersBeforeTheFirstRequest() async throws {
        let pair = EncryptionFixture.Pair()
        let media = try MediaUploadStub()
        let identity = pair.session(for: pair.alice)
        media.alice.install(identity)
        let store = WidgetPendingUploadStore(defaults: UserDefaults(suiteName: UUID().uuidString))
        let uploader = WidgetCanvasUploadService(
            gateway: LiveWidgetCanvasGateway(client: try media.makeClient()),
            operationFactory: WidgetCanvasOperationFactorySpy(), pendingStore: store,
            localStore: WidgetCanvasServiceSpy()
        )
        let payload = drawing()
        _ = try await uploader.markPending(payload)
        defer { store.clearAll() }
        let saved = try #require(store.pendingSnapshot)
        #expect(saved.uploadOwner == WidgetUploadOwner(identity.identity))
        media.alice.install(pair.session(for: pair.bob))
        await #expect(throws: ContentProtectionError.wrongContext) { try await uploader.uploadPending(payload) }
        media.alice.install(EncryptionFixture.Pair().session(for: pair.alice))
        await #expect(throws: ContentProtectionError.revoked) { try await uploader.uploadPending(payload) }
        #expect(store.pendingSnapshot?.uploadOwner == saved.uploadOwner)
        #expect(media.requestLabels.isEmpty)
    }

    @Test func anUnsubmittedWelcomeDrawingBindsOnceToTheInviterAndThenTheirFirstPair() async throws {
        let pair = EncryptionFixture.Pair()
        let store = WidgetPendingUploadStore(defaults: UserDefaults(suiteName: UUID().uuidString))
        let payload = drawing()
        let id = payload.publicationID
        let uploader = WelcomeDrawingUploader(pendingStore: store, ownerUserID: pair.alice.id)
        _ = try await uploader.markPending(payload)
        defer { store.clearAll() }
        #expect(throws: ContentProtectionError.wrongContext) {
            try store.bindUpload(publicationID: id, identity: pair.session(for: pair.bob).identity, personal: false)
        }
        let personal = EncryptionIdentity(
            userID: pair.alice.id, deviceID: pair.alice.device, coupleID: nil, partnerID: nil, epochID: nil
        )
        let before = try store.bindUpload(publicationID: id, identity: personal, personal: true)
        #expect(before.isFirstDay)
        let different = EncryptionIdentity(
            userID: pair.alice.id, deviceID: UUID(), coupleID: pair.couple, partnerID: pair.bob.id, epochID: pair.epoch
        )
        #expect(throws: ContentProtectionError.revoked) {
            try store.bindUpload(publicationID: id, identity: different, personal: false)
        }
        let current = pair.session(for: pair.alice).identity
        let paired = try store.bindUpload(publicationID: id, identity: current, personal: false)
        #expect(!paired.isFirstDay)
        #expect(paired.uploadOwner == WidgetUploadOwner(current))
        #expect(throws: ContentProtectionError.revoked) {
            try store.bindUpload(publicationID: id, identity: personal, personal: true)
        }
    }

    @Test func anAmbiguousOlderMarkerIsKeptWithoutSendingIt() throws {
        let pair = EncryptionFixture.Pair()
        let store = WidgetPendingUploadStore(defaults: UserDefaults(suiteName: UUID().uuidString))
        let payload = drawing()
        try store.markPending(payload, contentHash: "legacy", isFirstDay: true)
        defer { store.clearAll() }
        #expect(throws: ContentProtectionError.revoked) {
            try store.bindUpload(
                publicationID: payload.publicationID, identity: pair.session(for: pair.alice).identity, personal: false
            )
        }
        #expect(store.pendingSnapshot?.publicationID == payload.publicationID)
    }

    @Test func aSecondRotationChecksTheLastReservationWhileKeepingTheSubmitID() async throws {
        let pair = EncryptionFixture.Pair()
        let server = WidgetReceiptStub(couple: pair.couple, committed: false)
        let media = try MediaUploadStub(widgetResponse: server.answer)
        media.alice.install(pair.session(for: pair.alice))
        let store = WidgetPendingUploadStore(defaults: UserDefaults(suiteName: UUID().uuidString))
        let uploader = WidgetCanvasUploadService(
            gateway: LiveWidgetCanvasGateway(client: try media.makeClient()),
            operationFactory: WidgetCanvasOperationFactorySpy(), pendingStore: store,
            localStore: WidgetCanvasServiceSpy()
        )
        let payload = drawing()
        _ = try await uploader.markPending(payload)
        defer { store.clearAll() }
        #expect(await uploader.send(payload) == .waiting)
        let saved = try #require(store.pendingSnapshot?.progress)
        let submitted = try #require(saved.submitOperation)
        let next = rotatingPartner(pair)
        media.alice.install(next)
        #expect(await uploader.send(payload) == .waiting)
        #expect(server.previous == pair.epoch)
        #expect(store.pendingSnapshot?.progress?.reservation?.context?.epochID == next.identity.epochID)
        media.alice.install(rotatingPartner(pair, previous: next))
        server.acceptRetries(for: saved.revisionID)
        try await uploader.uploadPending(payload)
        #expect(server.previous == next.identity.epochID)
        #expect(server.submissions == [submitted.id, submitted.id, submitted.id])
        #expect(!store.hasPending)
    }

    private func drawing() -> WidgetDrawingUploadPayload {
        .init(drawingData: Data([2, 4, 6]), canvasSide: 300, strokeCount: 1, pointCount: 2,
              bounds: CGRect(x: 0, y: 0, width: 10, height: 10), accessibilityText: "private widget")
    }

    private func rotatingPartner(
        _ pair: EncryptionFixture.Pair, previous: EncryptionSession? = nil
    ) -> EncryptionSession {
        let old = previous ?? pair.session(for: pair.alice)
        let epoch = UUID()
        var keys = old.epochs
        keys[epoch] = SymmetricKey(size: .bits256)
        return EncryptionSession(
            identity: .init(userID: pair.alice.id, deviceID: pair.alice.device, coupleID: pair.couple,
                            partnerID: pair.bob.id, epochID: epoch),
            archiveID: old.archiveID, archiveKey: old.archiveKey, signingKey: old.signingKey,
            archives: old.archives, epochs: keys, signers: old.signers
        )
    }
}

private final class WidgetReceiptStub: @unchecked Sendable {
    private let lock = NSLock()
    private let canvas = UUID()
    private let couple: UUID
    private let committed: Bool
    private var revision: UUID?
    private var attempts: [UUID] = []
    private var operation: UUID?
    private var epoch: UUID?

    init(couple: UUID, committed: Bool) {
        self.couple = couple
        self.committed = committed
    }

    func acceptRetries(for revisionID: UUID) {
        lock.withLock { revision = revisionID }
    }

    var checkedOperation: UUID? { lock.withLock { operation } }
    var previous: UUID? { lock.withLock { epoch } }
    var submissions: [UUID] { lock.withLock { attempts } }

    func answer(_ path: String, _ args: [String: Any]) -> Data? {
        lock.withLock {
            let value: Any
            switch path {
            case "widget:get_or_create_widget_canvas":
                value = [["canvas_id": canvas.uuidString, "couple_id": couple.uuidString]]
            case "widget:submit_widget_drawing_revision":
                guard let request = args["p_client_operation_id"] as? String,
                      let id = UUID(uuidString: request) else { return nil }
                attempts.append(id)
                guard let revision else { return nil }
                value = [["revision_id": revision.uuidString, "active_revision_id": revision.uuidString]]
            case "operationReceipts:was_committed":
                guard args["operation_kind"] as? String == "submit_widget_drawing_revision" else { return nil }
                operation = (args["client_operation_id"] as? String).flatMap(UUID.init(uuidString:))
                epoch = (args["previous_epoch_id"] as? String).flatMap(UUID.init(uuidString:))
                value = ["committed": committed]
            default:
                return nil
            }
            return try? JSONSerialization.data(withJSONObject: ["status": "success", "value": value])
        }
    }
}
