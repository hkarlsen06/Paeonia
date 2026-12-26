import Foundation

/// Questions, answers, chat messages and Story Chain stories.
nonisolated extension SearchLibrary {
    /// How much the question counts when somebody looks for an answer or a message under it.
    private static let questionWeight: Float = 0.45
    private static let otherLanguageWeight: Float = 0.9

    static func questionsAndAnswers(_ content: SearchLocalContent) -> [Item] {
        content.questions.filter { $0.isShared || $0.topicKey != nil }.flatMap { question -> [Item] in
            let label = question.topicKey.flatMap { content.topicTitles[$0] }
            let topic = question.isShared ? nil : question.topicKey
            return [topic == nil ? Self.question(question, label: label, in: content) : nil].compactMap(\.self)
                + question.liveRounds.flatMap { round in
                    question.answers.filter { $0.instanceID == round.instanceID }.compactMap { answer in
                        Self.answer(answer, in: round, label: label, topic: topic, content: content)
                    }
                }
        }
    }

    private static func question(_ question: SearchQuestion, label: String?, in content: SearchLocalContent) -> Item? {
        guard let newest = question.liveRounds.last else { return nil }
        // Any wording the couple saw finds the question, also one an edit later changed.
        let prompts = question.liveRounds.reversed().map { $0.prompt(for: content.locale) }
        var fields = Set(prompts).map { SearchEntry.Field($0) }
        fields += wordings(of: newest, weight: otherLanguageWeight)
        fields += [label].compactMap(\.self).map { SearchEntry.Field($0, weight: 0.5) }
        let day = MemoryTimeline.parseLocalDate(newest.localDate)
        let entry = SearchEntry(
            fields: fields, traits: [.question], date: MemoryTimeline.pickerDate(forLocalDate: newest.localDate)
        )
        return Item(entry: entry) { words in
            SearchResult(
                kind: .question,
                key: question.questionID,
                title: prompts.first { SearchText.has(words, in: $0) } ?? prompts.first,
                label: label,
                date: day,
                dateIsCalendarDay: day != nil,
                destination: .question(question.questionID),
                words: words
            )
        }
    }

    /// `topic` is where the answer opens while its question has no page.
    private static func answer(
        _ answer: DailyAnswerDetailRow, in round: DailyQuestionRow, label: String?, topic: String?,
        content: SearchLocalContent
    ) -> Item? {
        guard round.hasOpened(answer, seen: content.seenAnswers), answer.unreadable != true else { return nil }
        let body = answer.textBody?.trimmedNonEmpty
        let described = answer.mediaAccessibilityText?.trimmedNonEmpty
        let (options, picked) = choices(answer, in: round, people: content.people)
        let isVoice = round.answerKinds.contains(.voice)
        let hasMedia = !answer.mediaAssetIDs.isEmpty
        let photos = SearchPhotos(
            isVoice ? [] : answer.mediaAssetIDs.map {
                ($0, .init(.daily, parentID: answer.answerID, authorID: answer.answerUserID))
            },
            in: content
        )
        let option = content.locale.prefersNorwegianTopicCopy ? options.last : options.first
        guard let shown = body ?? described ?? option ?? picked.first
            ?? (hasMedia ? String(localized: isVoice ? .dailyChallengeKindVoice : .dailyChallengeKindPhoto) : nil)
        else { return nil }

        var traits: Set<SearchHints.Trait> = [.answer]
        if hasMedia { traits.insert(isVoice ? .voice : .photo) }
        let entry = SearchEntry(
            fields: ([body, described].compactMap(\.self) + options + picked).map { SearchEntry.Field($0) }
                + wordings(of: round, weight: questionWeight) + photos.fields,
            traits: traits, author: answer.isOwnAnswer ? .me : .partner, date: answer.answeredAt
        )
        return Item(entry: entry, photos: photos.all) { words in
            let photo = photos.match(for: words)
            return SearchResult(
                kind: .answer,
                key: answer.answerID,
                title: SearchText.snippet(of: shown, words: words),
                detail: round.prompt(for: content.locale),
                label: label,
                authorUserID: answer.answerUserID,
                date: answer.answeredAt,
                media: photo.map { .photo($0.assetID) },
                mediaContext: photo?.context ?? .init(.daily),
                destination: topic.map(SearchDestination.topic)
                    ?? .answer(question: round.questionID, answer: answer.answerID),
                words: words
            )
        }
    }

    /// The option somebody chose, in both languages, and the names of the partner they picked.
    private static func choices(
        _ answer: DailyAnswerDetailRow, in round: DailyQuestionRow, people: SearchNames
    ) -> (options: [String], people: [String]) {
        let options = answer.selectedOption.map { option in
            option == .first ? [round.optionAEN, round.optionANB] : [round.optionBEN, round.optionBNB]
        }
        let picked = answer.selectedUserID.map { $0 == people.ownerUserID ? people.own : people.partner }
        return (options?.compactMap(\.self) ?? [], picked ?? [])
    }

    /// A question in both languages, since one partner may have read it in the other.
    private static func wordings(of round: DailyQuestionRow, weight: Float) -> [SearchEntry.Field] {
        [round.promptEN, round.promptNB].map { SearchEntry.Field($0, weight: weight) }
    }

    // MARK: - Messages

    static func messages(_ content: SearchLocalContent) -> [Item] {
        let targets = SearchChatTargets(content)
        return content.chats.enumerated().flatMap { number, chat -> [Item] in
            guard let target = targets.target(of: chat.summary) else { return [] }
            let context = [target.contextTitle].compactMap(\.self).map { SearchEntry.Field($0, weight: 0.4) }
            return chat.messages.compactMap { message in
                if chat.summary.lastMessageUnreadable == true, chat.summary.lastMessageID == message.id { return nil }
                guard message.isFoundBySearch else { return nil }
                if let since = target.unopenedSince, message.createdAt >= since,
                   message.senderUserID != content.people.ownerUserID { return nil }
                return Self.message(message, in: number, target: target, context: context, content: content)
            }
        }
    }

    private static func message(
        _ message: ThreadChatMessage, in conversation: Int, target: SearchChatTargets.Target,
        context: [SearchEntry.Field], content: SearchLocalContent
    ) -> Item {
        let attachments = message.attachments ?? []
        let texts = ([message.body, message.voice?.transcript] + attachments.map(\.accessibilityText))
            .compactMap { $0?.trimmedNonEmpty }
        var traits: Set<SearchHints.Trait> = [.message]
        if message.voice != nil { traits.insert(.voice) }
        for attachment in attachments { traits.insert(attachment.kind == .video ? .video : .photo) }
        let photos = SearchPhotos(
            attachments.filter { $0.kind == .photo }.compactMap { photo in
                photo.mediaAssetID.flatMap { id in photo.mediaContext.map { (id, $0) } }
            },
            in: content
        )
        let entry = SearchEntry(
            fields: texts.map { SearchEntry.Field($0) } + context + photos.fields, traits: traits,
            author: content.people.author(message.senderUserID), date: message.createdAt, conversation: conversation
        )
        // A GIF's file is not a photo a small tile can show.
        let pictures = attachments.filter { $0.kind != .gif && $0.mediaAssetID != nil && $0.mediaContext != nil }
        return Item(entry: entry, photos: photos.all) { words in
            let shown = (texts + photos.texts).first { SearchText.has(words, in: $0) } ?? texts.first
                ?? String(localized: attachments.first?.previewLabel ?? .dailyChatVoicePreview)
            let match = photos.match(for: words)?.assetID
            let picture = pictures.first { $0.mediaAssetID == match } ?? pictures.first
            return SearchResult(
                kind: .message,
                key: message.id,
                title: SearchText.snippet(of: shown, words: words),
                detail: target.contextTitle,
                label: target.label,
                authorUserID: message.senderUserID,
                date: message.createdAt,
                media: picture.flatMap { picture in
                    picture.mediaAssetID.map {
                        picture.kind == .video ? .video($0, durationMs: picture.durationMs) : .photo($0)
                    }
                },
                mediaContext: picture?.mediaContext ?? .init(.chat),
                destination: .message(target.subject, message.id),
                words: words
            )
        }
    }

    // MARK: - Story Chain

    static func storyChain(_ content: SearchLocalContent) -> [Item] {
        content.storyChain.map { story in
            let title = story.title?.trimmedNonEmpty
            let lines = story.parts.compactMap(\.trimmedNonEmpty)
            let entry = SearchEntry(
                fields: ([title].compactMap(\.self) + lines).map { SearchEntry.Field($0) },
                traits: [.storyChain, .story], date: story.finishedAt
            )
            return Item(entry: entry) { words in
                let shown = lines.first { SearchText.has(words, in: $0) } ?? lines.first
                let snippet = shown.map { SearchText.snippet(of: $0, words: words) }
                return SearchResult(
                    kind: .storyChain,
                    key: story.id,
                    title: title ?? snippet,
                    detail: title == nil ? nil : snippet,
                    date: story.finishedAt,
                    destination: .storyChain(story.id),
                    words: words
                )
            }
        }
    }
}

private nonisolated extension ThreadChatMessage {
    /// Something somebody wrote, said or sent that is on the server and still shown.
    var isFoundBySearch: Bool {
        delivery == .sent && !isDeleted && !isServerRow && viewOnce == nil && unreadable != true
            && (!body.isEmpty || voice != nil || attachments?.isEmpty == false)
    }
}

/// Which chats can open from Search, and what their rows say the chat is about.
private nonisolated struct SearchChatTargets {
    struct Target {
        let subject: ThreadChatSubject
        /// The question's wording, the memory's title or the story's caption.
        var contextTitle: String?
        var label: String?
        /// `SearchQuestion.unopenedSince`.
        var unopenedSince: Date?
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

    /// Nil when the chat's page would not open.
    func target(of summary: ThreadChatSummary) -> Target? {
        switch summary.subject {
        case let .question(id):
            guard let question = questions[id], question.isShared else { return nil }
            return Target(
                subject: summary.subject,
                contextTitle: question.liveRounds.last?.prompt(for: content.locale),
                label: (question.topicKey ?? summary.topicKey).flatMap { content.topicTitles[$0] },
                unopenedSince: question.unopenedSince(seen: content.seenAnswers)
            )
        case let .memory(id):
            return memories[id].map { Target(subject: summary.subject, contextTitle: $0.title) }
        case let .story(id):
            return stories[id].map { Target(subject: summary.subject, contextTitle: $0.caption) }
        case .couple:
            return Target(subject: summary.subject, label: String(localized: .chatsCoupleChatTitle))
        case let .game(game):
            return Target(subject: summary.subject, label: String(localized: game.kind.name))
        }
    }
}
