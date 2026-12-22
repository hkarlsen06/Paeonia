import Foundation

/// The persisted description of a queued daily answer. Carries everything the
/// background handler needs to finish sending it after a network blip or while
/// offline: which question and answer, and the answer content itself.
///
/// Text and partner-choice answers submit straight to the backend. A media answer
/// keeps its staged bytes in the queue alongside the draft and carries the
/// reserve/finalize operations so a retry never creates a duplicate asset.
nonisolated struct DailySubmitAnswerOperationPayload: Codable, Sendable, Equatable {
    let instanceID: UUID
    let answerID: UUID
    let content: Content
    /// Set for an answer to a topic question, which goes to `topics:submit_topic_answer`.
    /// Its `instanceID` is the topic instance id both phones derive (`TopicInstanceID`).
    var topicQuestionID: UUID?
    /// Earlier outbox rows have no couple here. Media and deterministic topic ids also identify it.
    var coupleID: UUID?

    /// What the queued answer is sending. The combined cases let one answer carry a
    /// text caption alongside a photo or a partner pick (kept as separate cases so
    /// already-queued single-kind operations still decode after an app update).
    nonisolated enum Content: Codable, Sendable, Equatable {
        case text(String)
        case partnerChoice(UUID)
        case media(Media)
        case textAndMedia(String, Media)
        case textAndPartnerChoice(String, UUID)
        /// A pick-one-of-two answer, alone or with its why line.
        case optionChoice(DailyAnswerOption)
        case textAndOptionChoice(String, DailyAnswerOption)

        /// The editable draft this answer came from, so an answer the server refuses
        /// for good can go back into the composer instead of disappearing.
        var restoredDraft: DailyAnswerDraft {
            switch self {
            case let .text(body):
                DailyAnswerDraft(text: body)
            case let .partnerChoice(userID):
                DailyAnswerDraft(partnerChoiceUserID: userID, selectedKind: .partnerChoice)
            case let .media(media):
                DailyAnswerDraft(selectedKind: media.draft.purpose == .voice ? .voice : .photo, media: media.draft)
            case let .textAndMedia(body, media):
                DailyAnswerDraft(text: body, media: media.draft)
            case let .textAndPartnerChoice(body, userID):
                DailyAnswerDraft(text: body, partnerChoiceUserID: userID)
            case let .optionChoice(option):
                DailyAnswerDraft(optionChoice: option)
            case let .textAndOptionChoice(body, option):
                DailyAnswerDraft(text: body, optionChoice: option)
            }
        }
    }

    /// The staged-media details a queued photo/voice answer needs to upload. The
    /// reserve/finalize operations are fixed here so retries stay idempotent, and
    /// the couple id scopes the upload (the reserve RPC requires it for couple media).
    nonisolated struct Media: Codable, Sendable, Equatable {
        let draft: DailyAnswerMediaDraft
        let coupleID: UUID
        let reserveOperation: SyncClientOperation
        let finalizeOperation: SyncClientOperation
        /// The exact bytes submitted by the user. Older rows may only have the staged file.
        let stagedData: Data?

        init(
            draft: DailyAnswerMediaDraft,
            coupleID: UUID,
            reserveOperation: SyncClientOperation,
            finalizeOperation: SyncClientOperation,
            stagedData: Data? = nil
        ) {
            self.draft = draft
            self.coupleID = coupleID
            self.reserveOperation = reserveOperation
            self.finalizeOperation = finalizeOperation
            self.stagedData = stagedData
        }
    }
}

/// Finishes a queued daily answer in the background. Text and partner-choice answers
/// submit directly; a media answer uploads its staged file first, then submits the
/// asset id. Reused on every retry, so a flaky connection eventually lands the answer
/// without losing it. The answer id (and, for media, the reserve/finalize/submit
/// operations) are fixed in the payload, so a retry never creates a duplicate answer
/// or asset.
struct DailySubmitAnswerPendingOperationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .submitDailyAnswer

    /// Puts a refused answer back into the owner's drafts.
    typealias DraftRestorer = @Sendable (
        _ ownerUserID: UUID,
        _ instanceID: UUID,
        _ draft: DailyAnswerDraft
    ) async -> Void

    private let mediaUploadService: any DailyAnswerMediaUploading
    private let gateway: any DailyChallengeGateway
    private let mediaDraftStore: any DailyAnswerMediaDraftStoring
    private let imageCache: (any DailyAnswerMediaImageCacheWriting)?
    private let draftStore: UserDefaultsDailyChallengeDraftStore?
    private let restoreDraft: DraftRestorer?

    init(
        mediaUploadService: any DailyAnswerMediaUploading,
        gateway: any DailyChallengeGateway,
        mediaDraftStore: any DailyAnswerMediaDraftStoring,
        imageCache: (any DailyAnswerMediaImageCacheWriting)? = nil,
        draftStore: UserDefaultsDailyChallengeDraftStore? = nil,
        restoreDraft: DraftRestorer? = nil
    ) {
        self.mediaUploadService = mediaUploadService
        self.gateway = gateway
        self.mediaDraftStore = mediaDraftStore
        self.imageCache = imageCache
        self.draftStore = draftStore
        self.restoreDraft = restoreDraft
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let requestData = operation.requestData else {
            return .terminalFailure("Missing daily answer payload")
        }

        guard context.session.userID == operation.ownerUserID else { throw ContentProtectionError.wrongContext }
        let attempt = Attempt(operation)
        var payload = try JSONDecoder().decodeQueuedPayload(DailySubmitAnswerOperationPayload.self, from: requestData)
        let mediaCouple = payload.media?.coupleID
        let current = context.session.relationshipCoupleID
        guard let couple = payload.coupleID ?? mediaCouple ?? current else { throw ContentProtectionError.unverified }
        let wrongTopic = payload.coupleID == nil && payload.topicQuestionID.map {
            TopicInstanceID.make(coupleID: couple, questionID: $0) != payload.instanceID
        } == true
        guard current == nil || current == couple, mediaCouple == nil || mediaCouple == couple,
              operation.coupleID == nil || operation.coupleID == couple, !wrongTopic else {
            return .terminalFailure("The daily answer belongs to another couple")
        }
        payload.coupleID = couple
        return try await send(payload, attempt: attempt)
    }

    private func send(
        _ payload: DailySubmitAnswerOperationPayload, attempt: Attempt
    ) async throws -> PendingSyncOperationSendResult {
        switch payload.content {
        case let .text(body):
            return try await submit(DailyAnswerPayload(text: body), payload: payload, attempt: attempt)
        case let .partnerChoice(userID):
            return try await submit(
                DailyAnswerPayload(partnerChoiceUserID: userID),
                payload: payload,
                attempt: attempt
            )
        case let .media(media):
            return try await sendMedia(media, text: nil, payload: payload, attempt: attempt)
        case let .textAndMedia(body, media):
            return try await sendMedia(media, text: body, payload: payload, attempt: attempt)
        case let .textAndPartnerChoice(body, userID):
            return try await submit(
                DailyAnswerPayload(text: body, partnerChoiceUserID: userID),
                payload: payload,
                attempt: attempt
            )
        case let .optionChoice(option):
            return try await submit(DailyAnswerPayload(optionChoice: option), payload: payload, attempt: attempt)
        case let .textAndOptionChoice(body, option):
            return try await submit(
                DailyAnswerPayload(text: body, optionChoice: option),
                payload: payload,
                attempt: attempt
            )
        }
    }

    nonisolated var showsGivenUpWrites: Bool { true }

    func gaveUp(on operation: PendingSyncOperationSnapshot, context: SyncContext) async {
        // The answer goes back into the drafts, like a refused one, so nothing is lost.
        let attempt = Attempt(operation)
        guard let data = operation.requestData,
              let payload = try? JSONDecoder().decode(DailySubmitAnswerOperationPayload.self, from: data),
              payload.matchesDestination(of: operation, in: context.session)
        else { return }
        _ = await refused(payload, attempt: attempt)
    }

    /// Uploads the staged bytes for a media answer, then submits the resulting asset
    /// (with an optional text caption alongside it). A later edit can already have
    /// replaced the staged file. The queued copy is authoritative when present.
    private func sendMedia(
        _ media: DailySubmitAnswerOperationPayload.Media,
        text: String?,
        payload: DailySubmitAnswerOperationPayload,
        attempt: Attempt
    ) async throws -> PendingSyncOperationSendResult {
        guard let bytes = media.stagedData ?? mediaDraftStore.stagedMediaData(instanceID: payload.instanceID),
              !bytes.isEmpty else {
            return .terminalFailure("Staged media missing")
        }

        let draft = media.draft
        guard draft.purpose != .threadPhoto else { throw ContentProtectionError.wrongContext }
        let uploadable = DailyAnswerUploadMedia(
            data: bytes, purpose: draft.purpose, mimeType: draft.mimeType, fileExtension: draft.fileExtension,
            width: draft.width, height: draft.height, durationMs: draft.durationMs
        )

        let generation = PaeoniaImageMemoryCache.generation
        try Task.checkCancellation()
        let assetID = try await mediaUploadService.uploadMedia(
            uploadable,
            answerID: payload.answerID,
            coupleID: media.coupleID,
            reserveOperation: media.reserveOperation,
            finalizeOperation: media.finalizeOperation
        )
        try Task.checkCancellation()
        guard LocalPrivacyWriteGuard.shared.isCurrent(attempt.token) else { throw CancellationError() }

        let result = try await submit(
            DailyAnswerPayload(
                text: text, mediaAssetIDs: [assetID], mediaAccessibilityText: media.draft.accessibilityText
            ),
            payload: payload,
            attempt: attempt
        )

        // Once sent, the staged copy is no longer needed. A refused answer keeps it,
        // because its draft points at it again.
        if result == .succeeded {
            if !Task.isCancelled, LocalPrivacyWriteGuard.shared.isCurrent(attempt.token) {
                let context = MediaReadContext(
                    draft.purpose == .voice ? .voice : .daily,
                    parentID: payload.answerID, authorID: attempt.operation.ownerUserID
                )
                await imageCache?.cacheImageData(bytes, for: assetID, context: context, generation: generation)
            }
            await removeSubmittedMedia(payload.instanceID, sent: bytes, attempt: attempt)
        }
        return result
    }

    func reconcile(
        _: OperationAcknowledgment, for operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard context.session.userID == operation.ownerUserID else { throw ContentProtectionError.wrongContext }
        let attempt = Attempt(operation)
        guard let data = operation.requestData else { throw PendingSyncOperationPayloadError() }
        let payload = try JSONDecoder().decodeQueuedPayload(DailySubmitAnswerOperationPayload.self, from: data)
        if let bytes = payload.media?.stagedData {
            await removeSubmittedMedia(payload.instanceID, sent: bytes, attempt: attempt)
        }
        return .succeeded
    }

    /// Submits the answer. When the server refuses it for good (for example its day
    /// ended, or it no longer fits the question), retrying would only keep it showing
    /// as "sending" forever. The operation stops instead, and the answer goes back
    /// into the drafts so nothing the user wrote is lost. Upload errors are not
    /// classified here and keep retrying.
    private func submit(
        _ answer: DailyAnswerPayload,
        payload: DailySubmitAnswerOperationPayload,
        attempt: Attempt
    ) async throws -> PendingSyncOperationSendResult {
        let operation = attempt.operation
        guard let coupleID = payload.coupleID else { throw ContentProtectionError.unverified }
        var answer = answer
        answer.destination = .init(ownerID: operation.ownerUserID, coupleID: coupleID)
        do {
            if let topicQuestionID = payload.topicQuestionID {
                try await gateway.submitTopicAnswer(
                    questionID: topicQuestionID,
                    instanceID: payload.instanceID,
                    answerID: payload.answerID,
                    payload: answer,
                    operation: operation.operation
                )
            } else {
                _ = try await gateway.submitAnswer(
                    instanceID: payload.instanceID,
                    answerID: payload.answerID,
                    payload: answer,
                    operation: operation.operation
                )
            }
            return .succeeded
        } catch let error as PaeoniaConvexError where Self.isPermanentRejection(error) {
            // The outbox has the only copy when the drafts could not take the answer back.
            guard await refused(payload, attempt: attempt) || PaeoniaEncryption.pendingIdentity == nil else {
                throw DeliveryUnconfirmed()
            }
            return .terminalFailure(error.description)
        }
    }

    /// Server rejections that a retry can never fix: a check failed (`23514`, such as
    /// an answer made after its day ended, or an answer in a private topic after the
    /// person took back their yes), the operation was replayed with different
    /// content (`23505`), or the question no longer exists (`22023`). Access errors
    /// (`42501`) keep retrying, because access can come back.
    nonisolated static func isPermanentRejection(_ error: PaeoniaConvexError) -> Bool {
        guard case let .server(code, _) = error else { return false }
        return ["23514", "23505", "22023"].contains(code)
    }
}

extension DailySubmitAnswerPendingOperationHandler {
    private nonisolated struct Attempt: Sendable {
        let operation: PendingSyncOperationSnapshot
        let token: LocalPrivacyWriteGuard.Token

        init(_ operation: PendingSyncOperationSnapshot) {
            self.operation = operation
            token = LocalPrivacyWriteGuard.shared.token(ownerUserID: operation.ownerUserID)
        }
    }

    func recoverUnconfirmed(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        let attempt = Attempt(operation)
        guard !Task.isCancelled, let data = operation.requestData,
              let payload = try? JSONDecoder().decode(DailySubmitAnswerOperationPayload.self, from: data),
              payload.canRecover(operation, in: context.session) else { return false }
        return await keep(payload, attempt: attempt)
    }

    /// Returns false when the drafts did not keep the answer, such as when the person has written
    /// another one since, or the phone could not save it.
    private func refused(_ payload: DailySubmitAnswerOperationPayload, attempt: Attempt) async -> Bool {
        guard !Task.isCancelled, LocalPrivacyWriteGuard.shared.isCurrent(attempt.token) else { return false }
        guard let restoreDraft else { return await keep(payload, attempt: attempt) }
        await restoreDraft(attempt.operation.ownerUserID, payload.instanceID, payload.content.restoredDraft)
        return true
    }

    @MainActor
    private func keep(_ payload: DailySubmitAnswerOperationPayload, attempt: Attempt) -> Bool {
        (draftStore ?? .shared).keepReturnedAnswer(
            payload, owner: attempt.operation.ownerUserID, mediaStore: mediaDraftStore, token: attempt.token
        )
    }

    @MainActor
    private func removeSubmittedMedia(_ instance: UUID, sent: Data, attempt: Attempt) {
        (draftStore ?? .shared).removeSubmittedMedia(
            instance, sent: sent, owner: attempt.operation.ownerUserID,
            mediaStore: mediaDraftStore, token: attempt.token
        )
    }
}

nonisolated extension DailySubmitAnswerOperationPayload {
    var media: Media? {
        switch content {
        case let .media(value), let .textAndMedia(_, value): value
        default: nil
        }
    }

    /// Daily instance IDs come from the queue scope. A legacy topic without a
    /// recorded destination also proves its couple through its deterministic ID.
    func canRecover(_ operation: PendingSyncOperationSnapshot, in session: SyncSession) -> Bool {
        guard matchesDestination(of: operation, in: session),
              let identity = PaeoniaEncryption.pendingIdentity, identity.userID == session.userID,
              identity.coupleID == session.activeCoupleID, identity.epochID != nil, let partner = identity.partnerID
        else { return false }
        guard let choice = content.restoredDraft.partnerChoiceUserID else { return true }
        return choice == identity.userID || choice == partner
    }

    func matchesDestination(of operation: PendingSyncOperationSnapshot, in session: SyncSession) -> Bool {
        guard operation.operationKind == .submitDailyAnswer, operation.ownerUserID == session.userID,
              operation.idempotencyScope == "daily-answer:\(instanceID.uuidString.lowercased())",
              let couple = session.activeCoupleID, session.relationshipCoupleID == couple,
              media?.draft.purpose != .threadPhoto else { return false }
        if let topicQuestionID, TopicInstanceID.make(coupleID: couple, questionID: topicQuestionID) != instanceID {
            return false
        }
        let references = [coupleID, operation.coupleID, media?.coupleID].compactMap { $0 }
        return (topicQuestionID != nil || !references.isEmpty) && references.allSatisfy { $0 == couple }
    }
}
