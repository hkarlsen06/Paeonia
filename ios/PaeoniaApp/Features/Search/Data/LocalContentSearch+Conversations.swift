import Foundation

/// Questions, answers, chat messages and Story Chain stories, searched on the phone.
nonisolated extension LocalContentSearch {
    static func questionResults(_ query: SearchQuery, in content: SearchLocalContent) -> [SearchResult] {
        let matches = content.questions.compactMap { question -> SearchResult? in
            guard question.isShared, let newest = question.liveRounds.last else { return nil }
            // Any wording the couple saw finds the question, also one an edit later changed.
            let prompts = question.liveRounds.reversed().map { $0.prompt(for: content.locale) }
            guard let prompt = prompts.first(where: { SearchText.containsEveryWord(query.words, in: $0) })
            else { return nil }
            let day = MemoryTimeline.parseLocalDate(newest.localDate)
            return SearchResult(
                kind: .question,
                key: question.questionID,
                title: prompt,
                label: question.topicKey.flatMap { content.topicTitles[$0] },
                date: day,
                dateIsCalendarDay: day != nil,
                destination: .question(question.questionID)
            )
        }
        return newest(matches)
    }

    static func answerResults(_ query: SearchQuery, in content: SearchLocalContent) -> [SearchResult] {
        var matches: [SearchResult] = []
        for question in content.questions where question.isShared {
            let label = question.topicKey.flatMap { content.topicTitles[$0] }
            for round in question.liveRounds {
                for answer in question.answers where answer.instanceID == round.instanceID {
                    // A partner's answer only in a round this person answered too.
                    guard answer.canViewAnswer, answer.isOwnAnswer || round.ownAnswerID != nil,
                          let body = answer.textBody?.trimmedNonEmpty,
                          SearchText.containsEveryWord(query.words, in: body)
                    else { continue }
                    matches.append(SearchResult(
                        kind: .answer,
                        key: answer.answerID,
                        title: SearchText.snippet(of: body, words: query.words),
                        detail: round.prompt(for: content.locale),
                        label: label,
                        authorUserID: answer.answerUserID,
                        date: answer.answeredAt,
                        destination: .question(question.questionID)
                    ))
                }
            }
        }
        return newest(matches)
    }

    static func messageResults(_ query: SearchQuery, in content: SearchLocalContent) -> [SearchResult] {
        let targets = MessageTargets(content)
        var matches: [SearchResult] = []
        for chat in content.chats {
            guard let target = targets.target(of: chat.summary) else { continue }
            for message in chat.messages where isSearchable(message) {
                if chat.summary.lastMessageUnreadable == true, chat.summary.lastMessageID == message.id { continue }
                guard SearchText.containsEveryWord(query.words, in: message.body) else { continue }
                matches.append(SearchResult(
                    kind: .message,
                    key: message.id,
                    title: SearchText.snippet(of: message.body, words: query.words),
                    detail: target.contextTitle,
                    label: target.label,
                    authorUserID: message.senderUserID,
                    date: message.createdAt,
                    destination: target.destination
                ))
            }
        }
        return newest(matches)
    }

    static func storyChainResults(_ query: SearchQuery, stories: [SearchStoryChainStory]) -> [SearchResult] {
        let matches = stories.compactMap { story -> SearchResult? in
            let parts = ([story.title] + story.parts.map(Optional.some)).compactMap { $0?.trimmedNonEmpty }
            guard SearchText.containsEveryWord(query.words, in: parts.joined(separator: "\n")) else { return nil }
            let lines = story.parts.compactMap(\.trimmedNonEmpty)
            let shown = lines.first { text in query.words.contains { SearchText.containsEveryWord([$0], in: text) } }
                ?? lines.first
            let snippet = shown.map { SearchText.snippet(of: $0, words: query.words) }
            let title = story.title?.trimmedNonEmpty
            return SearchResult(
                kind: .storyChain,
                key: story.id,
                title: title ?? snippet,
                detail: title == nil ? nil : snippet,
                date: story.finishedAt,
                destination: .storyChain(story.id)
            )
        }
        return newest(matches)
    }

    /// A message someone wrote that is on the server and still shown.
    private static func isSearchable(_ message: ThreadChatMessage) -> Bool {
        message.delivery == .sent && !message.isDeleted && !message.isCallOrTalk && message.viewOnce == nil
            && message.unreadable != true && !message.body.isEmpty
    }
}

/// Where a chat's messages open from Search, and what their rows say the chat is about.
private nonisolated struct MessageTargets {
    struct Target {
        let destination: SearchDestination
        /// The question's wording, the memory's title or the story's caption.
        let contextTitle: String?
        let label: String?
    }

    private let content: SearchLocalContent
    private let questions: [UUID: SearchQuestion]
    private let memories: [UUID: MemorySnapshot]
    private let stories: [UUID: Story]

    init(_ content: SearchLocalContent) {
        self.content = content
        questions = Dictionary(content.questions.map { ($0.questionID, $0) }, uniquingKeysWith: { first, _ in first })
        memories = Dictionary(
            content.memories.map { ($0.snapshot.memoryID, $0.snapshot) }, uniquingKeysWith: { first, _ in first }
        )
        stories = Dictionary(content.stories.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// Nil when the app has no page to open for the chat, or the page would not open.
    func target(of summary: ThreadChatSummary) -> Target? {
        switch summary.subject {
        case let .question(id):
            guard let question = questions[id], question.isShared else { return nil }
            return Target(
                destination: .question(id),
                contextTitle: question.liveRounds.last?.prompt(for: content.locale),
                label: (question.topicKey ?? summary.topicKey).flatMap { content.topicTitles[$0] }
            )
        case let .memory(id):
            guard let memory = memories[id] else { return nil }
            return Target(destination: .memoryComments(id), contextTitle: memory.title, label: nil)
        case let .story(id):
            guard let story = stories[id] else { return nil }
            return Target(destination: .storyReplies(id), contextTitle: story.caption, label: nil)
        case .couple, .game:
            return nil
        }
    }
}
