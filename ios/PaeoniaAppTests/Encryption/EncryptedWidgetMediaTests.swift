import CoreGraphics
import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaBackend
@testable import PaeoniaCrypto

struct EncryptedWidgetMediaTests {
    private typealias Row = [String: Any]
    private let canary = "first-day-drawing-description"

    @Test func firstDayUploadRewrapsOnlyTheKeyAndBoundsAfterPairing() async throws {
        let stub = try MediaUploadStub()
        let client = try stub.makeClient()
        let drawing = testDrawing
        let request = try await upload(drawing, stub: stub, client: client)
        let ciphertext = try #require(stub.uploadedBody)
        let media = try stub.reference()
        let item = media.item
        #expect(throws: (any Error).self) {
            try EncryptedMedia.open(ciphertext, reference: media, encryption: stub.bob)
        }
        let protected = try JSONEncoder().encode(request)
        #expect(!protected.contains(Data(canary.utf8)))
        let clearDigest = SHA256.hash(data: drawing.drawingData).paeoniaHexString
        #expect(!protected.contains(Data(clearDigest.utf8)))
        let args = try #require(JSONSerialization.jsonObject(with: protected) as? Row)
        #expect(args["p_payload_bytes"] as? Int == ciphertext.count)
        #expect(args["p_sha256_hex"] as? String == SHA256.hash(data: ciphertext).paeoniaHexString)
        #expect(args["p_stroke_count"] == nil && args["p_point_count"] == nil)
        let bounds = try #require(args["p_bounds"] as? Row)
        #expect(Set(bounds.keys) == ["sealed", "accessibilityText"])
        try stub.setTransferPage(media: media, bounds: bounds)
        let stranger = try stub.makeClient(as: stub.bob)
        await #expect(throws: ContentProtectionError.wrongContext) { try await stranger.rewrapPrePairMedia() }
        #expect(stub.grantArgs.isEmpty)

        try await client.rewrapPrePairMedia()
        let grant = stub.grantArgs
        #expect(stub.requestLabels.filter { $0 == "upload" }.count == 1)
        let shared = try EncryptedMediaReference(
            item: item, byteSize: media.byteSize, sha256: media.sha256,
            encryptedDescriptor: #require(grant["p_shared_descriptor"] as? String)
        )
        #expect(try EncryptedMedia.open(ciphertext, reference: shared, encryption: stub.bob) == drawing.drawingData)
        try checkCanvas(stub: stub, item: item, bounds: #require(grant["p_bounds"] as? Row))
        #expect(!((try JSONSerialization.data(withJSONObject: grant)).contains(Data(canary.utf8))))
        await EncryptedMediaUploadStore.shared.discardWidgetReceipt(item)
        await #expect(throws: (any Error).self) {
            try await EncryptedMediaUploadStore.shared.widgetReference(mediaAssetID: item.id, encryption: stub.alice)
        }
    }

    private var testDrawing: WidgetDrawingUploadPayload {
        WidgetDrawingUploadPayload(
            drawingData: Data(repeating: 13, count: 80_000), canvasSide: 420,
            strokeCount: 23, pointCount: 320, bounds: CGRect(x: 10, y: 30, width: 40, height: 80),
            accessibilityText: canary
        )
    }

    private func upload(
        _ payload: WidgetDrawingUploadPayload, stub: MediaUploadStub, client: PaeoniaConvexClient
    ) async throws -> ProtectedWidgetDrawingRequest {
        let uploader = MediaUploader(client: client)
        let reserve = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let revision = UUID()
        let reservation = try await uploader.reserve(
            .widgetDrawing(revisionID: revision, pathContext: .firstDayDraft), operation: reserve
        )
        let saved = try JSONEncoder().encode(WidgetUploadProgress.Reservation(reservation))
        let uploadURL = try #require(reservation.uploadURL)
        #expect(!saved.contains(Data(uploadURL.absoluteString.utf8)))
        #expect(!saved.contains(Data(stub.host.utf8)))
        let storageID = try await uploader.uploadDrawing(payload.drawingData, reservation: reservation)
        let recovered = try JSONDecoder().decode(WidgetUploadProgress.Reservation.self, from: saved)
        let context = try #require(recovered.context)
        #expect(context == reservation.context)
        #expect(context.item.id == reservation.mediaAssetID)
        #expect(context.item.parentID == revision)
        #expect(context.item.reserveOperationID == reserve.id)
        #expect(recovered.mediaUploadReservation.uploadURL == nil)
        let finalize = WidgetDrawingFinalizeInput(
            reservation: recovered.mediaUploadReservation, storageID: storageID, revisionID: revision,
            reservedByOperationID: reserve.id, byteSize: Int64(payload.drawingData.count),
            sha256Hex: SHA256.hash(data: payload.drawingData).paeoniaHexString
        )
        try await uploader.finalizeDrawing(finalize, operation: .init(clientID: reserve.clientID, clientSequence: 2))
        let submission = SyncClientOperation(clientID: reserve.clientID, clientSequence: 3)
        return try await ProtectedWidgetDrawingRequest(
            payload: payload, mediaAssetID: reservation.mediaAssetID, operation: submission, encryption: stub.alice
        )
    }

    private func checkCanvas(stub: MediaUploadStub, item: MediaFileIdentity, bounds: Row) throws {
        let scope = WidgetDrawingReference(
            revisionID: item.parentID, mediaAssetID: item.id, authorUserID: item.ownerUserID
        )
        #expect(MediaDownloadUse.widgetDrawing(scope).accepts(item))
        let swapped = WidgetDrawingReference(
            revisionID: UUID(), mediaAssetID: item.id, authorUserID: item.ownerUserID
        )
        #expect(!MediaDownloadUse.widgetDrawing(swapped).accepts(item))
        var row: Row = [
            "couple_id": stub.coupleID.uuidString, "payload_media_asset_id": item.id.uuidString,
            "active_revision_id": item.parentID.uuidString,
            "active_revision_author_user_id": item.ownerUserID.uuidString,
            "bounds": bounds
        ]
        let path = "widget:get_widget_canvas"
        var value: Any = [row]
        try WidgetMediaProtection.reveal(path: path, value: &value, encryption: stub.bob)
        let result = try #require((value as? [Row])?.first?["bounds"] as? Row)
        #expect(result["accessibilityText"] as? String == canary)
        #expect(result["canvasSide"] as? Double == 420)
        row["active_revision_author_user_id"] = UUID().uuidString
        value = [row]
        #expect(throws: (any Error).self) {
            try WidgetMediaProtection.reveal(path: path, value: &value, encryption: stub.bob)
        }
        row["payload_media_asset_id"] = NSNull()
        row["bounds"] = ["accessibilityText": canary]
        value = [row]
        try WidgetMediaProtection.reveal(path: path, value: &value, encryption: stub.bob)
        #expect((value as? [Row])?.first?["bounds"] == nil)
    }
}
