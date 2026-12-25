import Foundation

protocol ThreadChatCaching: Actor {
    func updateMediaAlternative(_ edit: MediaAlternativeEdit, ownerUserID: UUID, unlessPurgedSince generation: Int)
    func summaries(ownerUserID: UUID) -> [ThreadChatSummary]
    func messages(ownerUserID: UUID, subjectID: UUID) -> [ThreadChatMessage]
    /// The messages still sending or failed, in every chat.
    func unsentMessages(ownerUserID: UUID) -> [ThreadChatMessage]
    /// Keeps the summaries. Returns whether they differ from what was kept.
    @discardableResult
    func saveSummaries(_ summaries: [ThreadChatSummary], ownerUserID: UUID) -> Bool
    /// Where `threads:get_conversation_threads` goes on from. Nil before the first page.
    func summaryCursor(ownerUserID: UUID) -> ThreadSummaryCursor?
    /// Applies one page of changed chats and keeps its cursor, unless `clearAll()` ran after
    /// `generation` was read. A page of another couple than the kept cursor's starts over.
    /// Returns whether the summaries changed.
    @discardableResult
    func saveSummaryPage(_ page: ThreadSummaryPage, ownerUserID: UUID, unlessPurgedSince generation: Int) -> Bool
    func saveMessages(
        _ messages: [ThreadChatMessage],
        ownerUserID: UUID,
        subjectID: UUID
    )
    func append(_ message: ThreadChatMessage, ownerUserID: UUID)
    /// Shows an unsent message as not sent. Returns whether the phone saved that, since the
    /// outbox drops its copy next.
    @discardableResult
    func markFailed(ownerUserID: UUID, clientOperationID: UUID) -> Bool
    /// A purge or a discarded local message invalidates an in-flight recovery.
    func recoveryGeneration() -> Int
    func recoverMessage(
        _ content: PendingChatContent, since generation: Int, token: LocalPrivacyWriteGuard.Token
    ) -> Bool
    /// Removes a message that failed to send, so a retry replaces it. Messages that
    /// are still sending or already sent are left alone.
    func discardFailed(ownerUserID: UUID, clientOperationID: UUID)
    /// Removes a message that is still sending or failed because the user took it back.
    func discardUnsent(ownerUserID: UUID, subjectID: UUID, clientOperationID: UUID)
    /// Shows a sent message as deleted, with no text, files or reactions, and clears the
    /// chat's preview when it was the newest message. Returns the media files the message
    /// had, so the caller can remove their cached copies.
    @discardableResult
    func markDeleted(ownerUserID: UUID, subjectID: UUID, messageID: UUID, at date: Date) -> [UUID]
    /// Like `markDeleted`, for a message whose chat is not known, such as one named in a push.
    /// Returns the media files the message had.
    @discardableResult
    func markDeletedInAnyChat(ownerUserID: UUID, messageID: UUID, at date: Date) -> [UUID]
    /// Replaces the copy shown while the message was sending with the one the server accepted.
    func confirm(_ send: ThreadChatConfirmedSend, ownerUserID: UUID)
    /// Changes one sent message in place, such as a view-once message this person opened.
    /// Returns the message as it was, or nil when the chat does not have it.
    @discardableResult
    func updateMessage(
        ownerUserID: UUID,
        subjectID: UUID,
        messageID: UUID,
        _ change: @Sendable (inout ThreadChatMessage) -> Void
    ) -> ThreadChatMessage?
    func clearAll()
    /// Empties `seenPartnerAnswers(ownerUserID:)` for a new couple.
    func forgetSeenPartnerAnswers(ownerUserID: UUID)
    /// Counts purges. A writer that suspends between reading and saving reads this
    /// first, then saves with `saveLiveMessages(_:ownerUserID:subjectID:unlessPurgedSince:)`.
    func purgeGeneration() -> Int
    /// The live feed's write of the newest page. It wins over every one-shot read of the
    /// chat that started before it. Writes nothing when `clearAll()` ran after `generation`
    /// was read. Returns whether it wrote.
    @discardableResult
    func saveLiveMessages(
        _ messages: [ThreadChatMessage],
        ownerUserID: UUID,
        subjectID: UUID,
        unlessPurgedSince generation: Int
    ) -> Bool
    /// Takes a ticket for a one-shot read of a chat's messages or rounds that is about to start.
    func beginFetch() -> Int
    /// Saves a one-shot read of the newest page, unless a live write, a purge, or a read
    /// that started later was saved for this chat after `ticket` was taken. Confirmed cached
    /// messages that the read lacks and that are newer than its newest message stay.
    /// Returns whether it wrote.
    @discardableResult
    func mergeFetchedMessages(
        _ messages: [ThreadChatMessage],
        ownerUserID: UUID,
        subjectID: UUID,
        ticket: Int
    ) -> Bool
    /// Like `saveSummaries`, but writes nothing when `clearAll()` ran after `generation`
    /// was read. Returns whether it wrote.
    @discardableResult
    func saveSummaries(
        _ summaries: [ThreadChatSummary],
        ownerUserID: UUID,
        unlessPurgedSince generation: Int
    ) -> Bool
    func gameTimeline(ownerUserID: UUID, subjectID: UUID) -> GameChatTimeline?
    @discardableResult
    func saveGameTimeline(_ timeline: GameChatTimeline, ownerUserID: UUID, subjectID: UUID,
                          older: Bool, unlessPurgedSince generation: Int) -> Bool
    /// The finished game last saved on this phone.
    func gameResult(ownerUserID: UUID, subjectID: UUID) -> GameConversationResult?
    @discardableResult
    func saveGameResult(
        _ result: GameConversationResult?, ownerUserID: UUID, subjectID: UUID, unlessPurgedSince generation: Int
    ) -> Bool
    /// The question's rounds as the server last sent them, so the page opens offline.
    func rounds(ownerUserID: UUID, subjectID: UUID) -> DailyQuestionChatRoundsRow?
    /// The live feed's write of the question's rounds. It wins over every one-shot read of
    /// them that started before it. Writes nothing when `clearAll()` ran after `generation`
    /// was read. Returns whether it wrote.
    @discardableResult
    func saveLiveRounds(
        _ rounds: DailyQuestionChatRoundsRow,
        ownerUserID: UUID,
        subjectID: UUID,
        unlessPurgedSince generation: Int
    ) -> Bool
    /// Saves a one-shot read of the question's rounds, under the same rule as
    /// `mergeFetchedMessages`. Returns whether it wrote.
    @discardableResult
    func saveFetchedRounds(
        _ rounds: DailyQuestionChatRoundsRow,
        ownerUserID: UUID,
        subjectID: UUID,
        ticket: Int
    ) -> Bool
    /// When this user last saw each thread, keyed by thread id. Only kept on this phone.
    func readMarks(ownerUserID: UUID) -> [UUID: ThreadChatMessageCursor]
    /// Records that the user has seen the thread up to `cursor`. An older cursor changes
    /// nothing. Returns whether it wrote.
    @discardableResult
    func markRead(ownerUserID: UUID, threadID: UUID, through cursor: ThreadChatMessageCursor) -> Bool
    /// Questions whose page the user has opened since the partner's answer showed up.
    /// Only kept on this phone.
    func seenPartnerAnswers(ownerUserID: UUID) -> Set<UUID>
    /// Records that the user has seen the partner's answer. Returns whether it wrote.
    @discardableResult
    func markPartnerAnswerSeen(ownerUserID: UUID, instanceID: UUID) -> Bool
    /// The daily question whose exchange the user hid on Us. Only kept on this phone.
    func hiddenExchange(ownerUserID: UUID) -> UUID?
    func hideExchange(ownerUserID: UUID, instanceID: UUID)
    /// The daily question under which Us said that the words can be hidden. Nil until it has.
    func hidingTipExchange(ownerUserID: UUID) -> UUID?
    func saveHidingTip(ownerUserID: UUID, instanceID: UUID)
}

extension ThreadChatCaching {
    /// Adds a page of older messages to the confirmed ones already kept, unless
    /// `clearAll()` ran after `generation` was read. Runs without suspending, so no
    /// live result lands between the read and the save. Returns whether it wrote.
    @discardableResult
    func mergeOlderMessages(
        _ older: [ThreadChatMessage],
        ownerUserID: UUID,
        subjectID: UUID,
        unlessPurgedSince generation: Int
    ) -> Bool {
        guard generation == purgeGeneration() else { return false }
        let confirmed = messages(ownerUserID: ownerUserID, subjectID: subjectID)
            .filter { $0.delivery == .sent }
        saveMessages(confirmed + older, ownerUserID: ownerUserID, subjectID: subjectID)
        return true
    }

    /// Drops the confirmed cached messages from before `cursor`, unless `clearAll()` ran after
    /// `generation` was read. Runs without suspending, like `mergeOlderMessages`.
    @discardableResult
    func trimMessages(
        before cursor: ThreadChatMessageCursor,
        ownerUserID: UUID,
        subjectID: UUID,
        unlessPurgedSince generation: Int
    ) -> Bool {
        guard generation == purgeGeneration() else { return false }
        let kept = messages(ownerUserID: ownerUserID, subjectID: subjectID).filter { message in
            message.isUnsent
                || (message.createdAt, message.id.uuidString) >= (cursor.createdAt, cursor.messageID.uuidString)
        }
        saveMessages(kept, ownerUserID: ownerUserID, subjectID: subjectID)
        return true
    }

    func gameTimeline(ownerUserID _: UUID, subjectID _: UUID) -> GameChatTimeline? { nil }
    func saveGameTimeline(_: GameChatTimeline, ownerUserID _: UUID, subjectID _: UUID,
                          older _: Bool, unlessPurgedSince _: Int) -> Bool { false }
    func gameResult(ownerUserID _: UUID, subjectID _: UUID) -> GameConversationResult? { nil }
    func saveGameResult(_: GameConversationResult?, ownerUserID _: UUID, subjectID _: UUID, unlessPurgedSince _: Int)
        -> Bool
    { false }
    func rounds(ownerUserID _: UUID, subjectID _: UUID) -> DailyQuestionChatRoundsRow? { nil }
    @discardableResult
    func saveLiveRounds(
        _: DailyQuestionChatRoundsRow,
        ownerUserID _: UUID,
        subjectID _: UUID,
        unlessPurgedSince _: Int
    ) -> Bool { false }
    @discardableResult
    func saveFetchedRounds(
        _: DailyQuestionChatRoundsRow,
        ownerUserID _: UUID,
        subjectID _: UUID,
        ticket _: Int
    ) -> Bool { false }
    func readMarks(ownerUserID _: UUID) -> [UUID: ThreadChatMessageCursor] { [:] }
    @discardableResult
    func markRead(ownerUserID _: UUID, threadID _: UUID, through _: ThreadChatMessageCursor) -> Bool { false }
    func seenPartnerAnswers(ownerUserID _: UUID) -> Set<UUID> { [] }
    @discardableResult
    func markPartnerAnswerSeen(ownerUserID _: UUID, instanceID _: UUID) -> Bool { false }
    func hiddenExchange(ownerUserID _: UUID) -> UUID? { nil }
    func hideExchange(ownerUserID _: UUID, instanceID _: UUID) {}
    func hidingTipExchange(ownerUserID _: UUID) -> UUID? { nil }
    func saveHidingTip(ownerUserID _: UUID, instanceID _: UUID) {}
}

/// Keeps the chat on disk, one file per user for the summaries and marks, and one file per
/// chat subject for its messages and rounds. A user's files are read once and then held in
/// memory, and a change writes only the file it touched, and only when something differs.
actor FileThreadChatCache: ThreadChatCaching {
    static let shared = FileThreadChatCache()

    private let files: ThreadChatCacheFiles
    private var generation = 0
    private var discards = 0
    var fetchOrder = ThreadChatFetchOrder()
    private var cores: [UUID: ThreadChatCoreDocument] = [:]
    /// Per user, the subject files read so far, keyed by subject id.
    private var subjectDocuments: [UUID: [String: ThreadChatSubjectDocument]] = [:]

    init(directoryURL: URL = FileThreadChatCache.defaultDirectoryURL()) {
        files = ThreadChatCacheFiles(directoryURL: directoryURL)
    }

    func summaries(ownerUserID: UUID) -> [ThreadChatSummary] {
        core(ownerUserID).summaries
    }

    func messages(ownerUserID: UUID, subjectID: UUID) -> [ThreadChatMessage] {
        subjectDocument(ownerUserID, subjectID.uuidString).messages
    }

    func unsentMessages(ownerUserID: UUID) -> [ThreadChatMessage] {
        subjectKeys(ownerUserID).flatMap { subjectDocument(ownerUserID, $0).messages.filter(\.isUnsent) }
    }

    @discardableResult
    func saveSummaries(_ summaries: [ThreadChatSummary], ownerUserID: UUID) -> Bool {
        let before = core(ownerUserID).summaries
        let changed = updateCore(ownerUserID) { $0.summaries = summaries }
        applyUnavailablePreviews(summaries, replacing: before, owner: ownerUserID)
        return changed
    }

    func summaryCursor(ownerUserID: UUID) -> ThreadSummaryCursor? {
        core(ownerUserID).summaryCursor
    }

    /// A new grant only rewinds the feed. A replacement archive also closes
    /// every existing read and withholds old contents until revalidated.
    func rewindAfterHistoryChange(owner: UUID, couple: UUID, historyChanged: Bool = false) throws {
        var pending = Set<UUID>()
        if historyChanged {
            generation += 1
            fetchOrder.purge()
            let keys = try files.savedSubjectKeys(owner).union((subjectDocuments[owner] ?? [:]).keys)
            for key in keys {
                let url = files.subjectURL(owner, key)
                guard var value = try subjectDocuments[owner]?[key] ??
                    files.load(ThreadChatSubjectDocument.self, from: url) else { continue }
                value.withholdHistory()
                pending.formUnion(value.messages.lazy.filter(\.isUnsent).map(\.id))
                try files.persist(value, to: url)
                subjectDocuments[owner, default: [:]][key] = value
            }
        }
        let url = files.coreURL(owner)
        if var updated = try cores[owner] ?? files.load(ThreadChatCoreDocument.self, from: url),
           historyChanged || updated.summaryCursor?.coupleID == couple {
            if historyChanged { updated.withholdHistory(keeping: pending) }
            updated.summaryCursor = nil
            try files.persist(updated, to: url)
            cores[owner] = updated
        }
        if historyChanged { LocalStoreChanges.post(.threadChat, ownerUserID: owner) }
    }

    @discardableResult
    func saveSummaryPage(_ page: ThreadSummaryPage, ownerUserID: UUID, unlessPurgedSince generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        let before = core(ownerUserID).summaries
        updateCore(ownerUserID) { $0.apply(page) }
        applyUnavailablePreviews(page.changes.compactMap(\.summary), replacing: before, owner: ownerUserID)
        return core(ownerUserID).summaries != before
    }

    func saveMessages(
        _ messages: [ThreadChatMessage],
        ownerUserID: UUID,
        subjectID: UUID
    ) {
        let before = self.messages(ownerUserID: ownerUserID, subjectID: subjectID)
        let next = ThreadChatMessage.visibleOrdered(remote: messages, optimistic: before)
        if updateSubject(ownerUserID, subjectID.uuidString, { $0.messages = next }) {
            applyHistoryChange(from: before, to: next, owner: ownerUserID, subject: subjectID)
        }
    }

    func append(_ message: ThreadChatMessage, ownerUserID: UUID) {
        let appended = updateSubject(ownerUserID, message.subjectID.uuidString) { document in
            // A confirmation that ran first already stored the final copy. Adding the
            // sending copy again would show a sent message as sending.
            if let operationID = message.clientOperationID, document.messages.contains(where: {
                $0.confirmsLocalSend(message) || ($0.clientOperationID == operationID && $0.delivery != .sending)
            }) {
                return
            }
            document.messages.removeAll { $0.clientOperationID == message.clientOperationID }
            document.messages.append(message)
            document.messages.sort { $0.createdAt < $1.createdAt }
        }
        if appended { updateCore(ownerUserID) { $0.updateSummary(for: message) } }
    }

    @discardableResult
    func markFailed(ownerUserID: UUID, clientOperationID: UUID) -> Bool {
        for key in subjectKeys(ownerUserID) {
            var document = subjectDocument(ownerUserID, key)
            guard let index = document.messages.firstIndex(where: {
                $0.clientOperationID == clientOperationID && $0.senderUserID == ownerUserID &&
                    $0.isUnsent && !$0.isDeleted
            }) else { continue }
            document.messages[index].delivery = .failed
            subjectDocuments[ownerUserID, default: [:]][key] = document
            return (try? files.persist(document, to: files.subjectURL(ownerUserID, key))) != nil
        }
        return false
    }

    func discardFailed(ownerUserID: UUID, clientOperationID: UUID) {
        discards &+= 1
        for key in subjectKeys(ownerUserID) {
            updateSubject(ownerUserID, key) { document in
                document.messages.removeAll { $0.clientOperationID == clientOperationID && $0.delivery == .failed }
            }
        }
    }

    func discardUnsent(ownerUserID: UUID, subjectID: UUID, clientOperationID: UUID) {
        discards &+= 1
        updateSubject(ownerUserID, subjectID.uuidString) { document in
            document.messages.removeAll { $0.clientOperationID == clientOperationID && $0.isUnsent }
        }
    }

    func confirm(_ send: ThreadChatConfirmedSend, ownerUserID: UUID) {
        var includeInSummary = false
        updateSubject(ownerUserID, send.subject.id.uuidString) { includeInSummary = $0.storeConfirmedMessage(send) }
        guard includeInSummary else { return }
        updateCore(ownerUserID) { $0.updateSummary(for: send) }
    }

    @discardableResult
    func updateMessage(
        ownerUserID: UUID,
        subjectID: UUID,
        messageID: UUID,
        _ change: @Sendable (inout ThreadChatMessage) -> Void
    ) -> ThreadChatMessage? {
        var before: ThreadChatMessage?
        updateSubject(ownerUserID, subjectID.uuidString) { document in
            guard let index = document.messages.firstIndex(where: { $0.id == messageID }) else { return }
            before = document.messages[index]
            change(&document.messages[index])
        }
        return before
    }

    func purgeGeneration() -> Int {
        generation
    }

    @discardableResult
    func saveSummaries(
        _ summaries: [ThreadChatSummary],
        ownerUserID: UUID,
        unlessPurgedSince generation: Int
    ) -> Bool {
        guard generation == self.generation else { return false }
        saveSummaries(summaries, ownerUserID: ownerUserID)
        return true
    }

    func rounds(ownerUserID: UUID, subjectID: UUID) -> DailyQuestionChatRoundsRow? {
        subjectDocument(ownerUserID, subjectID.uuidString).rounds
    }

    func readMarks(ownerUserID: UUID) -> [UUID: ThreadChatMessageCursor] {
        Dictionary(
            core(ownerUserID).readThroughByThreadID.compactMap { key, cursor in
                UUID(uuidString: key).map { ($0, cursor) }
            },
            uniquingKeysWith: max
        )
    }

    @discardableResult
    func markRead(ownerUserID: UUID, threadID: UUID, through cursor: ThreadChatMessageCursor) -> Bool {
        let key = threadID.uuidString
        if let current = core(ownerUserID).readThroughByThreadID[key], current >= cursor { return false }
        return updateCore(ownerUserID) { $0.readThroughByThreadID[key] = cursor }
    }

    func seenPartnerAnswers(ownerUserID: UUID) -> Set<UUID> {
        Set(core(ownerUserID).seenPartnerAnswerInstanceIDs.compactMap(UUID.init(uuidString:)))
    }

    @discardableResult
    func markPartnerAnswerSeen(ownerUserID: UUID, instanceID: UUID) -> Bool {
        let key = instanceID.uuidString
        guard !core(ownerUserID).seenPartnerAnswerInstanceIDs.contains(key) else { return false }
        return updateCore(ownerUserID) {
            $0.seenPartnerAnswerInstanceIDs.append(key)
            $0.trimSeenPartnerAnswers()
        }
    }

    func hiddenExchange(ownerUserID: UUID) -> UUID? {
        core(ownerUserID).hiddenExchangeInstanceID.flatMap(UUID.init(uuidString:))
    }

    func hideExchange(ownerUserID: UUID, instanceID: UUID) {
        updateCore(ownerUserID) { $0.hiddenExchangeInstanceID = instanceID.uuidString }
    }

    func hidingTipExchange(ownerUserID: UUID) -> UUID? {
        core(ownerUserID).hidingTipInstanceID.flatMap(UUID.init(uuidString:))
    }

    func saveHidingTip(ownerUserID: UUID, instanceID: UUID) {
        updateCore(ownerUserID) { $0.hidingTipInstanceID = instanceID.uuidString }
    }

    func clearAll() {
        generation += 1
        fetchOrder.purge()
        cores = [:]
        subjectDocuments = [:]
        files.removeAll()
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ThreadChatCache", isDirectory: true)
    }

    // MARK: - Memory and disk

    private func core(_ ownerUserID: UUID) -> ThreadChatCoreDocument {
        if let loaded = cores[ownerUserID] { return loaded }
        let loaded = files.read(ThreadChatCoreDocument.self, from: files.coreURL(ownerUserID))
            ?? ThreadChatCoreDocument()
        cores[ownerUserID] = loaded
        return loaded
    }

    /// Applies the change, and writes the file only when the document differs afterwards.
    @discardableResult
    func updateCore(_ ownerUserID: UUID, _ change: (inout ThreadChatCoreDocument) -> Void) -> Bool {
        let before = core(ownerUserID)
        var document = before
        change(&document)
        guard document != before else { return false }
        cores[ownerUserID] = document
        files.write(document, to: files.coreURL(ownerUserID))
        return true
    }

    func subjectDocument(_ ownerUserID: UUID, _ key: String) -> ThreadChatSubjectDocument {
        if let loaded = subjectDocuments[ownerUserID]?[key] { return loaded }
        let loaded = files.read(ThreadChatSubjectDocument.self, from: files.subjectURL(ownerUserID, key))
            ?? ThreadChatSubjectDocument()
        subjectDocuments[ownerUserID, default: [:]][key] = loaded
        return loaded
    }

    /// Every subject the user has a file for, or has read a document of.
    func subjectKeys(_ ownerUserID: UUID) -> Set<String> {
        files.subjectKeys(ownerUserID).union((subjectDocuments[ownerUserID] ?? [:]).keys)
    }

    @discardableResult
    func updateSubject(
        _ ownerUserID: UUID,
        _ key: String,
        _ change: (inout ThreadChatSubjectDocument) -> Void
    ) -> Bool {
        let before = subjectDocument(ownerUserID, key)
        var document = before
        change(&document)
        guard document != before else { return false }
        subjectDocuments[ownerUserID, default: [:]][key] = document
        files.write(document, to: files.subjectURL(ownerUserID, key))
        return true
    }
}

extension FileThreadChatCache {
    func recoveryGeneration() -> Int { generation &+ discards }

    /// A normal snapshot write is best effort. A recovered message may become the only copy,
    /// so publish it only after the protected file has been successfully committed.
    func recoverMessage(
        _ content: PendingChatContent, since version: Int, token: LocalPrivacyWriteGuard.Token
    ) -> Bool {
        guard !Task.isCancelled, version == recoveryGeneration() else { return false }
        let owner = content.message.senderUserID
        let key = content.subject.id.uuidString
        guard content.matches(cores[owner]), let document = try? files.persistRecovery(
            content, cached: subjectDocuments[owner]?[key], token: token
        ) else { return false }
        subjectDocuments[owner, default: [:]][key] = document
        return true
    }
}
