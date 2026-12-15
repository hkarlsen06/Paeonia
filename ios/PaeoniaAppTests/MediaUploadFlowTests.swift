import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

/// Runs the real upload services against a stubbed URL session to check the
/// reserve, upload, finalize order and that finalize receives the storage id.
struct MediaUploadFlowTests {
    private static let storageID = "kg2storage-id"

    @Test func memoryUploadReservesUploadsThenFinalizesWithStorageID() async throws {
        let stub = try MediaUploadStub()
        let service = LiveMemoryMediaUploadService(client: try stub.makeClient(), isSignedIn: { true })
        let media = MemoryUploadMedia(
            data: try EncryptedMediaTests.photo(),
            purpose: .photo,
            mimeType: "image/jpeg",
            fileExtension: "jpg", width: 20, height: 10
        )

        let result = try await service.uploadMedia(
            media,
            memoryMediaID: UUID(),
            coupleID: stub.coupleID,
            reserveOperation: Self.operation(sequence: 1),
            finalizeOperation: Self.operation(sequence: 2)
        )

        #expect(result.mediaAssetID == stub.mediaAssetID)
        #expect(stub.requestLabels == [
            "mutation media:create_pending_media_upload",
            "upload",
            "mutation media:finalize_media_upload"
        ])
        try stub.verifyUpload(original: media.data)
        #expect(stub.uploadContentType == "application/octet-stream")
        #expect(stub.finalizeArgs["p_width"] == nil)
        #expect(stub.finalizeArgs["p_height"] == nil)
        #expect(stub.finalizeArgs["p_storage_id"] as? String == Self.storageID)
        #expect(stub.finalizeArgs["p_media_asset_id"] as? String == stub.mediaAssetID.uuidString)
    }

    @Test func dailyAnswerUploadReservesUploadsThenFinalizesWithStorageID() async throws {
        let stub = try MediaUploadStub()
        let service = LiveDailyAnswerMediaUploadService(client: try stub.makeClient())
        let media = DailyAnswerUploadMedia(
            data: MediaUploadStub.recording,
            purpose: .voice,
            mimeType: "audio/mp4",
            fileExtension: "m4a",
            durationMs: 900
        )

        let coupleID = stub.coupleID
        let assetID = try await service.uploadMedia(
            media,
            answerID: UUID(),
            coupleID: coupleID,
            reserveOperation: Self.operation(sequence: 1),
            finalizeOperation: Self.operation(sequence: 2)
        )

        #expect(assetID == stub.mediaAssetID)
        #expect(stub.requestLabels == [
            "mutation media:create_pending_media_upload",
            "upload",
            "mutation media:finalize_media_upload"
        ])
        try stub.verifyUpload(original: media.data)
        #expect(stub.uploadContentType == "application/octet-stream")
        #expect(stub.reserveArgs["p_upload_purpose"] as? String == "voice_note")
        #expect(stub.reserveArgs["p_media_type"] as? String == "voice")
        #expect(stub.reserveArgs["p_file_extension"] as? String == "bin")
        #expect(stub.reserveArgs["p_couple_id"] as? String == coupleID.uuidString)
        #expect(stub.finalizeArgs["p_upload_purpose"] as? String == "voice_note")
        #expect(stub.finalizeArgs["p_media_type"] as? String == "voice")
        #expect(stub.finalizeArgs["p_mime_type"] as? String == "application/octet-stream")
        #expect(stub.finalizeArgs["p_duration_ms"] == nil)
        let metadata = try EncryptedMedia.metadata(reference: stub.reference(), encryption: stub.bob)
        #expect(metadata.durationMs == 900)
        #expect(metadata.mimeType == "audio/mp4")
        #expect(stub.finalizeArgs["p_storage_id"] as? String == Self.storageID)
    }

    @Test func aRetryWhoseFileIsAlreadyFinalizedSendsNothingAgain() async throws {
        let stub = try MediaUploadStub()
        stub.reservesFinalizedAsset = true
        let service = LiveDailyAnswerMediaUploadService(client: try stub.makeClient())
        let media = DailyAnswerUploadMedia(
            data: Data([0x01]), purpose: .photo, mimeType: "image/jpeg", fileExtension: "jpg"
        )

        let assetID = try await service.uploadMedia(
            media,
            answerID: UUID(),
            coupleID: stub.coupleID,
            reserveOperation: Self.operation(sequence: 1),
            finalizeOperation: Self.operation(sequence: 2)
        )

        #expect(assetID == stub.mediaAssetID)
        #expect(stub.requestLabels == ["mutation media:create_pending_media_upload"])
    }

    @Test func memoryUploadFailsLocallyWhenSignedOut() async throws {
        let stub = try MediaUploadStub()
        let service = LiveMemoryMediaUploadService(client: try stub.makeClient(), isSignedIn: { false })
        let media = MemoryUploadMedia(
            data: Data([0x01]),
            purpose: .photo,
            mimeType: "image/jpeg",
            fileExtension: "jpg"
        )

        await #expect(throws: PaeoniaConvexError.notAuthenticated) {
            _ = try await service.uploadMedia(
                media,
                memoryMediaID: UUID(),
                coupleID: stub.coupleID,
                reserveOperation: Self.operation(sequence: 1),
                finalizeOperation: Self.operation(sequence: 2)
            )
        }
        #expect(stub.requestLabels.isEmpty)
    }

    @Test func aStoryPhotoAndItsDescriptionReachThePartnerOnlyAsCiphertext() async throws {
        let stub = try MediaUploadStub()
        let service = LiveMemoryMediaUploadService(client: try stub.makeClient(), isSignedIn: { true })
        let original = try EncryptedMediaTests.photo()
        let marker = "synthetic-only-\(UUID())"
        let storyID = UUID()
        let media = MemoryUploadMedia(
            data: original, purpose: .story, mimeType: "image/jpeg", fileExtension: "jpg",
            width: 20, height: 10, accessibilityText: marker, mediaAssetID: UUID()
        )
        let result = try await service.uploadMedia(
            media, memoryMediaID: storyID, coupleID: stub.coupleID,
            reserveOperation: Self.operation(sequence: 1), finalizeOperation: Self.operation(sequence: 2)
        )
        try stub.verifyUpload(original: original)
        let description = try #require(stub.reserveArgs["p_accessibility_text"] as? String)
        #expect(!description.contains(marker))
        #expect(try MediaDescriptionProtection.open(
            description, object: storyID, author: stub.ownerUserID, encryption: stub.bob
        ) == marker)
        #expect(stub.reserveArgs["p_upload_purpose"] as? String == "story_photo")
        let partner = try stub.makeClient(as: stub.bob)
        let expected = MediaReadContext(.story, parentID: storyID, authorID: stub.ownerUserID)
        let link = try #require(try await partner.authorizedMedia(for: result.mediaAssetID, use: .attachment(expected)))
        #expect(link.url == URL(string: "https://media.paeonia.test/media?asset=1&exp=2&sig=3"))
        #expect(stub.requestLabels.last == "mutation media:get_media_signed_url")
        #expect(try link.open(#require(stub.uploadedBody)) == original)
        await #expect(throws: (any Error).self) {
            try await partner.authorizedMedia(for: UUID(), use: .attachment(expected))
        }
        await #expect(throws: (any Error).self) {
            try await partner.authorizedMedia(for: result.mediaAssetID, use: .attachment(.init(.widgetPhoto)))
        }
    }

    @Test func aBareURLDoesNotAuthorizePlaintext() async throws {
        let stub = try MediaUploadStub()
        let client = try stub.makeClient()
        await #expect(throws: (any Error).self) {
            try await client.authorizedMedia(for: UUID(), use: .attachment(.init(.memory)))
        }
    }

    /// The connection drops during the upload of a daily voice answer. The answer
    /// stays queued with its recording on the phone, and the next try sends it.
    @Test func aDailyVoiceAnswerWhoseUploadFailsStaysQueuedAndSendsOnTheRetry() async throws {
        let answer = try await QueuedDailyVoiceAnswer.queued()
        answer.stub.failsUploads = true

        try await answer.push(.localChange)

        #expect(answer.stub.requestLabels == ["mutation media:create_pending_media_upload", "upload"])
        #expect(answer.stagedRecording == answer.recording)
        let queued = try await answer.outboxRows()
        #expect(queued.map(\.operation.id) == [answer.operation.id])
        #expect(queued.first?.status == .failedRetryable)
        #expect(queued.first?.requestData == answer.requestData)

        let firstAttempt = try #require(answer.stub.uploadedBody)
        #expect(firstAttempt != answer.recording)
        answer.stub.failsUploads = false
        // Pull to refresh tries a write that is waiting out its retry delay.
        try await answer.push(.manualRefresh)

        #expect(answer.stub.uploadedBody == firstAttempt)
        try answer.stub.verifyUpload(original: answer.recording)
        #expect(answer.stub.requestLabels.suffix(3) == [
            "upload",
            "mutation media:finalize_media_upload",
            "mutation daily:submit_daily_answer",
        ])
        #expect(try await answer.outboxRows().isEmpty)
        #expect(answer.stagedRecording == nil)
    }

    private static func operation(sequence: Int64) -> SyncClientOperation {
        SyncClientOperation(
            id: UUID(),
            clientID: UUID(),
            clientSequence: sequence,
            localCreatedAt: Date(timeIntervalSince1970: 1_710_000_000)
        )
    }
}

/// A daily voice answer queued the way the answer composer queues it: the
/// recording staged on disk, a copy in the payload, and a row in the real outbox.
/// It sends through the real handler and upload service to `MediaUploadStub`.
private struct QueuedDailyVoiceAnswer {
    let stub: MediaUploadStub
    let recording = MediaUploadStub.recording
    let instanceID = UUID()
    let ownerUserID: UUID
    let operation = QueuedDailyVoiceAnswer.clientOperation(sequence: 1)
    let requestData: Data
    private let localStore: PaeoniaLocalStore
    private let outbox: SwiftDataPendingSyncOperationRepository
    private let mediaStore: FileDailyAnswerMediaDraftStore
    private let drain: PendingSyncOperationDrainStream

    private init() throws {
        stub = try MediaUploadStub()
        ownerUserID = stub.ownerUserID
        mediaStore = FileDailyAnswerMediaDraftStore(
            directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("MediaUploadFlowTests-\(UUID().uuidString)", isDirectory: true)
        )
        try mediaStore.writeStagedMedia(recording, instanceID: instanceID)
        let media = DailySubmitAnswerOperationPayload.Media(
            draft: DailyAnswerMediaDraft(
                purpose: .voice,
                mimeType: "audio/mp4",
                fileExtension: "m4a",
                width: nil,
                height: nil,
                durationMs: 1_200
            ),
            coupleID: stub.coupleID,
            reserveOperation: Self.clientOperation(sequence: 2),
            finalizeOperation: Self.clientOperation(sequence: 3),
            stagedData: recording
        )
        requestData = try JSONEncoder().encode(
            DailySubmitAnswerOperationPayload(instanceID: instanceID, answerID: UUID(), content: .media(media))
        )
        localStore = try PaeoniaLocalStore(inMemory: true)
        outbox = SwiftDataPendingSyncOperationRepository(container: localStore.container)
        let client = try stub.makeClient()
        drain = PendingSyncOperationDrainStream(handlers: [
            DailySubmitAnswerPendingOperationHandler(
                mediaUploadService: LiveDailyAnswerMediaUploadService(client: client),
                gateway: LiveDailyChallengeGateway(client: client),
                mediaDraftStore: mediaStore,
                restoreDraft: { _, _, _ in Issue.record("A dropped connection must not end the answer") }
            ),
        ])
    }

    var stagedRecording: Data? {
        mediaStore.stagedMediaData(instanceID: instanceID)
    }

    static func queued() async throws -> QueuedDailyVoiceAnswer {
        let answer = try QueuedDailyVoiceAnswer()
        try await answer.outbox.enqueue(PendingSyncOperationRequest(
            ownerUserID: answer.ownerUserID,
            operation: answer.operation,
            operationKind: .submitDailyAnswer,
            idempotencyScope: "daily-answer:\(answer.instanceID.uuidString.lowercased())",
            requestData: answer.requestData
        ))
        return answer
    }

    func push(_ reason: SyncRequestReason) async throws {
        try await drain.push(context: SyncContext(
            session: SyncSession(userID: ownerUserID),
            reason: reason,
            pendingOperationStore: outbox
        ))
    }

    func outboxRows() async throws -> [PendingSyncOperationSnapshot] {
        try await outbox.inFlightOperations(ownerUserID: ownerUserID, kind: .submitDailyAnswer)
    }

    private static func clientOperation(sequence: Int64) -> SyncClientOperation {
        SyncClientOperation(id: UUID(), clientID: UUID(), clientSequence: sequence, localCreatedAt: Date())
    }
}
