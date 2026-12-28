import AppIntents
import Foundation

nonisolated enum SiriChats {
    struct Snapshot: Sendable {
        var conversations: [ChatConversationEntity] = []
        var messages: [ChatMessageEntity] = []
    }

    static func people(_ couple: SiriCouple) -> [ChatPersonEntity] {
        var people = [
            ChatPersonEntity(
                id: couple.ownerUserID, name: String(localized: .chatsCoupleChatYou), isMe: true)
        ]
        if let id = couple.partnerUserID {
            people.append(ChatPersonEntity(id: id, name: couple.partnerName, isMe: false))
        }
        return people
    }

    static func snapshot() async -> Snapshot {
        await SiriContent.forEntityQuery(otherwise: Snapshot()) { await snapshot(for: $0) }
    }

    @concurrent
    static func snapshot(
        for couple: SiriCouple,
        preloadedMemories: [MemoryRecord]? = nil,
        service: (any ThreadChatServicing)? = nil
    ) async -> Snapshot {
        let service = service ?? ThreadChatServiceFactory.makeDefault()
        let summaries = await service.cachedThreadSummaries(ownerUserID: couple.ownerUserID)
            .filter { $0.coupleID == couple.coupleID && canExpose($0) }
        let marks = await service.chatReadMarks(ownerUserID: couple.ownerUserID)
        let memories: [MemoryRecord]
        if let preloadedMemories {
            memories = preloadedMemories
        } else {
            memories = await SiriContent.memories(for: couple)
        }
        let stories = await FileStoriesCache.shared.snapshot(ownerUserID: couple.ownerUserID).stories
        let people = people(couple)
        let summariesBySubject = Dictionary(summaries.map { ($0.subject, $0) }, uniquingKeysWith: { first, _ in first })
        let memoriesByID = Dictionary(
            memories.map { ($0.snapshot.memoryID, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let storiesByID = Dictionary(stories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = Snapshot()
        var subjects = summaries.map(\.subject)
        if !subjects.contains(.couple) { subjects.append(.couple) }
        // Load daily-challenge and topics caches once per pass instead of re-reading from disk on every question chat.
        let hasQuestionSubjects = subjects.contains { if case .question = $0 { return true }; return false }
        let dailyQuestionsByID: [UUID: DailyChallengeQuestion]
        let topicPromptsByID: [UUID: String]
        if hasQuestionSubjects {
            let loadedDaily = FileDailyChallengeSnapshotCache().load(ownerUserID: couple.ownerUserID)?
                .loadResult(currentUserID: couple.ownerUserID).snapshot.questions ?? []
            dailyQuestionsByID = Dictionary(
                loadedDaily.filter { $0.coupleID == couple.coupleID }.map { ($0.questionID, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let topicsDoc = await FileTopicsCache.shared.document(ownerUserID: couple.ownerUserID)
            let prefersNorwegian = Locale.current.prefersNorwegianTopicCopy
            topicPromptsByID = Dictionary(
                topicsDoc.details.values.flatMap(\.questions).map {
                    ($0.questionID, prefersNorwegian ? $0.promptNB : $0.promptEN)
                },
                uniquingKeysWith: { first, _ in first }
            )
        } else {
            dailyQuestionsByID = [:]
            topicPromptsByID = [:]
        }
        for subject in subjects {
            let summary = summariesBySubject[subject]
            guard
                let title = await title(
                    for: subject, couple: couple, service: service,
                    memoriesByID: memoriesByID, storiesByID: storiesByID,
                    dailyQuestionsByID: dailyQuestionsByID, topicPromptsByID: topicPromptsByID)
            else { continue }
            let readThrough = summary.flatMap { $0.latestReadCursor(onThisPhone: marks[$0.threadID]) }
            let conversation = ChatConversationEntity(
                id: subject.id, subject: subject, threadID: summary?.threadID,
                recipients: people, displayName: title,
                previewText: AttributedString(summary?.lastMessagePreview ?? ""),
                conversationName: title,
                isRead:
                    !(summary?.isUnread(
                        by: couple.ownerUserID,
                        readThrough: readThrough) ?? false),
                dateLastActive: summary?.lastMessageAt
            )
            result.conversations.append(conversation)
            result.messages += await messages(
                in: conversation, couple: couple, service: service, summary: summary,
                readThrough: readThrough)
        }
        return result
    }

    static func canExpose(_ summary: ThreadChatSummary) -> Bool {
        // A locally confirmed first message may not have its topic privacy yet.
        if summary.subject.kind == .question { return summary.isPrivateTopic == false }
        return summary.isPrivateTopic != true
    }

    private static func messages(
        in conversation: ChatConversationEntity, couple: SiriCouple,
        service: any ThreadChatServicing, summary: ThreadChatSummary?, readThrough: ThreadChatMessageCursor?
    ) async -> [ChatMessageEntity] {
        var entities: [ChatMessageEntity] = []
        let cached = await service.cachedMessages(
            ownerUserID: couple.ownerUserID, subjectID: conversation.subject.id)
        var remote = cached
        if let summary, let latest = latestMessage(in: summary), !cached.contains(where: { $0.id == latest.id }) {
            remote.append(latest)
        }
        let pending = await service.pendingMessages(
            ownerUserID: couple.ownerUserID, coupleID: couple.coupleID, subjectID: conversation.subject.id)
        let linked = ThreadChatMessage.claimingPending(remote: remote, cached: cached, pending: pending)
        for message in ThreadChatMessage.visibleOrdered(remote: linked, optimistic: pending)
        where !message.isDeleted && message.belongs(to: couple.coupleID, threadID: conversation.threadID) {
            guard let author = conversation.recipients.first(where: { $0.id == message.senderUserID }) else { continue }
            let cursor = ThreadChatMessageCursor(createdAt: message.createdAt, messageID: message.id)
            let read =
                message.senderUserID == couple.ownerUserID
                || readThrough.map { $0 >= cursor } == true
            // A voice message's text is its transcript, which the chat shows under it.
            let text = message.body.trimmedNonEmpty ?? message.voice?.transcript?.trimmedNonEmpty ?? ""
            entities.append(
                ChatMessageEntity(
                    id: message.id, author: author, isRead: read,
                    conversation: conversation, date: message.createdAt,
                    body: AttributedString(text)))
        }
        return entities
    }

    /// A chat summary already holds its newest message, even before that chat has been opened.
    private static func latestMessage(in summary: ThreadChatSummary) -> ThreadChatMessage? {
        guard let id = summary.lastMessageID, let date = summary.lastMessageAt,
            let sender = summary.lastMessageSenderUserID
        else { return nil }
        return ThreadChatMessage(
            id: id, threadID: summary.threadID, subjectID: summary.subject.id,
            senderUserID: sender, body: summary.lastMessageBody ?? "", createdAt: date,
            clientOperationID: nil, delivery: .sent)
    }

    private static func title(
        for subject: ThreadChatSubject, couple: SiriCouple,
        service: any ThreadChatServicing,
        memoriesByID: [UUID: MemoryRecord],
        storiesByID: [UUID: Story],
        dailyQuestionsByID: [UUID: DailyChallengeQuestion],
        topicPromptsByID: [UUID: String]
    ) async -> String? {
        switch subject {
        case .couple: return String(localized: .chatsCoupleChatTitle)
        case .memory(let id):
            guard let memory = memoriesByID[id] else { return nil }
            return memory.snapshot.title ?? String(localized: .siriMessagesConversation)
        case .story(let id):
            guard let story = storiesByID[id] else { return nil }
            return story.caption ?? String(localized: .siriMessagesConversation)
        case .question:
            return await questionTitle(
                subject.id, couple: couple, service: service,
                dailyQuestionsByID: dailyQuestionsByID, topicPromptsByID: topicPromptsByID)
        case .game(let game): return String(localized: game.kind.name)
        }
    }

    private static func questionTitle(
        _ id: UUID,
        couple: SiriCouple,
        service: any ThreadChatServicing,
        dailyQuestionsByID: [UUID: DailyChallengeQuestion],
        topicPromptsByID: [UUID: String]
    ) async -> String {
        let rounds = await service.cachedRounds(ownerUserID: couple.ownerUserID, questionID: id)
        if let question = rounds?.rounds().last(where: { $0.coupleID == couple.coupleID }) ?? dailyQuestionsByID[id] {
            return question.prompt
        }
        if let prompt = topicPromptsByID[id] {
            return prompt
        }
        return String(localized: .siriMessagesConversation)
    }

    static func resolve(_ entity: ChatMessageEntity, couple: SiriCouple) async throws
        -> ThreadChatMessage
    {
        let snapshot = await snapshot(for: couple)
        guard let current = snapshot.messages.first(where: { $0.id == entity.id }) else {
            throw SiriFailure(.siriMessagesUnavailable)
        }
        let service = ThreadChatServiceFactory.makeDefault()
        let cached = await service.cachedMessages(
            ownerUserID: couple.ownerUserID,
            subjectID: current.conversation.subject.id)
        let pending = await service.pendingMessages(
            ownerUserID: couple.ownerUserID,
            coupleID: couple.coupleID, subjectID: current.conversation.subject.id)
        guard
            let message = ThreadChatMessage.visibleOrdered(remote: cached, optimistic: pending)
                .first(where: { $0.id == entity.id && !$0.isDeleted })
        else {
            guard !cached.contains(where: { $0.id == entity.id && $0.isDeleted }) else {
                throw SiriFailure(.siriMessagesUnavailable)
            }
            let summaries = await service.cachedThreadSummaries(ownerUserID: couple.ownerUserID)
            guard
                let summary = summaries.first(where: { $0.coupleID == couple.coupleID && $0.lastMessageID == entity.id }
                ),
                let latest = latestMessage(in: summary)
            else { throw SiriFailure(.siriMessagesUnavailable) }
            return latest
        }
        return message
    }
    static func write<Value>(_ action: () async throws -> Value) async throws -> Value {
        do { return try await action() } catch let failure as SiriFailure { throw failure } catch {
            throw SiriFailure(PaeoniaFailure(error) == .offline ? .siriMessagesOffline : .siriMessagesTryAgain)
        }
    }

}
