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

/// A phone that was away when a couple ended holds that couple's chats, with words nobody got, next to
/// the new couple's.
@MainActor
struct FormerCoupleChatTests {
    private let me = UUID()
    private let couple = UUID()
    private let formerThread = UUID()
    private let thread = UUID()
    private let question = UUID()
    private let cache = FileThreadChatCache(
        directoryURL: .temporaryDirectory.appending(path: "former-couple-\(UUID().uuidString)")
    )

    private func summary(
        _ subject: ThreadChatSubject, in thread: UUID, of couple: UUID, _ body: String, at seconds: TimeInterval
    ) -> ThreadChatSummary {
        let date = Date(timeIntervalSince1970: seconds)
        return ThreadChatSummary(
            threadID: thread, coupleID: couple, subject: subject, createdAt: date, updatedAt: date,
            lastMessageID: UUID(), lastMessageAt: date, lastMessageSenderUserID: UUID(), lastMessageBody: body
        )
    }

    /// The former couple's "Just us", ending in words that were never sent.
    private func holdFormerChat() async {
        await cache.saveSummaries([
            summary(.couple, in: formerThread, of: UUID(), "Old", at: 10),
            summary(.question(question), in: UUID(), of: UUID(), "Old answer talk", at: 10),
        ], ownerUserID: me)
        await cache.append(ThreadChatMessage(
            id: UUID(), threadID: formerThread, subjectID: ThreadChatSubject.couple.id, senderUserID: me,
            body: "Never sent", createdAt: Date(timeIntervalSince1970: 20), clientOperationID: UUID(), delivery: .failed
        ), ownerUserID: me)
    }

    private func service(remote: [ThreadChatSummary] = []) async -> ThreadChatService {
        let gateway = ChatTestGateway(threadID: thread, messageID: UUID())
        await gateway.setRemote(summaries: remote, messages: [])
        return ThreadChatService(
            gateway: gateway, cache: cache, pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
    }

    @Test func onlyThisCouplesPreviewsShowAndTheUnsentWordsStay() async throws {
        await holdFormerChat()
        let service = await service(remote: [summary(.couple, in: thread, of: couple, "Good morning", at: 50)])
        let chats = ThreadChatSummaries(service: service)
        let following = Task { await chats.observe(ownerUserID: me, coupleID: couple) }
        defer { following.cancel() }
        let questions = DailyChallengeViewModel(
            service: RecordingDailyChallengeService(snapshots: [makeDailySnapshot(rows: [])]),
            draftStore: InMemoryDailyChallengeDraftStore(),
            pendingOperationStore: InMemoryPendingSyncOperationRepository(), chatService: service
        )
        await questions.configure(participants: DailyChallengeParticipants(currentUserID: me, coupleID: couple))

        // Without a connection there is nothing of the new couple's to show yet.
        try await Task.sleep(for: .milliseconds(50))
        #expect(chats.summaries.isEmpty)
        #expect(questions.threadSummary(for: question) == nil)

        _ = try await service.refreshThreadSummaries(ownerUserID: me)
        _ = try await service.refreshThreadSummaries(ownerUserID: me)
        #expect(await waitUntil { chats.summary(for: .couple)?.lastMessageBody == "Good morning" })
        #expect(questions.unreadChats.isEmpty)

        let held = await cache.messages(ownerUserID: me, subjectID: ThreadChatSubject.couple.id)
        #expect(held.map(\.body) == ["Never sent"])
    }

    /// The chat's card goes back to the first message. No banner tells about it a second time.
    @Test func aMessageThatIsNewestAgainAfterTheNextWasTakenBackIsNotNews() async {
        let first = summary(.couple, in: thread, of: couple, "First", at: 10)
        let second = summary(.couple, in: thread, of: couple, "Second", at: 20)
        let chats = await ThreadChatSummaries(service: service())
        let following = Task { await chats.observe(ownerUserID: me, coupleID: couple) }
        defer { following.cancel() }

        for (newest, isNews) in [(first, true), (second, true), (first, false)] {
            await cache.saveSummaries([newest], ownerUserID: me)
            #expect(await waitUntil {
                LocalStoreChanges.post(.threadChat, ownerUserID: me)
                return chats.summary(for: .couple)?.lastMessageID == newest.lastMessageID
            })
            #expect(chats.isNews(newest) == isNews)
        }
    }

    /// The new couple has not written in "Just us", so this phone knows no thread of theirs.
    @Test func theFormerChatIsNotInTheNewCouplesJustUs() async {
        await holdFormerChat()
        let chat = ThreadChatViewModel(
            subject: .couple, coupleID: couple, participants: DailyChallengeParticipants(currentUserID: me),
            service: await service()
        )
        await chat.prepare()
        #expect(chat.hasReadStore)
        #expect(chat.messages.isEmpty)
    }

    /// Nobody had written in the former couple's "Just us" before, so the words that were to start it
    /// name no chat. In the next couple they stood there as "Not sent", one tap from the new partner.
    @Test func firstWordsThatNeverLeftStayWithTheCoupleTheyWereWrittenIn() async throws {
        let former = UUID()
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        _ = try await service().queueMessage(
            ownerUserID: me, coupleID: former, subject: .couple, threadID: nil, body: "Only for you",
            attachments: nil, createThread: true, replyTo: nil, operation: operation
        )
        await cache.markFailed(ownerUserID: me, clientOperationID: operation.id)

        #expect(await shown(in: couple).isEmpty)
        #expect(await shown(in: former) == ["Only for you"])
        let held = await cache.messages(ownerUserID: me, subjectID: ThreadChatSubject.couple.id)
        #expect(held.map(\.body) == ["Only for you"])
    }

    /// What "Just us" shows once it has read this phone.
    private func shown(in couple: UUID) async -> [String] {
        let chat = ThreadChatViewModel(
            subject: .couple, coupleID: couple, participants: DailyChallengeParticipants(currentUserID: me),
            service: await service()
        )
        await chat.prepare()
        return chat.messages.map(\.body)
    }
}
