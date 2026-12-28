// Only a simulator's throwaway test host may hold the shared caches that a purge clears.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp

/// A chat message sent as the subscription ends. It waits, and goes by itself if the subscription is back the
/// same day. After that only the person sends it. Neither the refusal nor the paywall may lose it.
@MainActor
struct ChatAfterLapseTests {
    typealias Writing = LapsePhone.Writing

    /// Where the person writes: in a chat that has begun, or the words that begin one.
    enum Place: CaseIterable {
        case ongoing, newQuestion, newMemory, newStory

        var subject: ThreadChatSubject {
            switch self {
            case .ongoing: .couple
            case .newQuestion: .question(UUID())
            case .newMemory: .memory(UUID())
            case .newStory: .story(UUID())
            }
        }
    }

    @Test(arguments: Writing.allCases, Place.allCases)
    func aRefusedMessageGoesByItselfWhenTheSubscriptionIsBackTheSameDay(writing: Writing, place: Place) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let subject = place.subject
        let message = try await phone.write(writing, in: subject, hoursAgo: 2, isFirst: place != .ongoing)
        await phone.server.endSubscription()

        try await phone.drain()
        #expect(await phone.shown(in: subject).map(\.delivery) == [.sending])
        try await phone.meetsThePaywall()
        #expect(await phone.chats.summaries(ownerUserID: phone.owner).isEmpty)
        try await phone.drain()

        await phone.server.renew()
        try await phone.comesBack()
        #expect(await phone.shown(in: subject).map(\.clientOperationID) == [message.id])
        try await phone.drain()
        try await phone.drain()

        #expect(await phone.server.arrived == [message.id])
        let sent = await phone.shown(in: subject)
        #expect(sent.map(\.delivery) == [.sent])
        #expect(sent.map(\.createdAt) == [message.localCreatedAt])
        #expect(try await phone.isIdle())
    }

    /// The app is closed after the first refusal, and in one case opens only when the subscription is back.
    @Test(arguments: Writing.allCases, Place.allCases)
    func afterADayARefusedMessageWaitsForThePersonInstead(writing: Writing, place: Place) async throws {
        for meetsThePaywall in [true, false] {
            let phone = try LapsePhone()
            defer { phone.cleanUp() }
            let subject = place.subject
            let message = try await phone.write(writing, in: subject, hoursAgo: 25, isFirst: place != .ongoing)
            await phone.server.endSubscription()
            try await phone.drain()
            #expect(await phone.shown(in: subject).map(\.delivery) == [.sending])
            if meetsThePaywall { try await phone.meetsThePaywall() }

            await phone.server.renew()
            try await phone.comesBack()
            try await phone.drain()
            try await phone.comesBack()
            try await phone.drain()

            #expect(await phone.server.arrived.isEmpty)
            let kept = await phone.shown(in: subject)
            #expect(kept.map(\.delivery) == [.failed])
            #expect(kept.map(\.createdAt) == [message.localCreatedAt])
            #expect(try await phone.isIdle())

            // "Prøv igjen" sends what the person made.
            try await phone.tryAgain(kept[0], in: subject)
            try await phone.drain()
            #expect(await phone.server.arrived.count == 1)
            #expect(await phone.shown(in: subject).map(\.delivery) == [.sent])
        }
    }

    /// The answer to a try before the lapse was lost, so only the server knows that the partner has the message.
    @Test(arguments: Writing.allCases, Place.allCases)
    func aMessageThatArrivedIsNotCalledUnsentAfterADay(writing: Writing, place: Place) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let subject = place.subject
        let message = try await phone.write(writing, in: subject, hoursAgo: 25, isFirst: place != .ongoing)
        await phone.server.losesAnswers(true)
        try await phone.drain()
        try await phone.meetsThePaywall()
        await phone.server.losesAnswers(false)
        try await phone.comesBack()

        // Until the server can say, the message waits.
        await phone.server.fail(URLError(.notConnectedToInternet))
        try await phone.drain()
        #expect(await phone.shown(in: subject).map(\.delivery) == [.sending])
        await phone.server.fail(nil)
        try await phone.drain()

        #expect(await phone.shown(in: subject).map(\.delivery) == [.sent])
        #expect(await phone.server.arrived == [message.id])
        #expect(try await phone.isIdle())
    }

    /// The words after the first ones have no chat to go to before those have begun it.
    @Test func theWordsBehindAFirstMessageWaitForThePersonToo() async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let subject = Place.newQuestion.subject
        try await phone.write(.text, in: subject, hoursAgo: 25, isFirst: true)
        try await phone.write(.text, in: subject, hoursAgo: 24.5, isFirst: false)
        await phone.server.endSubscription()
        try await phone.drain()
        try await phone.meetsThePaywall()
        await phone.server.renew()
        try await phone.comesBack()
        try await phone.drain()

        #expect(await phone.server.arrived.isEmpty)
        #expect(await phone.shown(in: subject).map(\.delivery) == [.failed, .failed])
        #expect(try await phone.isIdle())
    }

    /// Without a connection the server never refused it, but it waited behind the paywall all the same.
    @Test(arguments: [2, 72])
    func aMessageThatWaitedWhenThePaywallCameFollowsTheSameRule(hoursAgo: Double) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let message = try await phone.write(.text, in: .couple, hoursAgo: hoursAgo)
        await phone.server.fail(URLError(.notConnectedToInternet))
        try await phone.drain()
        try await phone.meetsThePaywall()
        await phone.server.fail(nil)
        try await phone.comesBack()
        try await phone.drain()

        let isSameDay = hoursAgo < 24
        #expect(await phone.server.arrived == (isSameDay ? [message.id] : []))
        #expect(await phone.shown(in: .couple).map(\.delivery) == [isSameDay ? .sent : .failed])
    }

    @Test func aMessageThatOnlyLacksAConnectionWaitsAsLongAsItHasTo() async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let message = try await phone.write(.text, in: .couple, hoursAgo: 24 * 9)
        await phone.server.fail(URLError(.notConnectedToInternet))
        for _ in 0 ..< 6 { try await phone.drain() }
        #expect(await phone.shown(in: .couple).map(\.delivery) == [.sending])
        try await phone.comesBack()
        await phone.server.fail(nil)
        try await phone.drain()
        #expect(await phone.server.arrived == [message.id])
    }

    /// The server says the same about a chat, memory or story that is gone as about a subscription that is.
    @Test(arguments: [Place.ongoing, .newMemory, .newStory])
    func aMessageToSomethingDeletedIsNotSentAtOnce(place: Place) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let subject = place.subject
        try await phone.write(.text, in: subject, hoursAgo: 0, isFirst: place != .ongoing)
        await phone.server.delete(subject)

        // Until the server can say which it is, the message waits.
        await phone.server.answersAboutAccess(false)
        try await phone.drain()
        #expect(await phone.shown(in: subject).map(\.delivery) == [.sending])
        await phone.server.answersAboutAccess(true)
        try await phone.drain()

        #expect(await phone.shown(in: subject).map(\.delivery) == [.failed])
        #expect(try await phone.isIdle())
        #expect(await phone.server.arrived.isEmpty)
    }

    /// The memory is still on its way too, so the server knows neither of them.
    @Test func aCommentOnAWaitingMemoryFollowsTheSameRule() async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let memoryID = UUID()
        let memory = try await phone.queueMemory(memoryID)
        try await phone.write(.text, in: .memory(memoryID), hoursAgo: 25, isFirst: true)
        await phone.server.endSubscription()
        try? await phone.drain()
        #expect(await phone.shown(in: .memory(memoryID)).map(\.delivery) == [.sending])

        try await phone.queue.markSucceeded(clientOperationID: memory.id, at: .now)
        await phone.server.renew()
        try await phone.comesBack()
        try await phone.drain()
        #expect(await phone.server.arrived.isEmpty)
        #expect(await phone.shown(in: .memory(memoryID)).map(\.delivery) == [.failed])
    }

    /// iOS closed the app right after the tap, or an earlier version emptied the chat at the paywall.
    @Test(arguments: Writing.allCases)
    func aMessageThatTheChatNoLongerHasIsShownAgainAfterADay(writing: Writing) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let message = try await phone.write(writing, in: .couple, hoursAgo: 25)
        await phone.chats.clearAll()
        try await phone.meetsThePaywall()
        try await phone.comesBack()
        try await phone.drain()

        #expect(await phone.server.arrived.isEmpty)
        let kept = await phone.shown(in: .couple)
        #expect(kept.map(\.delivery) == [.failed])
        #expect(kept.map(\.clientOperationID) == [message.id])
        #expect(try await phone.isIdle())
    }

    @Test(arguments: Writing.allCases, [true, false])
    func aMessageTakenBackWhileItWaitsIsNeverSent(writing: Writing, afterThePaywall: Bool) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        try await phone.write(writing, in: .couple, hoursAgo: 1)
        await phone.server.endSubscription()
        try await phone.drain()
        if afterThePaywall {
            try await phone.meetsThePaywall()
            await phone.server.renew()
            try await phone.comesBack()
        }
        let waiting = try #require(await phone.shown(in: .couple).first)
        #expect(try await phone.takeBack(waiting) == .cancelledBeforeSending)
        if !afterThePaywall {
            try await phone.meetsThePaywall()
            await phone.server.renew()
            try await phone.comesBack()
        }
        try await phone.drain()

        #expect(await phone.server.arrived.isEmpty)
        #expect(await phone.shown(in: .couple).isEmpty)
        #expect(try await phone.isIdle())
    }

    /// A lost archive empties every chat that was sent, and rewinds what the phone has read.
    @Test func aNewKeyKeepsAndSendsTheMessage() async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let message = try await phone.write(.photo, in: .couple, hoursAgo: 3)
        await phone.server.endSubscription()
        try await phone.drain()
        try await phone.meetsThePaywall()
        await phone.server.renew()
        try await phone.comesBack()
        phone.changeKey()
        try await phone.chats.rewindAfterHistoryChange(owner: phone.owner, couple: phone.couple, historyChanged: true)
        try await phone.drain()
        #expect(await phone.server.arrived == [message.id])
    }
}

/// What the paywall and the other ends leave of the chats.
extension ChatAfterLapseTests {
    @Test(arguments: LocalPrivacyPurgeTests.everyPurgeScope)
    func onlyWhatThePersonNeverSentWaitsOutALapse(scope: LocalPrivacyPurgeScope) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        var written: [UUID] = []
        for writing in Writing.allCases {
            written.append(try await phone.write(writing, in: .couple, hoursAgo: 30).id)
            let failed = try await phone.write(writing, in: .couple, hoursAgo: 29)
            await phone.chats.markFailed(ownerUserID: phone.owner, clientOperationID: failed.id)
            written.append(failed.id)
        }
        let before = await phone.shown(in: .couple)
        #expect(before.count == written.count)
        await phone.receive("Sleep well", in: .couple)
        #expect(try phone.wordsOnDisk().contains("Sleep well"))

        try await phone.meetsThePaywall(scope: scope)

        let isLapse = scope == .relationshipAccessHidden
        #expect(await phone.shown(in: .couple) == (isLapse ? before : []))
        #expect(try !phone.wordsOnDisk().contains("Sleep well"))
        #expect(await phone.chats.summaries(ownerUserID: phone.owner).isEmpty)
        // The sweep of outgoing videos keeps the files that these name.
        let retained = try await phone.chats.unsentMessagesForCleanup(ownerUserID: phone.owner)
        let videos = Set(retained.flatMap { $0.attachments ?? [] }.compactMap(\.localFileURL))
        #expect(videos.count == (isLapse ? 2 : 0))
    }

    /// An earlier version could keep two couples' words under the same chat. The list of chats told them apart,
    /// and the paywall empties it.
    @Test(arguments: [true, false])
    func aFormerCouplesWordsStayHiddenAfterALapse(isInTheList: Bool) async throws {
        let phone = try LapsePhone()
        defer { phone.cleanUp() }
        let former = UUID()
        let formerThread = UUID()
        if isInTheList {
            await phone.chats.saveSummaries(
                [phone.summary(of: .couple, couple: former, thread: formerThread)], ownerUserID: phone.owner
            )
        }
        for delivery in [ThreadChatDelivery.sending, .failed] {
            await phone.chats.append(ThreadChatMessage(
                id: UUID(), threadID: formerThread, subjectID: ThreadChatSubject.couple.id, senderUserID: phone.owner,
                body: "For someone else", createdAt: .now, clientOperationID: UUID(), delivery: delivery
            ), ownerUserID: phone.owner)
        }
        try await phone.meetsThePaywall()
        #expect(await phone.model(of: .couple).messages.isEmpty)
        try await phone.comesBack()
        #expect(await phone.model(of: .couple).messages.isEmpty)
    }
}
#endif
