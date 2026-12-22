import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct DailyAnswerDraftRecoveryTests {
    private typealias Payload = DailySubmitAnswerOperationPayload

    private let owner = UUID()
    private let couple = UUID()
    private let partner = UUID()
    private let instance = UUID()
    private let suite = "paeonia.tests.daily-drafts." + UUID().uuidString
    private let defaults: UserDefaults
    private let drafts: UserDefaultsDailyChallengeDraftStore
    private let media = InMemoryDailyAnswerMediaDraftStore()
    private let gateway = RecordingDailyChallengeGateway()
    private let uploader = RecordingMediaUploadService(assetID: UUID())
    private let bytes = Data([21, 22, 23])

    init() throws {
        let storage = try #require(UserDefaults(suiteName: suite))
        defaults = storage
        drafts = UserDefaultsDailyChallengeDraftStore(defaults: storage)
    }

    private var key: String { "paeonia.dailyChallenge.drafts.v2.\(owner.uuidString)" }
    private var saved: DailyAnswerDraft? {
        UserDefaultsDailyChallengeDraftStore(defaults: defaults).drafts(for: owner)[instance]
    }

    private func handler(
        _ files: (any DailyAnswerMediaDraftStoring)? = nil
    ) -> DailySubmitAnswerPendingOperationHandler {
        DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: uploader, gateway: gateway, mediaDraftStore: files ?? media, draftStore: drafts
        )
    }

    private var context: SyncContext {
        SyncContext(
            session: SyncSession(userID: owner, activeCoupleID: couple),
            reason: .localChange, pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
    }

    private func queued(
        _ payload: Payload, scope: UUID? = nil, queueOwner: UUID? = nil, destination: UUID? = nil
    ) throws -> PendingSyncOperationSnapshot {
        PendingSyncOperationSnapshot(
            ownerUserID: queueOwner ?? owner, operation: dailyFixedClientOperation(), operationKind: .submitDailyAnswer,
            idempotencyScope: "daily-answer:\((scope ?? payload.instanceID).uuidString.lowercased())",
            requestHash: nil, requestData: try JSONEncoder().encode(payload), status: .sending, attemptCount: 2,
            lastAttemptAt: Date(), nextRetryAt: nil, lastError: nil, completedAt: nil, coupleID: destination
        )
    }

    private func recover(
        _ operation: PendingSyncOperationSnapshot, files: (any DailyAnswerMediaDraftStoring)? = nil
    ) async -> Bool {
        let identity = EncryptionIdentity(
            userID: owner, deviceID: UUID(), coupleID: couple, partnerID: partner, epochID: UUID()
        )
        return await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            await handler(files).recoverUnconfirmed(operation, context: context)
        }
    }

    private func photo(bytes: Data?, for coupleID: UUID? = nil) -> Payload.Media {
        Payload.Media(
            draft: DailyAnswerMediaDraft(
                purpose: .photo, mimeType: "image/jpeg", fileExtension: "jpg", width: 8, height: 7,
                durationMs: nil, accessibilityText: "A flower by a wall"
            ),
            coupleID: coupleID ?? couple,
            reserveOperation: dailyFixedClientOperation(), finalizeOperation: dailyFixedClientOperation(),
            stagedData: bytes
        )
    }

    private func answer(_ content: Payload.Content) -> Payload {
        Payload(instanceID: instance, answerID: UUID(), content: content, coupleID: couple)
    }

    @Test func anExpiredAnswerRestoresTheExactEncryptedChoiceWithoutSendingOrClobberingOtherDrafts() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let other = UUID()
        drafts.setDraft(.init(text: "Keep"), for: other, userID: owner)
        let payload = answer(.textAndPartnerChoice("An unpublished answer", partner))
        let operation = try queued(payload)
        #expect(await recover(operation))
        #expect(saved == payload.content.restoredDraft)
        #expect(drafts.drafts(for: owner)[other]?.text == "Keep")
        let sealed = try #require(defaults.data(forKey: key))
        #expect(!sealed.contains(Data("An unpublished answer".utf8)))
        #expect(await recover(operation))
        #expect(defaults.data(forKey: key) == sealed)
        #expect(await uploader.uploadCount == 0)
        #expect(await gateway.submittedPayloads.isEmpty)
    }

    @Test func legacyTopicsNeedTheirOwnInstanceAndAnActiveCouple() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let question = UUID()
        let valid = TopicInstanceID.make(coupleID: couple, questionID: question)
        let payload = Payload(
            instanceID: valid, answerID: UUID(), content: .textAndOptionChoice("Reason", .second),
            topicQuestionID: question
        )
        let operation = try queued(payload)
        #expect(await recover(operation))
        #expect(drafts.drafts(for: owner)[valid] == payload.content.restoredDraft)
        for storedCouple in [couple, nil] {
            let wrong = Payload(
                instanceID: instance, answerID: UUID(), content: .text("Elsewhere"),
                topicQuestionID: question, coupleID: storedCouple
            )
            #expect(await !recover(try queued(wrong)))
        }
        #expect(saved == nil)
    }

    @Test func unprovenDestinationsAndMismatchedMediaStayInTheQueue() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let valid = answer(.text("Keep"))
        let unknown = Payload(instanceID: instance, answerID: UUID(), content: .text("Keep"))
        var different = valid
        different.coupleID = UUID()
        let invalid = try [
            queued(unknown), queued(different), queued(valid, queueOwner: UUID()), queued(valid, destination: UUID()),
            queued(valid, scope: UUID()), queued(answer(.media(photo(bytes: bytes, for: UUID())))),
        ]
        for operation in invalid {
            #expect(await !recover(operation))
            await handler().gaveUp(on: operation, context: context)
        }
        #expect(await !recover(try queued(answer(.partnerChoice(UUID())))))
        #expect(saved == nil)
        #expect(media.stagedMediaData(instanceID: instance) == nil)
    }

    @Test func anUnreadablePrivateRecordCannotBeTreatedAsAnEmptyDraft() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let sealed = try AppPrivatePreferences.seal(Data("{}".utf8), key: key + ".different")
        defaults.set(sealed, forKey: key)
        #expect(await !recover(try queued(answer(.media(photo(bytes: bytes))))))
        #expect(defaults.data(forKey: key) == sealed)
        #expect(media.stagedMediaData(instanceID: instance) == nil)
    }

    @Test func expiryAndRefusalCallbacksLeaveANewerEditAndItsPhotoIntact() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = DailyAnswerDraft(text: "Another answer", media: photo(bytes: nil).draft)
        drafts.setDraft(newer, for: instance, userID: owner)
        let picked = Data([120, 121])
        try media.writeStagedMedia(picked, instanceID: instance)
        let operation = try queued(answer(.text("Original")))
        #expect(await !recover(operation))
        await handler().gaveUp(on: operation, context: context)
        await gateway.failSubmits(with: PaeoniaConvexError.server(code: "23514", message: "Closed"))
        _ = try await handler().send(operation, context: context)
        #expect(saved == newer)
        #expect(media.stagedMediaData(instanceID: instance) == picked)
    }

    @Test func aRefusedAnswerTheDraftsCannotTakeBackStaysInTheOutbox() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let newer = DailyAnswerDraft(text: "Another answer")
        drafts.setDraft(newer, for: instance, userID: owner)
        let store = InMemoryPendingSyncOperationRepository()
        let refused = try queued(answer(.text("Original")))
        try await store.enqueue(.init(
            ownerUserID: owner, operation: refused.operation, operationKind: .submitDailyAnswer,
            idempotencyScope: refused.idempotencyScope, requestData: refused.requestData, coupleID: couple
        ))
        await gateway.failSubmits(with: PaeoniaConvexError.server(code: "23514", message: "Closed"))
        let identity = EncryptionIdentity(
            userID: owner, deviceID: UUID(), coupleID: couple, partnerID: partner, epochID: UUID()
        )
        try await PendingSyncOperationDrainStream(handlers: [handler()], access: .init { identity }).push(
            context: SyncContext(
                session: SyncSession(userID: owner, activeCoupleID: couple),
                reason: .localChange, pendingOperationStore: store
            )
        )

        #expect(saved == newer)
        let kept = try await store.operationsForMediaRetention(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(kept?.first?.status == .unconfirmed)
        #expect(kept?.first?.requestData == refused.requestData)
    }

    @Test func aMissingPhotoIsRestagedAndVerifiedBeforeTheQueueCanReleaseIt() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let payload = answer(.textAndMedia("A caption", photo(bytes: bytes)))
        let operation = try queued(payload)
        #expect(await recover(operation))
        #expect(saved == payload.content.restoredDraft)
        #expect(media.stagedMediaData(instanceID: instance) == bytes)
        media.removeStagedMedia(instanceID: instance)
        #expect(await recover(operation))
        #expect(media.stagedMediaData(instanceID: instance) == bytes)
        #expect(await uploader.uploadCount == 0)
    }

    @Test func missingDamagedOrReplacedBytesHoldTheOriginalOperation() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let operation = try queued(answer(.media(photo(bytes: bytes))))
        #expect(await !recover(try queued(answer(.media(photo(bytes: nil))))))
        #expect(await !recover(try queued(answer(.media(photo(bytes: Data()))))))
        for files in [BrokenDailyRestaging.reject, .discard] {
            #expect(await !recover(operation, files: files))
        }
        #expect(await !recover(operation, files: CorruptedDailyRestaging()))
        let replacement = Data([44])
        try media.writeStagedMedia(replacement, instanceID: instance)
        #expect(await !recover(operation))
        #expect(media.stagedMediaData(instanceID: instance) == replacement)
        #expect(saved == nil)
    }
}

private nonisolated enum BrokenDailyRestaging: DailyAnswerMediaDraftStoring {
    case reject, discard

    func writeStagedMedia(_: Data, instanceID _: UUID) throws {
        if self == .reject { throw CocoaError(.fileWriteOutOfSpace) }
    }

    func stagedMediaData(instanceID _: UUID) -> Data? { nil }
    func removeStagedMedia(instanceID _: UUID) {}
    func clearAll() {}
}

private nonisolated final class CorruptedDailyRestaging: DailyAnswerMediaDraftStoring {
    private let stored = LockedBox<Data?>(nil)

    func writeStagedMedia(_: Data, instanceID _: UUID) throws { stored.mutate { $0 = Data([90]) } }
    func stagedMediaData(instanceID _: UUID) -> Data? { stored.value }
    func removeStagedMedia(instanceID _: UUID) {}
    func clearAll() {}
}

private nonisolated final class DroppingDailyDefaults: UserDefaults, @unchecked Sendable {
    override func set(_: Any?, forKey _: String) {}
}

extension DailyAnswerDraftRecoveryTests {
    @Test func recoveryRequiresAnActualProtectedReadback() throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let dropping = try #require(DroppingDailyDefaults(suiteName: suite))
        let store = UserDefaultsDailyChallengeDraftStore(defaults: dropping)
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
        #expect(!store.keepReturnedAnswer(answer(.text("Keep")), owner: owner, mediaStore: media, token: token))
        #expect(saved == nil)
    }

    @Test func aVoiceNoteSurvivesReopeningBothStores() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let voice = Payload.Media(
            draft: DailyAnswerMediaDraft(
                purpose: .voice, mimeType: "audio/mp4", fileExtension: "m4a", width: nil, height: nil,
                durationMs: 1_000, accessibilityText: "A voice greeting"
            ),
            coupleID: couple, reserveOperation: dailyFixedClientOperation(),
            finalizeOperation: dailyFixedClientOperation(), stagedData: bytes
        )
        let payload = answer(.media(voice))
        let operation = try queued(payload)
        #expect(await recover(operation, files: FileDailyAnswerMediaDraftStore(directoryURL: root)))
        #expect(saved == payload.content.restoredDraft)
        #expect(FileDailyAnswerMediaDraftStore(directoryURL: root).stagedMediaData(instanceID: instance) == bytes)
    }

    @Test func aLegacyMediaAnswerCanKeepItsOnlyStagedCopy() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let payload = Payload(instanceID: instance, answerID: UUID(), content: .media(photo(bytes: nil)))
        try media.writeStagedMedia(bytes, instanceID: instance)
        #expect(await recover(try queued(payload)))
        #expect(saved == payload.content.restoredDraft)
        #expect(media.stagedMediaData(instanceID: instance) == bytes)
    }

    @Test func aPurgeDuringUploadStopsBeforeTheAnswerAndCaptionAreSubmitted() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let upload = ObservedDailyUpload(purging: owner)
        let copies = EvictionRecorder()
        let sender = DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: upload, gateway: gateway, mediaDraftStore: media, imageCache: copies, draftStore: drafts
        )
        let operation = try queued(answer(.textAndMedia("Caption", photo(bytes: bytes))))
        await #expect(throws: CancellationError.self) {
            try await sender.send(operation, context: context)
        }
        #expect(await upload.submitted == bytes)
        #expect(await gateway.submittedPayloads.isEmpty)
        #expect(await copies.cached.isEmpty)
        #expect(saved == nil)
        #expect(media.stagedMediaData(instanceID: instance) == nil)
    }

    @Test func aLateRefusalAfterPurgeRestoresNeitherThePhotoNorTheCaption() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let upload = ObservedDailyUpload()
        let copies = EvictionRecorder()
        let sender = DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: upload, gateway: gateway, mediaDraftStore: media, imageCache: copies, draftStore: drafts
        )
        let refusal = PaeoniaConvexError.server(code: "23514", message: "Closed")
        await gateway.failSubmits(with: refusal) { [owner] in
            LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: owner)
        }
        let operation = try queued(answer(.textAndMedia("Caption", photo(bytes: bytes))))
        let outcome = try await sender.send(operation, context: context)
        #expect(outcome == .terminalFailure(refusal.description))
        #expect(await upload.submitted == bytes)
        #expect(await copies.cached.isEmpty)
        #expect(saved == nil)
        #expect(media.stagedMediaData(instanceID: instance) == nil)
    }

    @Test func replayingOrConfirmingAnOldUploadCannotSendOrDeleteAReplacement() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let upload = ObservedDailyUpload()
        let sender = DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: upload, gateway: gateway, mediaDraftStore: media, draftStore: drafts
        )
        let operation = try queued(answer(.media(photo(bytes: bytes))))
        let replacement = Data([91, 32])
        try media.writeStagedMedia(replacement, instanceID: instance)
        let result = try await sender.send(operation, context: context)
        #expect(result == .succeeded)
        #expect(await upload.submitted == bytes)
        #expect(media.stagedMediaData(instanceID: instance) == replacement)
        _ = try await sender.reconcile(.init(committed: true), for: operation, context: context)
        #expect(media.stagedMediaData(instanceID: instance) == replacement)

        // Even an identical photo may now be part of a different edited draft.
        let newer = DailyAnswerDraft(text: "A different caption", media: photo(bytes: nil).draft)
        drafts.setDraft(newer, for: instance, userID: owner)
        try media.writeStagedMedia(bytes, instanceID: instance)
        _ = try await sender.reconcile(.init(committed: true), for: operation, context: context)
        #expect(saved == newer)
        #expect(media.stagedMediaData(instanceID: instance) == bytes)
    }

    @Test func unverifiedSessionsAndStalePrivacyTokensCannotRestoreAnAnswer() async throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let payload = answer(.text("Keep"))
        let operation = try queued(payload)
        #expect(await !handler().recoverUnconfirmed(operation, context: context))
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
        LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: owner)
        #expect(!drafts.keepReturnedAnswer(payload, owner: owner, mediaStore: media, token: token))
        #expect(saved == nil)
    }
}

private actor ObservedDailyUpload: DailyAnswerMediaUploading {
    private let purgeOwner: UUID?
    private(set) var submitted: Data?

    init(purging owner: UUID? = nil) { purgeOwner = owner }

    func uploadMedia(
        _ media: DailyAnswerUploadMedia, answerID: UUID, coupleID _: UUID,
        reserveOperation _: SyncClientOperation, finalizeOperation _: SyncClientOperation
    ) throws -> UUID {
        submitted = media.data
        if let purgeOwner { LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: purgeOwner) }
        return answerID
    }
}
