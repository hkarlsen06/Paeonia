import Foundation
import Observation

/// What the screens know about the couple's memory and story chats: whether a memory or
/// a story has a conversation yet, its last message, and whether the partner wrote
/// something the user has not read. The Questions tab lists the memory and story chats with
/// its question chats (`conversations(memories:stories:)`). It re-reads this phone's copy of
/// the chat summaries each time the chat cache changes, and shows only the couple's own.
/// `ThreadChatLiveFeed` keeps that copy current.
@Observable
final class ThreadChatSummaries {
    private(set) var summaries: [ThreadChatSubject: ThreadChatSummary] = [:]
    private var readMarks: [UUID: ThreadChatMessageCursor] = [:]
    private var currentUserID: UUID?
    /// When the partner's newest message came in each chat, also one they have since taken back.
    @ObservationIgnored private var newestFromPartner: [UUID: Date] = [:]
    @ObservationIgnored private let service: any ThreadChatServicing

    init(service: any ThreadChatServicing) {
        self.service = service
    }

    /// Follows the chat cache for `ownerUserID` in `coupleID` until the calling task is cancelled.
    func observe(ownerUserID: UUID?, coupleID: UUID?) async {
        guard let ownerUserID else {
            summaries = [:]
            readMarks = [:]
            newestFromPartner = [:]
            currentUserID = nil
            return
        }
        currentUserID = ownerUserID
        await reload(ownerUserID: ownerUserID, coupleID: coupleID)
        for await change in LocalStoreChanges.changes(in: .threadChat) {
            guard !Task.isCancelled else { return }
            guard change.ownerUserID == ownerUserID else { continue }
            await reload(ownerUserID: ownerUserID, coupleID: coupleID)
        }
    }

    private func reload(ownerUserID: UUID, coupleID: UUID?) async {
        let cached = await service.cachedThreadSummaries(ownerUserID: ownerUserID).of(coupleID: coupleID)
        let marks = await service.chatReadMarks(ownerUserID: ownerUserID)
        guard currentUserID == ownerUserID, !Task.isCancelled else { return }
        let nextSummaries = Dictionary(cached.map { ($0.subject, $0) }, uniquingKeysWith: { _, latest in latest })
        for summary in cached where summary.lastMessageSenderUserID.map({ $0 != ownerUserID }) == true {
            guard let date = summary.lastMessageAt else { continue }
            newestFromPartner[summary.threadID] = max(date, newestFromPartner[summary.threadID] ?? date)
        }
        if nextSummaries != summaries {
            summaries = nextSummaries
        }
        if marks != readMarks {
            readMarks = marks
        }
    }

    /// The chat about `subject` once someone has written in it.
    func summary(for subject: ThreadChatSubject) -> ThreadChatSummary? {
        summaries[subject]
    }

    /// The partner wrote in this chat after the user last read it.
    func isUnread(_ subject: ThreadChatSubject) -> Bool {
        guard let summary = summaries[subject], let currentUserID else { return false }
        return summary.isUnread(by: currentUserID, readThrough: readMarks[summary.threadID])
    }

    /// False for a message that is back as a chat's newest because the partner took back the one after it.
    /// It was news when it came.
    func isNews(_ summary: ThreadChatSummary) -> Bool {
        guard let date = summary.lastMessageAt else { return false }
        return date >= newestFromPartner[summary.threadID] ?? date
    }

    /// The memories and stories that someone has written about, each with its chat. A memory's
    /// notes are not messages, so a memory with notes and no messages has none.
    func conversations(memories: [MemoryRecord], stories: [Story]) -> [SubjectConversation] {
        memories.compactMap { conversation(about: .memory($0), chat: .memory($0.snapshot.memoryID)) }
            + stories.compactMap { conversation(about: .story($0), chat: .story($0.id)) }
            + summaries.values.compactMap { summary in
                guard case let .game(source) = summary.subject else { return nil }
                return SubjectConversation(
                    subject: .game(source), summary: summary, isUnread: isUnread(summary.subject))
            }
    }

    private func conversation(
        about subject: SubjectConversation.Subject,
        chat: ThreadChatSubject
    ) -> SubjectConversation? {
        summaries[chat].map { SubjectConversation(subject: subject, summary: $0, isUnread: isUnread(chat)) }
    }
}

nonisolated extension [ThreadChatSummary] {
    /// The chats of one couple. A phone that was away when a couple ended can still hold that couple's chats,
    /// with words nobody got, and "Just us" is the same subject in every couple. None until the couple is known.
    func of(coupleID: UUID?) -> [ThreadChatSummary] {
        filter { $0.coupleID == coupleID }
    }
}
