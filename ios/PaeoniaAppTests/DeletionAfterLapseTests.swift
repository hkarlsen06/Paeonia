// Only a simulator's throwaway test host may hold the shared caches that a purge clears.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp

/// A message taken back as the subscription ends. The partner has it until the deletion reaches the server,
/// however long the break was, and the person who took it back must never see it again.
@MainActor
struct DeletionAfterLapseTests {
    typealias Writing = LapsePhone.Writing

    enum Break: CaseIterable {
        case fiveDays, fortyDays
        /// Up to 1.1 the phone gave up on a deletion that it had tried and that was more than 29 days old.
        case givenUpByAnEarlierVersion

        var hours: Double { self == .fiveDays ? 5 * 24 : 40 * 24 }
    }

    @Test(arguments: Break.allCases, [false, true])
    func aDeletionMadeOfflineGoesWhenTheSubscriptionIsBack(length: Break, wasTried: Bool) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        try await phone.write(.text, in: .couple, hoursAgo: length.hours + 1)
        try await phone.drain()
        let sent = try #require(await phone.shown(in: .couple).first)
        #expect(sent.delivery == .sent)
        #expect(try await phone.sights(of: sent.id) == Set(LapsePhone.Sight.allCases))

        await phone.server.fail(URLError(.notConnectedToInternet))
        #expect(try await phone.takeBack(sent, hoursAgo: length.hours) == .awaitingConfirmation)
        if wasTried { try await phone.drain() }
        if length == .givenUpByAnEarlierVersion { try await phone.giveUpDeletion() }
        try await phone.meetsThePaywall()
        await phone.server.fail(nil)
        try await phone.comesBack()

        #expect(try await phone.sights(of: sent.id).isEmpty)
        try await phone.drain()
        #expect(await phone.server.messages.isEmpty)
        #expect(try await phone.sights(of: sent.id).isEmpty)
        #expect(try await phone.isIdle())
    }

    /// The answer to the send was lost, so the phone could not tell whether the partner had the message.
    @Test(arguments: [Writing.text, Writing.photo, Writing.voice], [2.0, 30.0, 960.0])
    func aMessageWhoseSendWasNeverAnsweredIsDeletedToo(writing: Writing, hoursAgo: Double) async throws {
        for wasTried in [false, true] {
            let phone = try LapsePhone()
            defer { phone.cleanUp() }
            try await phone.write(writing, in: .couple, hoursAgo: hoursAgo)
            await phone.server.losesAnswers(true)
            try await phone.drain()
            let sent = try #require(await phone.server.messages.first)
            let waiting = try #require(await phone.shown(in: .couple).first)
            #expect(waiting.delivery == .sending)

            #expect(try await phone.takeBack(waiting, hoursAgo: hoursAgo) == .awaitingConfirmation)
            await phone.server.fail(URLError(.notConnectedToInternet))
            if wasTried { try await phone.drain() }
            try await phone.meetsThePaywall()
            await phone.server.fail(nil)
            await phone.server.losesAnswers(false)
            try await phone.comesBack()

            for _ in 0 ..< 3 {
                #expect(try await phone.sights(of: sent.id).isEmpty)
                try await phone.drain()
            }
            #expect(await phone.server.messages.isEmpty)
            #expect(await phone.server.arrived.count == 1)
            #expect(try await phone.isIdle())
        }
    }

    /// The server lets a person take back their own message without a subscription. If it refuses all the same,
    /// the deletion waits.
    @Test func aDeletionRefusedWithoutASubscriptionWaitsForIt() async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        try await phone.write(.text, in: .couple, hoursAgo: 3)
        try await phone.drain()
        let sent = try #require(await phone.shown(in: .couple).first)
        await phone.server.endSubscription()
        await phone.server.deletesWithoutSubscription(false)

        _ = try await phone.takeBack(sent)
        try await phone.drain()
        #expect(await phone.shown(in: .couple).map(\.isDeleted) == [true])
        #expect(await phone.shown(in: .couple).first?.deleteRefused != true)
        try await phone.meetsThePaywall()
        await phone.server.renew()
        try await phone.comesBack()

        #expect(try await phone.sights(of: sent.id).isEmpty)
        try await phone.drain()
        #expect(await phone.server.messages.isEmpty)
        #expect(try await phone.isIdle())
    }

    /// The server says the same about a chat that is gone as about a subscription that is.
    @Test func aDeletionInAChatThatIsGoneEnds() async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        try await phone.write(.text, in: .couple, hoursAgo: 3)
        try await phone.drain()
        _ = try await phone.takeBack(try #require(await phone.shown(in: .couple).first))
        await phone.server.delete(.couple)

        // Until the server can say which it is, the deletion waits.
        await phone.server.answersAboutAccess(false)
        try await phone.drain()
        #expect(try await !phone.isIdle())
        await phone.server.answersAboutAccess(true)
        try await phone.drain()
        #expect(try await phone.isIdle())
    }
}

private extension LapsePhone {
    enum Sight: CaseIterable {
        case chat, list, search, siri
    }

    /// Where the message shows once this phone has read the chat and the list of chats again.
    func sights(of messageID: UUID) async throws -> Set<Sight> {
        let list = try await service.refreshThreadSummaries(ownerUserID: owner)
        _ = try await service.refreshMessages(
            ownerUserID: owner, subjectID: ThreadChatSubject.couple.id, threadID: server.threadID
        )
        var sights: Set<Sight> = []
        if await shown(in: .couple).contains(where: { $0.id == messageID && !$0.isDeleted }) { sights.insert(.chat) }
        if list.contains(where: { $0.lastMessageID == messageID }) { sights.insert(.list) }
        let content = await SearchLocalContentLoader(
            chatService: service, snapshotCache: InMemoryDailyChallengeSnapshotCache(),
            topicsCache: FileTopicsCache(directoryURL: root.appending(path: "topics")),
            storyChainCache: FileStoryChainCache.inMemory()
        ).load(ownerUserID: owner, coupleID: couple, memories: [], stories: [], locale: Locale(identifier: "en"))
        if SearchLibrary(content).search(SearchQuery("only for you")).all.contains(where: { $0.key == messageID }) {
            sights.insert(.search)
        }
        let siri = await SiriChats.snapshot(
            for: SiriCouple(ownerUserID: owner, coupleID: couple, partnerUserID: partner, partnerName: "Partner"),
            preloadedMemories: [], service: service
        )
        if siri.messages.contains(where: { $0.id == messageID }) { sights.insert(.siri) }
        return sights
    }

    func giveUpDeletion() async throws {
        let deletion = try #require(
            try await queue.operationsForMediaRetention(ownerUserID: owner, kind: .deleteThreadMessage)?.first
        )
        try await queue.markSending(clientOperationID: deletion.operation.id, at: .now)
        try await queue.markUnconfirmed(clientOperationID: deletion.operation.id, at: .now)
    }
}
#endif
