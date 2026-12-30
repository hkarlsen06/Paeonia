import Foundation

/// The server took the operation with an earlier request, whose answer was lost and which the phone can't
/// repeat. Only the receipt says what came of it.
nonisolated struct EarlierRequestTaken: Error {
    let mismatch: any Error
}

nonisolated extension PendingSyncOperationHandling {
    /// Retry once, after the server establishes the prior audience and tells
    /// us whether the original operation reached it before the keys changed.
    func sendRecoveringRotation(
        _ operation: PendingSyncOperationSnapshot, context: SyncContext,
        access: PendingSyncAccess?, lookup: OperationReceiptLookup?
    ) async throws -> PendingSyncOperationSendResult {
        if let access, let lookup, let settled = try await settleWithReceipt(
            operation, context: context, access: access, lookup: lookup
        ) { return settled }
        do {
            return try await send(operation, context: context)
        } catch let earlier as EarlierRequestTaken {
            guard let access, let lookup, let kind = try operation.receiptKind() else { throw earlier.mismatch }
            return try await reconcileReceipt(
                of: operation, kind: kind, context: context, access: access, lookup: lookup
            )
        } catch let change as RotationRequired {
            guard let access, let lookup, let identity = PaeoniaEncryption.pendingIdentity,
                  identity.coupleID != nil, identity.epochID != change.previousEpoch else {
                throw ContentProtectionError.revoked
            }
            guard let kind = try operation.receiptKind() else { throw DeliveryUnconfirmed() }
            let receipt = try await operation.confirm(
                kind: kind, epoch: change.previousEpoch, context: context, access: access, lookup: lookup
            )
            if receipt.committed {
                return try await reconcile(receipt, for: operation, context: context)
            }
            if await isTakenBack(operation, context: context) { return .succeeded }
            try access.validate(identity)
            return try await PaeoniaEncryption.$retryEpoch.withValue(change.previousEpoch) {
                try await send(operation, context: context)
            }
        }
    }

    /// Asks about an earlier try before an old write goes again, or ends. Nil when `send` decides what happens to it.
    private func settleWithReceipt(
        _ operation: PendingSyncOperationSnapshot, context: SyncContext,
        access: PendingSyncAccess, lookup: OperationReceiptLookup
    ) async throws -> PendingSyncOperationSendResult? {
        // No seal comparison happens for an unchanged epoch, a lost retry
        // file or an edit with only metadata. Check before any upload.
        let mustConfirm = operation.mustConfirmDelivery(in: context.session)
        guard mustConfirm || operation.mayHaveArrivedBeforeItsDayPassed, let kind = try operation.receiptKind()
        else { return nil }
        if try await onlyDeletes(operation, context: context) { return nil }
        guard let epoch = PaeoniaEncryption.pendingIdentity?.epochID else { throw ContentProtectionError.unverified }
        let receipt = try await operation.confirm(
            kind: kind, epoch: epoch, context: context, access: access, lookup: lookup
        )
        if receipt.committed { return try await reconcile(receipt, for: operation, context: context) }
        if mustConfirm { throw DeliveryUnconfirmed() }
        return nil
    }

    /// Settles a write the server may already have with what its receipt says, without sending it.
    private func reconcileReceipt(
        of operation: PendingSyncOperationSnapshot, kind: String, context: SyncContext,
        access: PendingSyncAccess, lookup: OperationReceiptLookup
    ) async throws -> PendingSyncOperationSendResult {
        guard let epoch = PaeoniaEncryption.pendingIdentity?.epochID else { throw ContentProtectionError.unverified }
        let receipt = try await operation.confirm(
            kind: kind, epoch: epoch, context: context, access: access, lookup: lookup
        )
        guard receipt.committed else { throw DeliveryUnconfirmed() }
        return try await reconcile(receipt, for: operation, context: context)
    }
}

nonisolated extension PendingSyncOperationSnapshot {
    fileprivate func confirm(
        kind: String, epoch: UUID, context: SyncContext,
        access: PendingSyncAccess, lookup: OperationReceiptLookup
    ) async throws -> OperationAcknowledgment {
        guard let identity = PaeoniaEncryption.pendingIdentity,
              try access.authorize(self, in: context.session) == identity else {
            throw ContentProtectionError.revoked
        }
        try access.validate(identity)
        let receipt: OperationAcknowledgment?
        do {
            receipt = try await lookup(operation, kind, epoch)
        } catch is CancellationError {
            throw CancellationError()
        } catch ContentProtectionError.expired,
                PaeoniaConvexError.server(code: PaeoniaConvexError.accessDeniedCode,
                                          message: "operation receipt unavailable") {
            // Only this refusal establishes a matching but unusable receipt.
            // Recheck the claim and the original identity before stopping it.
            receipt = nil
        } catch {
            // A failed lookup does not establish that the edit was absent.
            throw ContentProtectionError.staleRevision
        }
        guard try await context.pendingOperationStore.isSending(self) else { throw CancellationError() }
        try access.validate(identity)
        guard let receipt else { throw DeliveryUnconfirmed() }
        return receipt
    }

    var hasBeenAttempted: Bool {
        // An interruption refunds its retry budget but may have reached the server.
        attemptCount > 0 || lastFailureKind == .interrupted || status == .retrying
    }

    /// No try of it can have reached the server. `forgetTries` hides the tries of an old write, so an old one that
    /// anything has happened to counts as tried.
    var isUntried: Bool {
        !hasBeenAttempted && (lastAttemptAt == nil || !operation.outsideReceiptWindow)
    }

    func mustConfirmDelivery(in session: SyncSession) -> Bool {
        // A wait before the first attempt is still a new write, however old.
        hasBeenAttempted && operation.outsideReceiptWindow && !isDeletion && locationWithdrawal(in: session) == nil
    }

    /// The server takes something away only once, and each of these handlers knows what it answers when that is
    /// done. So they go again without a receipt, however old they are.
    private var isDeletion: Bool { operationKind.map(SyncPendingOperationKind.deletions.contains) ?? false }

    func receiptKind() throws -> String? {
        guard let operationKind else { throw ContentProtectionError.staleRevision }
        switch operationKind {
        case .submitDailyAnswer:
            guard let requestData else { throw ContentProtectionError.staleRevision }
            let payload = try JSONDecoder().decodeQueuedPayload(
                DailySubmitAnswerOperationPayload.self, from: requestData
            )
            return payload.topicQuestionID == nil ? "submit_daily_answer" : "submit_topic_answer"
        case .createChatThreadWithMessage:
            guard let requestData else { throw ContentProtectionError.staleRevision }
            let payload = try JSONDecoder().decodeQueuedPayload(CreateChatThreadPayload.self, from: requestData)
            return String(payload.subject.kind.createThreadFunction.dropFirst("threads:".count))
        case .setRelationshipStartedOn: return "set_couple_started_on"
        case .updateLatestPartnerLocation, .markGameRoundResultSeen,
             .storyChainMarkSeen, .countMindMeldRound, .markMindMeldRevealSeen, .markMindMeldEndSeen,
             .markConsensioRevealSeen, .guessMySpotRevealSeen, .exquisiteCorpseRevealSeen,
             .markHeartsSeen, .setFavorite, .setFirstDayStartedOn:
            return nil
        default: return Self.gameReceiptKinds[operationKind] ?? operationKind.rawValue
        }
    }

    private static let gameReceiptKinds: [SyncPendingOperationKind: String] = [
        .submitGameDrawing: "submit_drawing", .submitGameGuess: "submit_guess",
        .giveUpGameRound: "give_up_round", .reopenGameDrawing: "reopen_drawing",
        .storyChainStartStory: "start_story", .storyChainAddLine: "add_story_line",
        .storyChainNameStory: "name_story", .piccanteChoose: "piccante_size",
        .guessMySpotSend: "send_guess_my_spot_photo", .guessMySpotGuess: "submit_guess_my_spot_guess",
        .guessMySpotDeleteRound: "delete_guess_my_spot_round",
        .exquisiteCorpseSubmitPart: "submit_exquisite_corpse_part",
        .boardGameMove: "make_board_game_move", .boardGameRematch: "start_board_game_rematch"
    ]
}
