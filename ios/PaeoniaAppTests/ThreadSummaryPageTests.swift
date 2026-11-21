import Foundation
import Testing
@testable import PaeoniaApp

/// The chat list keeps what `threads:get_conversation_threads` sent page by page: a changed chat
/// replaces its summary, one that is no longer shown leaves, and the list stays in the server's order.
struct ThreadSummaryPageTests {
    private let couple = UUID()

    private func summary(_ id: UUID, lastAt: TimeInterval?, body: String = "hi") -> ThreadChatSummary {
        ThreadChatSummary(
            threadID: id,
            coupleID: couple,
            subject: .question(UUID()),
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: lastAt ?? 1),
            lastMessageID: lastAt == nil ? nil : UUID(),
            lastMessageAt: lastAt.map { Date(timeIntervalSince1970: $0) },
            lastMessageSenderUserID: nil,
            lastMessageBody: body
        )
    }

    private func page(_ changes: [ThreadSummaryPage.Change], couple: UUID? = nil) -> ThreadSummaryPage {
        ThreadSummaryPage(
            changes: changes,
            cursor: changes.last.map {
                ThreadSummaryCursor(
                    coupleID: couple ?? self.couple, updatedAt: Date(timeIntervalSince1970: 50), threadID: $0.threadID
                )
            }
        )
    }

    @Test func aPageReplacesChangedChatsDropsGoneOnesAndKeepsTheListOrder() {
        let (quiet, older, newer, gone) = (UUID(), UUID(), UUID(), UUID())
        var document = ThreadChatCoreDocument(summaries: [
            summary(older, lastAt: 10), summary(gone, lastAt: 5), summary(newer, lastAt: 20),
        ])
        document.apply(page([
            .init(threadID: older, summary: summary(older, lastAt: 30, body: "latest")),
            .init(threadID: gone, summary: nil),
            .init(threadID: quiet, summary: summary(quiet, lastAt: nil)),
        ]))

        // A chat with no message first, then the newest message first.
        #expect(document.summaries.map(\.threadID) == [quiet, older, newer])
        #expect(document.summaries[1].lastMessageBody == "latest")
        #expect(document.summaryCursor?.threadID == quiet)
    }

    @Test func anEmptyPageKeepsTheCursorAndAnotherCouplesPageStartsOver() {
        let kept = UUID()
        var document = ThreadChatCoreDocument()
        document.apply(page([.init(threadID: kept, summary: summary(kept, lastAt: 10))]))
        document.apply(ThreadSummaryPage(changes: [], cursor: nil))
        #expect(document.summaryCursor?.threadID == kept)

        let other = UUID()
        let next = UUID()
        document.apply(page([.init(threadID: next, summary: summary(next, lastAt: 1))], couple: other))
        #expect(document.summaries.map(\.threadID) == [next])
        #expect(document.summaryCursor?.coupleID == other)
    }
}
