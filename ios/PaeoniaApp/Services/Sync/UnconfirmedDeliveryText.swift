import Foundation

/// Only local writing with a known destination belongs in the delivery review.
/// Chat and call replies need the chat cache's retraction and replacement checks.
/// Stories check withdrawals in their cache, and letters keep a separate draft outside
/// the sync queue. An answer is here only when a newer draft kept it out of its composer.
nonisolated enum UnconfirmedDeliveryText {
    static func read(_ operation: PendingSyncOperationSnapshot, for identity: EncryptionIdentity) -> String? {
        guard operation.status == .unconfirmed, let couple = identity.coupleID,
              operation.coupleID == couple, identity.epochID != nil,
              let partner = identity.partnerID, partner != identity.userID,
              operation.isVisible(to: identity), let data = operation.requestData,
              let fields = try? writing(in: operation, data: data) else { return nil }
        return fields.compactMap(displayable).joined(separator: "\n\n").trimmedNonEmpty
    }

    // swiftlint:disable:next cyclomatic_complexity
    private static func writing(in operation: PendingSyncOperationSnapshot, data: Data) throws -> [String?] {
        let scope = operation.idempotencyScope
        switch operation.operationKind {
        case .submitDailyAnswer:
            return try answer(operation, data: data)
        case .upsertMemoryNote:
            return try note(operation, data: data)
        case .createMemory, .updateMemory, .attachMemoryMedia:
            return try memory(operation, data: data)
        case .saveCountdown:
            let countdown = try JSONDecoder().decode(CustomCountdown.self, from: data)
            return scope == "couple_dates" && countdown.unreadable != true ? [countdown.title] : []
        case .saveTogetherItem:
            // A checkmark has the same scope and decodes as a save, even for the partner's title.
            let decoder = JSONDecoder()
            guard scope == "visits", (try? decoder.decode(SetTogetherItemDonePayload.self, from: data)) == nil
            else { return [] }
            return [try decoder.decode(SaveTogetherItemPayload.self, from: data).title]
        case .updateMediaAlternative:
            // The other descriptions could disclose a withdrawn post or a hidden answer.
            let edit = try JSONDecoder().decode(MediaAlternativeEdit.self, from: data)
            guard scope == edit.target.scope, case .widgetDrawing = edit.target else { return [] }
            return [edit.text]
        default:
            return try game(operation, data: data)
        }
    }

    private static func answer(_ operation: PendingSyncOperationSnapshot, data: Data) throws -> [String?] {
        let answer = try JSONDecoder().decode(DailySubmitAnswerOperationPayload.self, from: data)
        // The person may have taken back their yes to a private topic since.
        guard operation.idempotencyScope == "daily-answer:\(answer.instanceID.encryptionID)",
              answer.topicQuestionID == nil else { return [] }
        return [answer.content.restoredDraft.text]
    }

    private static func note(_ operation: PendingSyncOperationSnapshot, data: Data) throws -> [String?] {
        let note = try JSONDecoder().decode(UpsertMemoryNoteOperationPayload.self, from: data)
        guard operation.idempotencyScope == "memory-note:\(note.memoryID.encryptionID)" else { return [] }
        guard let contribution = note.joinedWriting else { return [note.body] }
        // A join can prepend an earlier note read from the server.
        guard contribution.coupleID == operation.coupleID, contribution.joinedFrom != nil,
              contribution.uploads.isEmpty, contribution.optimisticMedia.isEmpty, contribution.mediaAssetIDs.isEmpty,
              let body = contribution.noteBody, note.body == body || note.body.hasSuffix("\n\n\(body)")
        else { return [] }
        return [body]
    }

    private static func memory(_ operation: PendingSyncOperationSnapshot, data: Data) throws -> [String?] {
        let decoder = JSONDecoder()
        let scope = operation.idempotencyScope
        switch operation.operationKind {
        case .createMemory:
            let created = try decoder.decode(CreateMemoryOperationPayload.self, from: data)
            guard scope == "memory:\(created.memoryID.encryptionID)",
                  created.mediaAssetIDs == created.optimisticMedia.map(\.mediaAssetID),
                  owns(created.optimisticMedia, uploads: created.uploads, owner: operation.ownerUserID)
            else { return [] }
            return [created.callID == nil ? created.title : nil, created.noteBody]
                + created.uploads.map(\.accessibilityText)
        case .updateMemory:
            let edit = try decoder.decode(UpdateMemoryOperationPayload.self, from: data)
            guard scope == "memory:\(edit.memoryID.encryptionID)" else { return [] }
            return [edit.title == edit.baseTitle ? nil : edit.title] + edit.photoDescriptions.map(\.text)
        case .attachMemoryMedia:
            let edit = try decoder.decode(AttachMemoryMediaOperationPayload.self, from: data)
            guard scope == "memory-media:\(edit.memoryID.encryptionID)",
                  edit.mediaAssetIDs == edit.optimisticMedia.map(\.mediaAssetID),
                  owns(edit.optimisticMedia, uploads: edit.uploads, owner: operation.ownerUserID) else { return [] }
            return edit.uploads.map(\.accessibilityText)
        default:
            return []
        }
    }

    private static func owns(
        _ media: [MemoryMediaSnapshot], uploads: [MemoryQueuedUpload], owner: UUID
    ) -> Bool {
        media.allSatisfy { $0.ownerUserID == owner && $0.isVisible } && uploads.allSatisfy { upload in
            media.contains { $0.mediaAssetID == upload.mediaAssetID && $0.memoryMediaID == upload.memoryMediaID }
        }
    }

    /// Skip catalog suggestions, hidden words, guesses and unrevealed moves.
    private static func game(_ operation: PendingSyncOperationSnapshot, data: Data) throws -> [String?] {
        let decoder = JSONDecoder()
        let scope = operation.idempotencyScope
        switch operation.operationKind {
        case .storyChainAddLine:
            let line = try decoder.decode(StoryChainQueuedLine.self, from: data)
            guard scope == "story-chain-line:\(line.lineID.encryptionID)" else { return [] }
            return [line.text, line.dareWordID == nil && line.choiceLanguage == nil ? line.dareWord : nil]
        case .storyChainNameStory:
            let name = try decoder.decode(StoryChainQueuedName.self, from: data)
            return scope == "story-chain-name:\(name.storyID.encryptionID)" ? [name.title] : []
        case .placeConsensioSpot:
            let move = try decoder.decode(ConsensioPlacePayload.self, from: data)
            guard scope == "consensio-place:\(move.roundID.encryptionID)",
                  case let .own(subject, left, right) = move.topic else { return [] }
            return [subject, left, right]
        case .boardGameMove:
            let move = try decoder.decode(BoardGameMovePayload.self, from: data)
            guard scope == BoardGamePendingWork.scope(for: move.kind),
                  [.connectFour, .dotsAndBoxes, .ultimateTicTacToe, .ludo].contains(move.kind) else { return [] }
            return [move.stake]
        default:
            return []
        }
    }

    private static func displayable(_ field: String?) -> String? {
        guard let text = field?.trimmedNonEmpty, !text.hasPrefix("p1."), UUID(uuidString: text) == nil,
              !text.hasPrefix("file:"), !text.hasPrefix("/") else { return nil }
        if text.first == "{" || text.first == "[", (try? JSONSerialization.jsonObject(with: Data(text.utf8))) != nil {
            return nil
        }
        return text
    }
}
