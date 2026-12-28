import Foundation
import Observation

@Observable
final class ThreadChatViewModel {
    enum Notice: Equatable {
        case loadFailed(PaeoniaFailure)
        /// The message could not be saved on this phone. It stays in the message field.
        case sendFailed
        /// The message was saved but the server turned it down. It stays in the list, marked as failed.
        case deliveryFailed
        case messageTooLong
        case unavailable
        /// A recording could not be turned into a message on this phone.
        case voiceFailed
        case voiceDraftReadFailed
        case voiceDraftSaveFailed
        /// A message with attachments could not be saved to send. Everything stays in the composer.
        case attachmentsFailed
        /// A saved draft's video is no longer on this phone, so the draft lost it.
        case draftMediaMissing
        case photoDraftReadFailed
        case photoDraftSaveFailed
        /// A change to a sent message didn't reach the server. The text stays in the box.
        case editFailed(PaeoniaFailure)
        /// The five minutes to change a message ran out.
        case editWindowClosed
        /// A reaction didn't reach the server. The earlier one shows again.
        case reactionFailed(PaeoniaFailure)
        /// Taking a message back could not be saved on this phone. The message stays.
        case deleteFailed
        /// The message is still on its way to the server, so it can't be taken back yet.
        case deleteWaiting
        /// A view-once photo or video was opened too long ago, or ran out, so it can't be kept.
        case viewOnceGone
        /// Opening or keeping a view-once photo or video could not be saved on this phone.
        case viewOnceFailed
    }

    static let maximumMessageLength = 4_000

    /// What the chat is about: a question, a memory or a story.
    let subject: ThreadChatSubject
    let coupleID: UUID
    let voiceDraftStore: FileThreadChatVoiceDraftStore
    let voiceDraftGeneration: Int
    let attachmentDraftStore: FileThreadChatAttachmentDraftStore
    let attachmentDraftGeneration: Int
    /// The card that opens a memory's or a story's chat. Nil in a question's chat, which opens
    /// with its question. `ThreadChatScreen` replaces it when a memory's note changes.
    var header: ThreadChatHeader?
    /// The day the page was opened from. The page shows every day of this question. Nil in a
    /// memory's or a story's chat, which has no days and no answers.
    private(set) var question: DailyChallengeQuestion?
    /// The days of the question as the server last sent them, oldest first. Nil until
    /// this phone has any copy of that list.
    private(set) var loadedRounds: [DailyChallengeQuestion]?
    /// The server has answered in this visit, so its list is up to date.
    var roundsAreConfirmed = false
    /// The lookup that opened this chat just read the days. Used by the first `load()`.
    @ObservationIgnored private var skipsNextRoundsRead = false
    /// The page opens on the question's newest day instead of on `question`'s own day.
    private let focusesNewest: Bool
    /// The partner's answer on the opened day plays its reveal when it shows, once. Set
    /// before the page reads the chat, because that read marks the answer seen.
    @ObservationIgnored var revealsPartnerAnswer = false
    let service: any ThreadChatServicing
    let operationProvider: any SyncClientOperationProviding
    private var syncAfterLocalChange: (@MainActor () async -> Void)?
    private(set) var participants: DailyChallengeParticipants
    private(set) var messages: [ThreadChatMessage] = [] {
        didSet { cachedSavedReactions = nil }
    }
    private(set) var threadID: UUID?
    private(set) var isLoading = true
    var historyLoadFailure: PaeoniaFailure?
    /// Becomes true once the screen has read this phone's copy of the chat.
    private(set) var hasReadStore = false
    var notice: Notice?
    /// Older messages may exist on the server than the ones this phone has. The chat opens
    /// on the newest page, and the person scrolling up loads the rest.
    private(set) var hasOlderMessages = false
    var isLoadingOlderMessages = false
    /// The server said the oldest message of the chat is already on this phone.
    var hasReachedChatStart = false
    /// Finished results interleaved with this game's messages.
    var gameReferences: [GameChatResultReference] = []
    var gameResults: [UUID: GameConversationResult] = [:]
    /// Results start collapsed. Opening one keeps it open for this visit.
    var expandedGameResultIDs: Set<UUID> = []
    /// Runs of finished games opened this visit, by the id of a game in the run.
    var expandedGameRunIDs: Set<UUID> = []
    var gameResultLoadStates: [UUID: GameConversationLoadState] = [:]
    var focusedGameResultID: UUID?
    /// The message, answer or finished result the next send replies to.
    var replyTarget: ThreadChatReplyTarget?
    /// The user's own message whose text the composer is changing.
    var edit: MessageEdit?
    /// The user's own message waiting for them to confirm taking it back.
    var deleteTarget: ThreadChatMessage?
    var isCancellingSend = false
    private(set) var pendingDeletions = ThreadChatPendingDeletions()
    /// Changes when the composer should take focus, for example after picking a reply.
    var composerFocusRequest = 0
    /// Typing dots and read receipts.
    let presence: ThreadChatPresenceModel
    /// The reactions on the page's answers, as this phone last saved them. A message
    /// carries its own.
    private(set) var savedAnswerReactions: [DailyAnswerReaction] = [] {
        didSet { cachedSavedReactions = nil }
    }
    /// Cached reaction map invalidated whenever `messages` or `savedAnswerReactions` changes,
    /// avoiding rebuilding an O(N) dictionary on every visible cell dequeue.
    @ObservationIgnored var cachedSavedReactions: [ThreadChatItemID: [EmojiReaction]]?
    /// The user's reactions that the saved copy doesn't show yet. They show at once and
    /// stay until the saved copy agrees or the server turns them down.
    let reactionEditor = ReactionEditor()
    /// True while the chat is on screen and the app is in front, so reading counts.
    private var isScreenActive = false
    private var visibleNewestMessageID: UUID?
    private var visiblePartnerAnswerIDs: Set<UUID> = []
    /// Which days the server has heard, during this visit, that the partner's answer was
    /// seen, or is hearing it now.
    private var answerSeenUploads: [UUID: AnswerSeenUpload] = [:]
    private enum AnswerSeenUpload { case sending, sent }
    private var newestPartnerMessage: ThreadChatMessage?
    /// The partner's latest message that came in while the chat was on screen, for VoiceOver.
    private(set) var arrivedMessage: ThreadChatMessage?
    private var hasQueuedThreadCreation = false
    var isQueueing = false
    /// Counts reads of the store. A read that finishes after a newer one started
    /// holds older data, so it must not replace what the newer read showed.
    private var readGeneration = 0
    /// Failed messages the screen has already shown. `nil` until the first read, so
    /// a failure from an earlier visit shows its red icon but raises no banner.
    private var seenFailedOperationIDs: Set<UUID>?
    private(set) var hasFailedDelivery = false
    /// One live observer task per expanded game result, so expanding or collapsing one
    /// card never tears down and re-fetches every other expanded card.
    @ObservationIgnored var expandedGameResultTasks: [UUID: Task<Void, Never>] = [:]

    /// Opens the chat of `subject`. A question's chat passes its `question`, the day the page
    /// opened from. `focusesNewest` targets the latest message for a message-driven opening.
    /// A memory's or a story's chat passes
    /// the `header` that says what the conversation is about.
    init(
        subject: ThreadChatSubject,
        coupleID: UUID,
        header: ThreadChatHeader? = nil,
        question: DailyChallengeQuestion? = nil,
        participants: DailyChallengeParticipants,
        focusesNewest: Bool = false,
        service: (any ThreadChatServicing)? = nil,
        operationProvider: (any SyncClientOperationProviding)? = nil,
        syncAfterLocalChange: (@MainActor () async -> Void)? = nil,
        voiceDraftStore: FileThreadChatVoiceDraftStore = .shared,
        attachmentDraftStore: FileThreadChatAttachmentDraftStore = .shared
    ) {
        self.subject = subject
        self.coupleID = coupleID
        self.voiceDraftStore = voiceDraftStore
        voiceDraftGeneration = voiceDraftStore.generation
        self.attachmentDraftStore = attachmentDraftStore
        attachmentDraftGeneration = attachmentDraftStore.generation
        self.header = header
        self.question = question
        self.participants = participants
        self.focusesNewest = focusesNewest
        let service = service ?? ThreadChatServiceFactory.makeDefault()
        self.service = service
        presence = ThreadChatPresenceModel(coupleID: coupleID, subject: subject, service: service)
        self.operationProvider = operationProvider ?? SyncClientOperationFactory.shared
        self.syncAfterLocalChange = syncAfterLocalChange
    }

    /// A question's chat. Message-driven openings target the latest message;
    /// archival openings target the supplied answer round.
    convenience init(
        question: DailyChallengeQuestion,
        participants: DailyChallengeParticipants,
        focusesNewest: Bool = false,
        service: (any ThreadChatServicing)? = nil,
        operationProvider: (any SyncClientOperationProviding)? = nil,
        syncAfterLocalChange: (@MainActor () async -> Void)? = nil
    ) {
        self.init(
            subject: .question(question.questionID),
            coupleID: question.coupleID,
            question: question,
            participants: participants,
            focusesNewest: focusesNewest,
            service: service,
            operationProvider: operationProvider,
            syncAfterLocalChange: syncAfterLocalChange
        )
    }

    /// Where the page opens: the newest message when people have written after the day
    /// it opens on, otherwise the start of that day.
    var openingScroll: DailyChatRounds.OpeningScroll {
        if focusesNewest { return .newestMessage }
        return DailyChatRounds.openingScroll(rounds: rounds, focusing: question?.id, messages: messages)
    }

    func refreshParticipants(_ participants: DailyChallengeParticipants) {
        self.participants = participants
    }

    /// The question changes while the screen is open, for example when the partner
    /// answers and the chat opens up.
    func refreshQuestion(_ question: DailyChallengeQuestion) {
        guard question.id == self.question?.id else { return }
        self.question = question
    }

    /// The server's list of days has arrived.
    var hasLoadedRounds: Bool { loadedRounds != nil }

    /// Reads this phone's copy of the chat. Called before the screen opens, so its
    /// first frame already shows every message and nothing moves in after it appears.
    /// With `roundsWereJustRead`, the saved days came from the server moments ago, so the
    /// first `load()` doesn't ask for them again.
    func prepare(roundsWereJustRead: Bool = false) async {
        guard let ownerUserID = participants.currentUserID, isChatAvailable else { return }
        await readStore(ownerUserID: ownerUserID)
        if roundsWereJustRead, hasLoadedRounds {
            roundsAreConfirmed = true
            skipsNextRoundsRead = true
        }
    }

}

extension ThreadChatViewModel {
    func load() async {
        isLoading = true
        defer { isLoading = false }
        guard let ownerUserID = participants.currentUserID, isChatAvailable else {
            notice = .unavailable
            return
        }

        await readStore(ownerUserID: ownerUserID)
        if case let .game(game) = subject {
            do {
                try await service.refreshGameTimeline(ownerUserID: ownerUserID, subject: game)
                historyLoadFailure = nil
                await readStore(ownerUserID: ownerUserID)
            } catch {
                handleHistoryFailure(error)
            }
            return
        }

        // The days come first, so an earlier day shows before the messages arrive. A failed
        // read keeps the days already on screen.
        let skipsRoundsRead = skipsNextRoundsRead
        skipsNextRoundsRead = false
        if question != nil, !skipsRoundsRead, (try? await service.refreshRounds(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            questionID: subject.id
        )) != nil {
            roundsAreConfirmed = true
            await readStore(ownerUserID: ownerUserID)
        }

        do {
            try await refreshThreadAndMessages(ownerUserID: ownerUserID)
            historyLoadFailure = nil
        } catch {
            handleHistoryFailure(error)
        }
    }

    /// The phone usually knows the thread already, so its messages don't wait for every page
    /// of the chat list. On a new phone that wait left the chat blank.
    private func refreshThreadAndMessages(ownerUserID: UUID) async throws {
        let knownThreadID = threadID
        async let summaries = service.refreshThreadSummaries(ownerUserID: ownerUserID)
        if let knownThreadID {
            try await refreshMessages(ownerUserID: ownerUserID, threadID: knownThreadID)
        }
        threadID = try await chatThreadID(in: summaries) ?? threadID
        if let threadID, threadID != knownThreadID {
            try await refreshMessages(ownerUserID: ownerUserID, threadID: threadID)
        }
    }

    private func refreshMessages(ownerUserID: UUID, threadID: UUID) async throws {
        _ = try await service.refreshMessages(ownerUserID: ownerUserID, subjectID: subject.id, threadID: threadID)
        await readStore(ownerUserID: ownerUserID)
    }

    /// Re-reads the thread, the cached messages, and the messages still sending.
    func readStore(ownerUserID: UUID) async {
        readGeneration += 1
        let generation = readGeneration
        let cachedSummaries = await service.cachedThreadSummaries(ownerUserID: ownerUserID)
        // The thread never goes back to nil, so a late read may still set it.
        threadID = chatThreadID(in: cachedSummaries) ?? threadID
        let cachedRounds = question == nil ? nil
            : await service.cachedRounds(ownerUserID: ownerUserID, questionID: subject.id)
        var cachedTimeline: GameChatTimeline?
        if case let .game(game) = subject {
            cachedTimeline = await service.cachedGameTimeline(ownerUserID: ownerUserID, subject: game)
        }
        let saved = await service.cachedMessages(ownerUserID: ownerUserID, subjectID: subject.id)
        let pending = await service.pendingMessages(ownerUserID: ownerUserID, coupleID: coupleID, subjectID: subject.id)
        let deletions = await service.pendingDeletions(ownerUserID: ownerUserID, subjectID: subject.id)
        let isCreatingThread = await service.hasPendingThreadCreation(
            ownerUserID: ownerUserID, coupleID: coupleID, subjectID: subject.id
        )
        guard generation == readGeneration else { return }
        if let cachedRounds, cachedRounds.isForCouple(coupleID) {
            let nextRounds = cachedRounds.rounds()
            if loadedRounds != nextRounds { loadedRounds = nextRounds }
            if let roundThreadID = cachedRounds.threadID, threadID != roundThreadID { threadID = roundThreadID }
            if savedAnswerReactions != cachedRounds.reactions { savedAnswerReactions = cachedRounds.reactions }
        }
        if hasQueuedThreadCreation != isCreatingThread { hasQueuedThreadCreation = isCreatingThread }
        if pendingDeletions != deletions { pendingDeletions = deletions }
        // Before this couple's thread is known, a former couple's messages would match it.
        let formerThreads = Set(cachedSummaries.lazy.filter { $0.coupleID != self.coupleID }.map(\.threadID))
        let cached = saved.filter { message in
            message.belongs(to: coupleID, threadID: threadID)
                && !(message.threadID.map(formerThreads.contains) ?? false)
        }
        let nextMessages = ThreadChatMessage.visibleOrdered(remote: cached, optimistic: pending)
        if messages != nextMessages { messages = nextMessages }
        dropTargetsOfDeletedMessages()
        dropSavedPendingReactions(ownerUserID: ownerUserID)
        // Removed messages are left out of the cache, so a count of what is shown cannot tell
        // whether older ones exist. A short chat costs one extra read at the top, which ends it.
        let nextHasOlder = !hasReachedChatStart && cached.contains { $0.delivery == .sent }
        if hasOlderMessages != nextHasOlder { hasOlderMessages = nextHasOlder }
        if let cachedTimeline { applyGameTimeline(cachedTimeline) }
        hasReadStore = true
        raiseNoticeForNewFailures()
        let newestPartner = messages.last { $0.senderUserID != ownerUserID }
        if newestPartner?.id != newestPartnerMessage?.id {
            presence.partnerMessageArrived()
            // Opening the chat also brings in messages, and those are not new to announce.
            if let newestPartner, isScreenActive, !isLoading,
               newestPartner.createdAt > newestPartnerMessage?.createdAt ?? .distantPast {
                arrivedMessage = newestPartner
            }
            newestPartnerMessage = newestPartner
        }
        await markVisibleContentAsSeen()
        markReadOnServerIfActive()
        markAnswerSeenOnServerIfActive()
    }

    /// Loading a page does not mean its rows were on screen. The view reports visibility.
    func setNewestMessageVisible(_ isVisible: Bool) {
        visibleNewestMessageID = isVisible ? newestDeliveredMessage?.id : nil
        markReadOnServerIfActive()
        Task { await markVisibleContentAsSeen() }
    }

    func setPartnerAnswerVisible(_ answerID: UUID, isVisible: Bool) {
        if isVisible { visiblePartnerAnswerIDs.insert(answerID) }
        else { visiblePartnerAnswerIDs.remove(answerID) }
        markAnswerSeenOnServerIfActive()
        Task { await markVisibleContentAsSeen() }
    }

    var newestDeliveredMessage: ThreadChatMessage? {
        messages.last { $0.delivery == .sent && $0.threadID != nil }
    }

    private var visiblePartnerRounds: [DailyChallengeQuestion] {
        rounds.filter { round in
            round.hasRevealedPartnerAnswer
                && round.partnerAnswer.map { visiblePartnerAnswerIDs.contains($0.id) } == true
        }
    }

    private func markVisibleContentAsSeen() async {
        guard isScreenActive, let ownerUserID = participants.currentUserID else { return }
        let visibleRounds = visiblePartnerRounds
        guard !visibleRounds.isEmpty || visibleNewestMessageID != nil else { return }
        for round in visibleRounds {
            await service.markPartnerAnswerSeen(ownerUserID: ownerUserID, instanceID: round.id)
        }
        let newest = newestDeliveredMessage
        let seenMessage = newest.flatMap { $0.id == visibleNewestMessageID ? $0 : nil }
        if let seenMessage, let threadID = seenMessage.threadID {
            await service.markThreadRead(
                ownerUserID: ownerUserID, threadID: threadID,
                through: ThreadChatMessageCursor(createdAt: seenMessage.createdAt, messageID: seenMessage.id)
            )
        }
        let shownMessageIDs = seenMessage == nil ? Set<UUID>() : Set(messages.map(\.id))
        let shownInstanceIDs = Set(visibleRounds.map(\.id))
        if question != nil {
            await DeliveredNotifications.clearQuestion(instanceIDs: shownInstanceIDs, shownMessageIDs: shownMessageIDs)
        } else {
            await DeliveredNotifications.clearMessages(shownMessageIDs)
        }
    }

    /// The thread of this couple's chat about the subject, if the summaries list it.
    private func chatThreadID(in summaries: [ThreadChatSummary]) -> UUID? {
        summaries.first { $0.subject == subject && $0.coupleID == coupleID }?.threadID
    }

    private func raiseNoticeForNewFailures() {
        let failed = Set(messages.filter { $0.delivery == .failed }.compactMap(\.clientOperationID))
        hasFailedDelivery = !failed.isEmpty
        if let seen = seenFailedOperationIDs, !failed.isSubset(of: seen) {
            notice = .deliveryFailed
        }
        seenFailedOperationIDs = (seenFailedOperationIDs ?? []).union(failed)
    }

    func syncInBackground() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await syncAfterLocalChange?()
            // The send confirmation lands in the cache. A full reload here could
            // overwrite a newer live result with an older server read.
            guard let ownerUserID = participants.currentUserID else { return }
            await readStore(ownerUserID: ownerUserID)
        }
    }
}

private extension ThreadChatViewModel {
    func applyGameTimeline(_ cachedTimeline: GameChatTimeline) {
        threadID = cachedTimeline.threadID ?? threadID
        gameReferences = cachedTimeline.results.filter { gameResultLoadStates[$0.id] != .removed }
        hasOlderMessages = cachedTimeline.hasMore
        hasReachedChatStart = !cachedTimeline.hasMore
        let validIDs = Set(gameReferences.map(\.id))
        gameResults = gameResults.filter { validIDs.contains($0.key) }
        expandedGameResultIDs.formIntersection(validIDs)
        expandedGameRunIDs.formIntersection(validIDs)
        if case let .gameResult(result)? = replyTarget, !validIDs.contains(result.id) { replyTarget = nil }
    }
}

// MARK: - Sending, typing, and reading

extension ThreadChatViewModel {
    /// Queues a message. `failedOperationID` is the operation of a failed message the
    /// person tapped to send again. The new message replaces it and keeps its reply.
    func send(
        _ text: String,
        attachments: [ThreadChatAttachment] = [],
        replacingFailed failedOperationID: UUID? = nil,
        replyTo retriedReply: ThreadChatItemID? = nil
    ) async -> Bool {
        guard let ownerUserID = participants.currentUserID, isChatAvailable else {
            notice = .unavailable
            return false
        }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty || !attachments.isEmpty else { return false }
        // The server counts code points, so one emoji made of several counts as several.
        guard body.unicodeScalars.count <= Self.maximumMessageLength else {
            notice = .messageTooLong
            return false
        }
        // A second tap while the first message is still being saved would send it twice.
        guard !isQueueing else { return false }
        isQueueing = true
        defer { isQueueing = false }

        let reply = failedOperationID == nil ? replyTarget?.id : retriedReply
        let attachmentsPayload = attachmentsPayload(for: attachments)
        do {
            try await queue(ownerUserID: ownerUserID, replacingFailed: failedOperationID) { createThread in
                _ = try await service.queueMessage(
                    ownerUserID: ownerUserID,
                    coupleID: coupleID,
                    subject: subject,
                    threadID: threadID,
                    body: body,
                    attachments: attachmentsPayload,
                    createThread: createThread,
                    replyTo: reply,
                    operation: operationProvider.makeOperation()
                )
            }
            if failedOperationID == nil { replyTarget = nil }
            return true
        } catch {
            notice = attachments.isEmpty ? .sendFailed : .attachmentsFailed
            return false
        }
    }

    /// The queued form of prepared attachments. Every attachment is reserved under one new
    /// message id, with fixed upload operations so a retry reuses them.
    func attachmentsPayload(for attachments: [ThreadChatAttachment]) -> ThreadChatAttachmentsPayload? {
        guard !attachments.isEmpty else { return nil }
        return ThreadChatAttachmentsPayload(
            messageID: UUID(),
            items: attachments.compactMap { attachment in
                attachment.local.map { local in
                    ThreadChatAttachmentsPayload.Item(
                        kind: attachment.kind,
                        local: local,
                        width: attachment.width ?? 0,
                        height: attachment.height ?? 0,
                        durationMs: attachment.durationMs,
                        reserveOperation: operationProvider.makeOperation(),
                        finalizeOperation: operationProvider.makeOperation(),
                        accessibilityText: attachment.accessibilityText
                    )
                }
            }
        )
    }

    /// Saves one message to the send queue, then shows it and starts sending.
    func queue(
        ownerUserID: UUID,
        replacingFailed failedOperationID: UUID?,
        _ enqueue: (_ createThread: Bool) async throws -> Void
    ) async throws {
        let createThread = threadID == nil && !hasQueuedThreadCreation
        try await enqueue(createThread)
        if createThread { hasQueuedThreadCreation = true }
        // Remove the failed copy only after the retry is saved, so a failed save loses nothing.
        if let failedOperationID {
            await service.discardFailedMessage(ownerUserID: ownerUserID, clientOperationID: failedOperationID)
        }
        PaeoniaHaptics.selection()
        // Never block optimistic message display or composer reset on a stalled typing HTTP write.
        Task { await presence.stopTyping() }
        await readStore(ownerUserID: ownerUserID)
        syncInBackground()
    }

    /// The chat came on screen or left it, or the app moved to or from the front.
    func setScreenActive(_ isActive: Bool) {
        isScreenActive = isActive
        // The server refuses a question's chat until both have answered, so it waits until it opens.
        presence.setOnScreen(isActive && isChatAvailable)
        if isActive {
            // The person is in "Just us", where they write what they like.
            if subject == .couple { Task { await CallDeclineReplyNotice.clear() } }
            Task { await markVisibleContentAsSeen() }
            markReadOnServerIfActive()
            markAnswerSeenOnServerIfActive()
        } else {
            Task { await presence.stopTyping() }
        }
    }

    func draftChanged(_ text: String) {
        // Changing a sent message is not writing a new one, so the partner sees no dots.
        guard editTarget == nil else { return }
        presence.draftChanged(text)
    }

    /// Read receipts count only what the person could see: the newest message the
    /// server has, while the chat is on screen.
    private func markReadOnServerIfActive() {
        guard isScreenActive,
              let newest = newestDeliveredMessage,
              newest.id == visibleNewestMessageID,
              let threadID = newest.threadID
        else { return }
        presence.markRead(threadID: threadID, messageID: newest.id)
    }

    /// Like the chat's read receipts, the partner's answer counts as seen only while
    /// the page is on screen. The server keeps the first time, so once a visit is
    /// enough. A failed send tries again on the next read of the chat or return to the
    /// page. Questions from today are also sent from the Questions tab.
    private func markAnswerSeenOnServerIfActive() {
        guard isScreenActive else { return }
        for round in visiblePartnerRounds where round.partnerAnswerSeenAt == nil {
            guard answerSeenUploads[round.id] == nil else { continue }
            answerSeenUploads[round.id] = .sending
            let instanceID = round.id
            Task {
                let sent = await service.markPartnerAnswerSeenOnServer(instanceID: instanceID)
                answerSeenUploads[instanceID] = sent ? .sent : nil
            }
        }
    }
}
