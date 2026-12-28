import Foundation

extension PendingSyncOperationHandling {
    static var missedItsDay: String { "The subscription came back more than a day after this was written" }

    /// Ends a send that can never go through. The outbox drops its copy after this, so a message
    /// its chat could not save stays in the outbox instead (`EncryptionUnconfirmedSection`).
    func refuseChatMessage(
        _ operation: PendingSyncOperationSnapshot, _ reason: String, context: SyncContext,
        in cache: any ThreadChatCaching
    ) async throws -> PendingSyncOperationSendResult {
        guard await keepRefusedChatMessage(operation, context: context, in: cache) else { throw DeliveryUnconfirmed() }
        return .terminalFailure(reason)
    }

    /// Shows a refused message as not sent, and puts it back when the chat never saved it, such
    /// as after iOS closed the app right after the tap. Returns false when the outbox has the only copy.
    func keepRefusedChatMessage(
        _ operation: PendingSyncOperationSnapshot, context: SyncContext, in cache: any ThreadChatCaching
    ) async -> Bool {
        let isSaved = await cache.markFailed(
            ownerUserID: operation.ownerUserID, clientOperationID: operation.operation.id
        )
        LocalStoreChanges.post(.threadChat, ownerUserID: operation.ownerUserID)
        if isSaved || PaeoniaEncryption.pendingIdentity == nil { return true }
        return await recoverChatMessage(
            operation, neverArrived: !operation.hasBeenAttempted, context: context, in: cache
        )
    }

    /// `neverArrived` says that the server took no try of it. Returns true without putting it back when the person
    /// deleted it, because then there is nothing to show, and the deletion goes to the server on its own.
    func recoverChatMessage(
        _ operation: PendingSyncOperationSnapshot, neverArrived: Bool = false, context: SyncContext,
        in cache: any ThreadChatCaching
    ) async -> Bool {
        if await isTakenBack(operation, context: context) { return true }
        let owner = operation.ownerUserID
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
        let generation = await cache.recoveryGeneration()
        guard operation.operationKind == operationKind, context.session.userID == owner,
              let identity = PaeoniaEncryption.pendingIdentity, identity.userID == owner,
              let couple = identity.coupleID, identity.epochID != nil, identity.partnerID != nil,
              context.session.activeCoupleID == couple, context.session.relationshipCoupleID == couple,
              operation.coupleID == nil || operation.coupleID == couple,
              let content = PendingChatContent(operation, neverArrived: neverArrived), content.coupleID == couple
        else { return false }

        // Include older, unscoped deletes. A lost send response may be the very reason
        // the deletion still names the send operation instead of a confirmed message.
        guard let deletes = try? await context.pendingOperationStore.operationsForMediaRetention(
            ownerUserID: owner, kind: .deleteThreadMessage
        ), deletes.allSatisfy(content.excludesDeletion),
              await cache.recoverMessage(content, since: generation, token: token)
        else { return false }
        LocalStoreChanges.post(.threadChat, ownerUserID: owner)
        return true
    }
}

extension FileThreadChatCache {
    /// Reads every file again, because memory holds an empty chat in place of one it couldn't read.
    /// What only memory has counts too, such as a failed message whose write to disk failed.
    func unsentMessagesForCleanup(ownerUserID: UUID) throws -> [ThreadChatMessage] {
        let saved = try files.savedSubjectKeys(ownerUserID).compactMap { key in
            try files.loadForRecovery(ThreadChatSubjectDocument.self, from: files.subjectURL(ownerUserID, key))
        }
        let inMemory = subjectDocuments[ownerUserID] ?? [:]
        return (saved + inMemory.values).flatMap { $0.messages.filter(\.isUnsent) }
    }

    func hideSharedChats(ownerUserID: UUID) {
        let before = core(ownerUserID)
        let unsent = Dictionary(uniqueKeysWithValues: subjectKeys(ownerUserID).compactMap { key in
            subjectDocument(ownerUserID, key).unsent(by: ownerUserID, in: before.summaries).map { (key, $0) }
        })
        generation += 1
        fetchOrder.purge()
        cores = [:]
        subjectDocuments = [ownerUserID: unsent]
        files.keepOnly(unsent, of: ownerUserID)
        updateCore(ownerUserID) { $0.hiddenExchangeInstanceID = before.hiddenExchangeInstanceID }
    }
}

nonisolated extension ThreadChatCacheFiles {
    func persistRecovery(
        _ content: PendingChatContent, cached: ThreadChatSubjectDocument?, token: LocalPrivacyWriteGuard.Token
    ) throws -> ThreadChatSubjectDocument? {
        let owner = content.message.senderUserID
        let url = subjectURL(owner, content.subject.id.uuidString)
        let saved = try loadForRecovery(ThreadChatSubjectDocument.self, from: url)
        var document = cached ?? saved ?? ThreadChatSubjectDocument()
        let core = try loadForRecovery(ThreadChatCoreDocument.self, from: coreURL(owner))
        guard content.matches(core), content.recover(in: &document) else { return nil }
        if let saved, saved.messages.contains(where: content.isStoredConfirmation),
           !document.messages.contains(where: content.isStoredConfirmation) { return nil }
        try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
            try persist(document, to: url)
        }
        return document
    }

    /// Nil only when there is no file. Throws when there is one that can't be read.
    func loadForRecovery<Document: Codable>(_ type: Document.Type, from url: URL) throws -> Document? {
        let saved = try load(type, from: url)
        if saved == nil, FileManager.default.fileExists(atPath: url.path) {
            throw CocoaError(.fileReadCorruptFile)
        }
        return saved
    }
}

nonisolated extension PendingChatContent {
    func excludesDeletion(_ operation: PendingSyncOperationSnapshot) -> Bool {
        guard operation.ownerUserID == message.senderUserID, let data = operation.requestData,
              let payload = try? JSONDecoder().decode(DeleteChatMessagePayload.self, from: data) else { return false }
        switch payload.target {
        case let .message(id): return id != message.id
        case let .sentBy(id): return id != message.clientOperationID
        }
    }

    func matches(_ core: ThreadChatCoreDocument?) -> Bool {
        guard let core else { return true }
        if let cursor = core.summaryCursor, cursor.coupleID != coupleID { return false }
        for summary in core.summaries where summary.subject.id == subject.id || summary.threadID == message.threadID {
            guard summary.coupleID == coupleID, summary.subject == subject,
                  message.threadID == nil || summary.threadID == message.threadID else { return false }
            if summary.lastMessageID == message.id, summary.lastMessageUnreadable == true { return false }
        }
        return true
    }

    func isStoredConfirmation(_ row: ThreadChatMessage) -> Bool {
        !row.isUnsent && (row.id == message.id || row.clientOperationID == message.clientOperationID)
    }

    /// The recipient could have opened a view-once message already.
    private var canRestore: Bool { (neverArrived || message.viewOnce == nil) && message.hasItsContent }

    /// Keep an authenticated row exactly as received, including edits. Never turn an unreadable
    /// or deleted message back into its earlier plaintext from the queue.
    func recover(in document: inout ThreadChatSubjectDocument) -> Bool {
        let matches = document.messages.indices.filter { index in
            let row = document.messages[index]
            return row.id == message.id || row.clientOperationID == message.clientOperationID
        }
        guard matches.count <= 1 else { return false }
        if let index = matches.first {
            let row = document.messages[index]
            if !row.isUnsent { return row.confirmsLocalSend(message) }
            guard row.samePendingMessage(as: message), canRestore else { return false }
            document.messages[index].delivery = .failed
        } else {
            guard canRestore else { return false }
            var failed = message
            failed.delivery = .failed
            document.messages.append(failed)
            document.messages.sort { $0.createdAt < $1.createdAt }
        }
        return true
    }
}

nonisolated extension ThreadChatMessage {
    /// A late encrypted result can arrive after the operation left the queue. It retains
    /// the message id through edits, even when the feed can no longer link the operation.
    func confirmsLocalSend(_ pending: Self) -> Bool {
        guard delivery == .sent, !isServerRow, unreadable != true, id == pending.id,
              subjectID == pending.subjectID, senderUserID == pending.senderUserID, let threadID,
              pending.threadID == nil || pending.threadID == threadID, let operation = pending.clientOperationID
        else { return false }
        if let clientOperationID { return clientOperationID == operation }
        return bodyRevision != nil
    }

    func replacesPendingCopy(_ pending: Self) -> Bool {
        if id == pending.id, unreadable == true || isDeleted { return true }
        if confirmsLocalSend(pending) { return true }
        guard let operation = pending.clientOperationID, clientOperationID == operation,
              subjectID == pending.subjectID, senderUserID == pending.senderUserID else { return false }
        return pending.threadID == nil || pending.threadID == threadID
    }

    fileprivate func samePendingMessage(as queued: Self) -> Bool {
        id == queued.id && subjectID == queued.subjectID && threadID == queued.threadID &&
            senderUserID == queued.senderUserID && clientOperationID == queued.clientOperationID &&
            body == queued.body && voice == queued.voice && attachments == queued.attachments &&
            replyTo == queued.replyTo && viewOnce == queued.viewOnce && !isDeleted &&
            unreadable != true && !isServerRow && editedAt == nil && bodyRevision == nil
    }

    fileprivate var hasItsContent: Bool {
        if let voice { return voice.data?.isEmpty == false && attachments == nil && body.isEmpty }
        if let attachments { return !attachments.isEmpty && attachments.allSatisfy(\.hasLocalCopy) }
        return !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private nonisolated extension ThreadChatAttachment {
    var hasLocalCopy: Bool {
        switch (kind, local) {
        case let (.photo, .bytes(data)): return !data.isEmpty
        case let (.gif, .file(name)), let (.video, .file(name)):
            guard let url = localFileURL, name == url.lastPathComponent,
                  let attributes = try? url.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .isReadableKey, .fileSizeKey
                  ]) else { return false }
            return attributes.isRegularFile == true && attributes.isSymbolicLink == false &&
                attributes.isReadable == true && (attributes.fileSize ?? 0) > 0
        default: return false
        }
    }
}

extension ThreadChatCaching {
    /// Notes the couple on unsent words in "Just us" that an earlier build kept without one. Only for a
    /// phone that can hold no other couple's chats. Returns whether there were any.
    func claimUnsentMessages(ownerUserID: UUID, for coupleID: UUID) -> Bool {
        let subjectID = ThreadChatSubject.coupleChatID
        let unclaimed = messages(ownerUserID: ownerUserID, subjectID: subjectID).filter {
            $0.isUnsent && $0.threadID == nil && $0.coupleID == nil
        }
        for message in unclaimed {
            updateMessage(ownerUserID: ownerUserID, subjectID: subjectID, messageID: message.id) {
                $0.coupleID = coupleID
            }
        }
        return !unclaimed.isEmpty
    }
}
