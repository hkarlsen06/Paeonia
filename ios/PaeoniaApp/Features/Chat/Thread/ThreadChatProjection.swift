import Foundation

nonisolated extension ThreadChatMessage {
    /// The replacement label belongs only in the bubble and its previews.
    var displayBody: String {
        unreadable == true ? String(localized: .chatsMessageUnavailableHere) : body
    }
}

/// Where a bubble sits in a run of messages from the same person, which decides its
/// corner shape and whether the avatar shows. Ported from Tidex's chat grouping.
nonisolated enum ThreadChatGroupPosition: Hashable {
    case standalone
    case leading
    case middle
    case trailing

    init(joinsPrevious: Bool, joinsNext: Bool) {
        self = switch (joinsPrevious, joinsNext) {
        case (false, false): .standalone
        case (false, true): .leading
        case (true, true): .middle
        case (true, false): .trailing
        }
    }
}

struct ThreadChatGroupContext: Hashable {
    let position: ThreadChatGroupPosition
    let isCurrentUser: Bool

    static func standalone(isCurrentUser: Bool) -> Self {
        Self(position: .standalone, isCurrentUser: isCurrentUser)
    }

    var joinsPrevious: Bool {
        position == .middle || position == .trailing
    }

    var joinsNext: Bool {
        position == .leading || position == .middle
    }

    var showsAvatar: Bool {
        !isCurrentUser && !joinsPrevious
    }

    /// The same run, continued by one more bubble after this one.
    func joiningNext() -> Self {
        let next: ThreadChatGroupPosition = switch position {
        case .standalone: .leading
        case .trailing: .middle
        case .leading, .middle: position
        }
        return Self(position: next, isCurrentUser: isCurrentUser)
    }
}

enum ThreadChatGrouping {
    /// Messages further apart than this start a new run.
    static let maximumGap: TimeInterval = 5 * 60

    static func context(
        for message: ThreadChatMessage,
        previous: ThreadChatMessage?,
        next: ThreadChatMessage?,
        currentUserID: UUID?
    ) -> ThreadChatGroupContext {
        let joinsPrevious = previous.map { shouldGroup($0, message) } ?? false
        let joinsNext = next.map { shouldGroup(message, $0) } ?? false
        let position = ThreadChatGroupPosition(joinsPrevious: joinsPrevious, joinsNext: joinsNext)
        return ThreadChatGroupContext(position: position, isCurrentUser: message.senderUserID == currentUserID)
    }

    /// Plain text from the same person close together joins one run. A reply or a
    /// voice message always stands on its own, like a photo does in Tidex.
    static func shouldGroup(_ lhs: ThreadChatMessage, _ rhs: ThreadChatMessage) -> Bool {
        guard lhs.senderUserID == rhs.senderUserID else { return false }
        guard !lhs.hasMedia, !rhs.hasMedia, lhs.replyTo == nil, rhs.replyTo == nil,
              !lhs.isDeleted, !rhs.isDeleted, !lhs.isServerRow, !rhs.isServerRow else {
            return false
        }
        let gap = rhs.createdAt.timeIntervalSince(lhs.createdAt)
        return gap >= 0 && gap <= maximumGap
    }
}

/// The quoted message or answer shown above a reply, and in the composer while writing one.
struct ThreadChatReplyPreview: Hashable {
    let target: ThreadChatItemID
    let senderName: String
    /// Whose message it is. Nil when `senderName` is a title, such as "Your answer".
    var author: LineAuthor?
    /// Nil when the quoted message or answer is no longer in the chat.
    let snippet: String?
    let isVoice: Bool
    /// The quoted message's attachments, shown as small thumbnails.
    var attachments: [ThreadChatAttachment] = []
    /// The sender took the quoted message back.
    var isDeleted = false
    /// Set when the quoted message is a call's row, which has no text.
    var call: CallQuote?

    var isAnswer: Bool { target.answerID != nil }

    /// A call's row as the person reading it sees it: "Declined call", "No answer" or "Missed
    /// call", with the row's icon and time. The caller's copy of a declined call has no `end`, so
    /// the quote reads "No answer" for them.
    struct CallQuote: Hashable {
        let title: String
        let symbol: String
        let time: Date
    }
}

/// The small line under your own messages. Like Tidex: Sending and Not sent show on
/// every message in that state, Read on the newest one the partner has read, and
/// Sent on your newest message.
nonisolated enum ThreadChatMessageStatus: Hashable {
    case sending
    case sent
    case read
    case failed
}

/// One row of the chat list, worked out once per change instead of in every cell.
struct ThreadChatRow {
    enum Kind {
        case question(String)
        /// An answer, with the kind of media this day's question takes, since a question
        /// that comes back can take another kind.
        case answer(DailyQuestionAnswerDetail, mediaKind: DailyChallengeAnswerKind)
        case pendingAnswer(DailySendingPreview)
        /// How two partner-choice picks line up, above the day's answers.
        case partnerChoiceMatch(PartnerChoiceMatch, celebrates: Bool)
        /// What a day is still waiting for, under its answers.
        case waiting(DailyChatRound.Waiting)
        case message(ThreadChatMessage)
        /// The card that opens a memory's or a story's chat.
        case subjectHeader(ThreadChatHeader)
        case gameResult(GameChatResultCard, part: GameChatResultCard.Part)
        /// Games finished one after another on one day, as one line that opens to list them.
        case gameResultRun(GameChatResultRun)
        /// A partner's note on the memory, under the card. Read-only.
        case note(ThreadChatNote)
        /// The partner's typing dots, after the newest message.
        case typing
    }

    let id: String
    let kind: Kind
    let isCurrentUser: Bool
    let createdAt: Date
    let groupContext: ThreadChatGroupContext
    let status: ThreadChatMessageStatus?
    let quotedPreview: ThreadChatReplyPreview?
    /// The emoji reactions on a message or an answer, shown on its bubble's corner.
    var reactions: [EmojiReaction] = []
    /// What Copy in the long-press menu copies. A voice message copies its transcript.
    var copyText = ""

    var message: ThreadChatMessage? {
        if case let .message(message) = kind { return message }
        return nil
    }

    var answer: DailyQuestionAnswerDetail? {
        if case let .answer(answer, _) = kind { return answer }
        return nil
    }

    var isAnswer: Bool { answer != nil }
}

/// The chat list worked out from the page's data: the list's sections and the row models
/// the cells draw from. Built in one pass and cached until the data changes, so scrolling
/// and unrelated redraws never redo it. Ported from Tidex's chat projection.
struct ThreadChatProjection {
    struct PendingAnswer: Equatable, Hashable {
        let instanceID: UUID
        let preview: DailySendingPreview
    }

    struct Input: Equatable {
        /// Every day the question came up, oldest first. Empty outside a question's chat.
        let rounds: [DailyChatRound]
        let messages: [ThreadChatMessage]
        let currentUserID: UUID?
        let partnerName: String
        let youName: String
        /// Both partners' names and photos, for the avatar beside a quoted message.
        var participants = DailyChallengeParticipants()
        var partnerIsTyping = false
        var partnerLastReadMessageID: UUID?
        /// The reactions on the messages and answers.
        var reactions: [ThreadChatItemID: [EmojiReaction]] = [:]
        /// What a memory's or a story's chat is about, shown before the first message.
        var header: ThreadChatHeader?
        var pendingAnswer: PendingAnswer?
        var gameResults: [GameChatResultCard] = []
        /// Runs of finished games the person opened, by the id of a game in the run.
        var expandedGameRunIDs: Set<UUID> = []
    }

    static let questionRowPrefix = "question-"
    static let answerRowPrefix = "answer-"
    static let pendingAnswerRowPrefix = "pending-answer-"
    static let matchRowPrefix = "match-"
    static let waitingRowPrefix = "waiting-"
    static let typingRowID = "typing-indicator"
    static let headerRowID = "subject-header"
    static let gameResultRowPrefix = "game-result-"
    static let gameRunRowPrefix = "game-run-"

    static func gameResultRowID(_ id: UUID) -> String { gameResultRowPrefix + id.uuidString }
    static func gameDetailsRowID(for heading: String) -> String { heading + "-details" }
    static func gameRunRowID(_ id: UUID) -> String { gameRunRowPrefix + id.uuidString }
    static let noteRowPrefix = "note-"
    /// A message its sender took back. The long-press menu has nothing to offer on it.
    static let deletedRowPrefix = "deleted-"
    /// A call's row or an ask to talk in "Just us", with no long-press menu.
    static let callRowPrefix = "call-"
    /// A photo or video sent to view once: no reply, edit or copy in its menu.
    static let viewOnceRowPrefix = "view-once-"
    /// A view-once message nobody has opened yet, which its sender can keep from the menu.
    static let unopenedViewOnceRowPrefix = "view-once-unopened-"

    /// The row that opens a day, which the page scrolls to.
    static func questionRowID(for instanceID: UUID) -> String {
        questionRowPrefix + instanceID.uuidString
    }

    /// The list's days, newest first, each with its rows newest first.
    let sections: [ThreadChatListSection]
    /// Every row id, oldest first, for the page that is not a list.
    let rowIDs: [String]
    let rowsByID: [String: ThreadChatRow]

    static let empty = ThreadChatProjection(sections: [], rowIDs: [], rowsByID: [:])

    /// A message keeps its row id when the server confirms it.
    static func rowID(for message: ThreadChatMessage) -> String {
        let id = (message.clientOperationID ?? message.id).uuidString
        if message.isServerRow { return callRowPrefix + id }
        if message.isDeleted { return deletedRowPrefix + id }
        return switch message.viewOnce {
        case .unopened: unopenedViewOnceRowPrefix + id
        case .opened, .expired: viewOnceRowPrefix + id
        case nil: id
        }
    }

    static func answerRowID(for answerID: UUID) -> String {
        answerRowPrefix + answerID.uuidString
    }

    /// The quote of what a reply points at. `messages` finds a quoted message by id.
    static func preview(
        of target: ThreadChatItemID,
        messages: [UUID: ThreadChatMessage],
        input: Input
    ) -> ThreadChatReplyPreview {
        switch target {
        case let .message(id):
            preview(of: messages[id], id: id, input: input)
        case let .answer(id):
            answerPreview(of: id, input: input)
        case let .gameResult(source):
            ThreadChatReplyPreview(target: target, senderName: String(localized: source.kind.name),
                snippet: String(localized: .gamesConversationResultTitle), isVoice: false)
        }
    }

    static func preview(
        of message: ThreadChatMessage?,
        id: UUID,
        input: Input
    ) -> ThreadChatReplyPreview {
        let isOwn = message?.senderUserID == input.currentUserID
        if let message, let call = message.call {
            return ThreadChatReplyPreview(
                target: .message(id),
                senderName: isOwn ? input.youName : input.partnerName,
                snippet: nil,
                isVoice: false,
                call: ThreadChatReplyPreview.CallQuote(
                    title: call.title(isFromCurrentUser: isOwn),
                    symbol: call.symbol(isFromCurrentUser: isOwn),
                    time: message.createdAt
                )
            )
        }
        if let message, message.isDeleted {
            return ThreadChatReplyPreview(
                target: .message(id),
                senderName: isOwn ? input.youName : input.partnerName,
                author: input.participants.author(isCurrentUser: isOwn),
                snippet: nil,
                isVoice: false,
                isDeleted: true
            )
        }
        return ThreadChatReplyPreview(
            target: .message(id),
            senderName: message == nil ? input.partnerName : (isOwn ? input.youName : input.partnerName),
            author: input.participants.author(isCurrentUser: message != nil && isOwn),
            snippet: message.map { $0.voice == nil ? $0.displayBody : "" },
            isVoice: message?.voice != nil,
            // The server refuses a reply to a view-once message, and its quote never shows the picture.
            attachments: message?.isViewOnce == true ? [] : message?.attachments ?? []
        )
    }

    /// The quote of an answer: whose answer it is, and its text, pick, attachments or recording.
    static func answerPreview(of answerID: UUID, input: Input) -> ThreadChatReplyPreview {
        let found = input.rounds.lazy.compactMap { round in
            round.answers.first { $0.answerID == answerID }.map { (answer: $0, mediaKind: round.mediaKind) }
        }.first
        guard let found else {
            return ThreadChatReplyPreview(
                target: .answer(answerID),
                senderName: String(localized: .dailyChatReplyAnswerTitle),
                snippet: nil,
                isVoice: false
            )
        }
        let answer = found.answer
        let isVoice = answer.hasMedia && found.mediaKind == .voice
        let pickedName = answer.selectedUserID.map { $0 == input.currentUserID ? input.youName : input.partnerName }
        let snippet = answer.unreadable == true
            ? String(localized: .dailyAnswerUnavailableHere)
            : answer.textBody?.trimmedNonEmpty ?? answer.selectedOptionLabel ?? pickedName ?? ""
        return ThreadChatReplyPreview(
            target: .answer(answerID),
            senderName: answer.isOwnAnswer
                ? String(localized: .dailyChallengeYourAnswerTitle)
                : String(localized: .dailyChatAnswerPartnerTitle(input.partnerName)),
            snippet: isVoice ? "" : snippet,
            isVoice: isVoice,
            attachments: answer.hasMedia && !isVoice
                ? answer.mediaAssetIDs.map {
                    ThreadChatAttachment(kind: .photo, mediaAssetID: $0, mediaContext: answer.photoContext)
                }
                : []
        )
    }

    /// `sections` with the row a quote jumped to and the answer being revealed marked, so
    /// only those rows get a new version and redraw.
    func highlightedSections(_ rowID: String?, revealing revealingRowID: String? = nil) -> [ThreadChatListSection] {
        guard rowID != nil || revealingRowID != nil else { return sections }
        return sections.map { section in
            ThreadChatListSection(day: section.day, items: section.items.map { item in
                let mark = item.id == rowID ? "highlight" : item.id == revealingRowID ? "reveal" : nil
                guard let mark else { return item }
                var hasher = Hasher()
                hasher.combine(item.version)
                hasher.combine(mark)
                return ThreadChatListItem(id: item.id, version: hasher.finalize())
            })
        }
    }
}

/// Keeps the last projection and rebuilds it only when its input changed.
final class ThreadChatProjectionStore {
    private var cachedInput: ThreadChatProjection.Input?
    private var cachedProjection = ThreadChatProjection.empty

    func projection(for input: ThreadChatProjection.Input) -> ThreadChatProjection {
        guard cachedInput != input else { return cachedProjection }
        cachedInput = input
        cachedProjection = ThreadChatProjection.make(input: input)
        return cachedProjection
    }
}

extension ThreadChatProjection {
    /// A row ready for the list, with the time it really happened.
    struct PlacedRow {
        let row: ThreadChatRow
        /// The name of who wrote the row, which some rows draw.
        let userName: String
        /// Everything the row draws that `row` keeps apart from its kind (`*RedrawKey`).
        let redrawHash: Int
    }

    static func placedRow(
        _ row: ThreadChatRow,
        userName: String,
        redrawKey: some Hashable,
        text: String = ""
    ) -> PlacedRow {
        var row = row
        row.copyText = text
        return PlacedRow(row: row, userName: userName, redrawHash: redrawKey.hashValue)
    }

    static func decoration(_ id: String, _ kind: ThreadChatRow.Kind, at createdAt: Date) -> ThreadChatRow {
        ThreadChatRow(
            id: id,
            kind: kind,
            isCurrentUser: false,
            createdAt: createdAt,
            groupContext: .standalone(isCurrentUser: false),
            status: nil,
            quotedPreview: nil
        )
    }
}

extension ThreadChatProjection {
    struct MessageRedrawKey: Hashable {
        let body: String
        let delivery: ThreadChatDelivery
        let voiceAssetID: UUID?
        let hasLocalVoice: Bool
        let attachmentAssetIDs: [UUID?]
        let attachmentDescriptions: [String?]
        let hasLocalAttachments: Bool
        let isEdited: Bool
        let isDeleted: Bool
        let deleteRefused: Bool
        let viewOnce: ThreadChatViewOnce?
        let savedByUserID: UUID?
        let screenshotAt: Date?
        let call: ThreadChatCall?
        let talk: ThreadChatTalk?
        let locationAsk: ThreadChatLocationAsk?
        let groupContext: ThreadChatGroupContext
        let status: ThreadChatMessageStatus?
        let quotedPreview: ThreadChatReplyPreview?
        let reactions: [EmojiReaction]

        init(
            message: ThreadChatMessage,
            groupContext: ThreadChatGroupContext,
            status: ThreadChatMessageStatus?,
            quotedPreview: ThreadChatReplyPreview?,
            reactions: [EmojiReaction]
        ) {
            body = message.displayBody
            delivery = message.delivery
            voiceAssetID = message.voice?.mediaAssetID
            hasLocalVoice = message.voice?.data != nil
            attachmentAssetIDs = (message.attachments ?? []).map(\.mediaAssetID)
            attachmentDescriptions = (message.attachments ?? []).map(\.accessibilityText)
            hasLocalAttachments = (message.attachments ?? []).contains { $0.local != nil }
            isEdited = message.editedAt != nil
            isDeleted = message.isDeleted
            deleteRefused = message.deleteRefused == true
            viewOnce = message.viewOnce
            savedByUserID = message.savedByUserID
            screenshotAt = message.screenshotAt
            call = message.call
            talk = message.talk
            locationAsk = message.locationAsk
            self.groupContext = groupContext
            self.status = status
            self.quotedPreview = quotedPreview
            self.reactions = reactions
        }
    }
}
