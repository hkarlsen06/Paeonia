import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

struct DailyChallengeSubmitHandlerTests {
    private let destination = DailyAnswerPayload.Destination(
        ownerID: TestDailyChallengeIDs.currentUser, coupleID: TestDailyChallengeIDs.couple
    )

    @MainActor
    @Test func dailySubmitAnswerHandlerUploadsThenSubmits() async throws {
        let instanceID = UUID()
        let answerID = UUID()
        let assetID = UUID()
        let mediaStore = InMemoryDailyAnswerMediaDraftStore()
        let photo = Data([0x09, 0x09, 0x09])
        try mediaStore.writeStagedMedia(photo, instanceID: instanceID)

        let uploader = RecordingMediaUploadService(assetID: assetID)
        let gateway = RecordingDailyChallengeGateway()
        let copies = EvictionRecorder()
        let handler = DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: uploader, gateway: gateway, mediaDraftStore: mediaStore, imageCache: copies
        )

        let payload = DailySubmitAnswerOperationPayload(
            instanceID: instanceID, answerID: answerID,
            content: .media(
                DailySubmitAnswerOperationPayload.Media(
                    draft: DailyAnswerMediaDraft(
                        purpose: .photo, mimeType: "image/jpeg", fileExtension: "jpg", width: 10, height: 8,
                        durationMs: nil, accessibilityText: "A red boat beside the dock"
                    ),
                    coupleID: TestDailyChallengeIDs.couple,
                    reserveOperation: dailyFixedClientOperation(), finalizeOperation: dailyFixedClientOperation()
                )
            )
        )
        let operation = dailyPendingSnapshot(requestData: try JSONEncoder().encode(payload))

        let result = try await handler.send(operation, context: dailyChallengeSyncContext())

        #expect(result == .succeeded)
        #expect(await uploader.uploadCount == 1)
        #expect(await uploader.lastAnswerID == answerID)
        #expect(await uploader.lastCoupleID == TestDailyChallengeIDs.couple)
        let expected = DailyAnswerPayload(
            mediaAssetIDs: [assetID], mediaAccessibilityText: "A red boat beside the dock", destination: destination
        )
        #expect(await gateway.submittedPayloads == [expected])
        #expect(await gateway.submittedAnswerIDs == [answerID])
        let context = MediaReadContext(.daily, parentID: answerID, authorID: operation.ownerUserID)
        #expect(await copies.cached[assetID] == .init(data: photo, context: context))
        // The staged copy is removed once the answer is sent.
        #expect(mediaStore.stagedMediaData(instanceID: instanceID) == nil)
    }

    @MainActor
    @Test func dailySubmitAnswerHandlerRestoresQueuedMediaBytesWhenStagedFileMissing() async throws {
        let instanceID = UUID()
        let answerID = UUID()
        let assetID = UUID()
        let mediaStore = InMemoryDailyAnswerMediaDraftStore()
        let uploader = RecordingMediaUploadService(assetID: assetID)
        let gateway = RecordingDailyChallengeGateway()
        let copies = EvictionRecorder()
        let handler = DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: uploader, gateway: gateway, mediaDraftStore: mediaStore, imageCache: copies
        )

        let queuedBytes = Data([0x07, 0x08, 0x09])
        let payload = DailySubmitAnswerOperationPayload(
            instanceID: instanceID, answerID: answerID,
            content: .media(
                DailySubmitAnswerOperationPayload.Media(
                    draft: DailyAnswerMediaDraft(
                        purpose: .voice, mimeType: "audio/mp4", fileExtension: "m4a", width: nil, height: nil,
                        durationMs: 1_200, accessibilityText: "I miss you. A dog barks."
                    ),
                    coupleID: TestDailyChallengeIDs.couple,
                    reserveOperation: dailyFixedClientOperation(), finalizeOperation: dailyFixedClientOperation(),
                    stagedData: queuedBytes
                )
            )
        )
        let operation = dailyPendingSnapshot(requestData: try JSONEncoder().encode(payload))

        let result = try await handler.send(operation, context: dailyChallengeSyncContext())

        #expect(result == .succeeded)
        #expect(await uploader.uploadCount == 1)
        let expected = DailyAnswerPayload(
            mediaAssetIDs: [assetID], mediaAccessibilityText: "I miss you. A dog barks.", destination: destination
        )
        #expect(await gateway.submittedPayloads == [expected])
        let context = MediaReadContext(.voice, parentID: answerID, authorID: operation.ownerUserID)
        #expect(await copies.cached[assetID] == .init(data: queuedBytes, context: context))
        #expect(mediaStore.stagedMediaData(instanceID: instanceID) == nil)
    }

    @MainActor
    @Test func dailySubmitAnswerHandlerFailsTerminallyWhenStagedMediaMissing() async throws {
        let handler = DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: RecordingMediaUploadService(assetID: UUID()),
            gateway: RecordingDailyChallengeGateway(),
            mediaDraftStore: InMemoryDailyAnswerMediaDraftStore()
        )
        let payload = DailySubmitAnswerOperationPayload(
            instanceID: UUID(),
            answerID: UUID(),
            content: .media(
                DailySubmitAnswerOperationPayload.Media(
                    draft: DailyAnswerMediaDraft(
                        purpose: .photo,
                        mimeType: "image/jpeg",
                        fileExtension: "jpg",
                        width: 1,
                        height: 1,
                        durationMs: nil
                    ),
                    coupleID: TestDailyChallengeIDs.couple,
                    reserveOperation: dailyFixedClientOperation(),
                    finalizeOperation: dailyFixedClientOperation()
                )
            )
        )
        let operation = dailyPendingSnapshot(requestData: try JSONEncoder().encode(payload))

        let result = try await handler.send(operation, context: dailyChallengeSyncContext())

        if case .terminalFailure = result {
            // Expected: nothing to send once staged file and queued fallback are gone.
        } else {
            Issue.record("Expected terminal failure, got \(result)")
        }
    }

    @MainActor
    @Test func dailySubmitAnswerHandlerSubmitsTextWithoutUpload() async throws {
        let instanceID = UUID()
        let answerID = UUID()
        let uploader = RecordingMediaUploadService(assetID: UUID())
        let gateway = RecordingDailyChallengeGateway()
        let handler = DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: uploader,
            gateway: gateway,
            mediaDraftStore: InMemoryDailyAnswerMediaDraftStore()
        )

        let payload = DailySubmitAnswerOperationPayload(
            instanceID: instanceID,
            answerID: answerID,
            content: .text("Thinking of you")
        )
        let operation = dailyPendingSnapshot(requestData: try JSONEncoder().encode(payload))

        let result = try await handler.send(operation, context: dailyChallengeSyncContext())

        #expect(result == .succeeded)
        // Text goes straight to the backend — no media upload step.
        #expect(await uploader.uploadCount == 0)
        let expected = DailyAnswerPayload(text: "Thinking of you", destination: destination)
        #expect(await gateway.submittedPayloads == [expected])
        #expect(await gateway.submittedAnswerIDs == [answerID])
    }

    @MainActor
    @Test func queuedTopicAnswerNeverCrossesIntoANewRelationship() async throws {
        let gateway = RecordingDailyChallengeGateway()
        let handler = DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: RecordingMediaUploadService(assetID: UUID()), gateway: gateway,
            mediaDraftStore: InMemoryDailyAnswerMediaDraftStore(), restoreDraft: { _, _, _ in }
        )
        let original = UUID()
        let question = UUID()
        for storedCoupleID in [original, nil] {
            let payload = DailySubmitAnswerOperationPayload(
                instanceID: TopicInstanceID.make(coupleID: original, questionID: question),
                answerID: UUID(), content: .text("For my former partner"), topicQuestionID: question,
                coupleID: storedCoupleID
            )
            let result = try await handler.send(
                dailyPendingSnapshot(requestData: try JSONEncoder().encode(payload)),
                context: dailyChallengeSyncContext()
            )
            guard case .terminalFailure = result else {
                Issue.record("A queued topic answer for a former partner must stop")
                return
            }
        }
        #expect(await gateway.submittedTopicAnswers.isEmpty)
    }
}
