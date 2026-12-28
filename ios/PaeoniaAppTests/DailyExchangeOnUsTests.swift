import Foundation
import Testing
@testable import PaeoniaApp

/// The question card on Us with the real chat behind it: what is given in one place shows in the
/// other, and what is hidden stays hidden. Only the server is replaced.
@MainActor
struct DailyExchangeOnUsTests {
    private static let me = TestDailyChallengeIDs.currentUser
    private static let partner = TestDailyChallengeIDs.partnerUser

    /// Someone reacts in the chat over Us and closes it at once, before any read brings the
    /// reaction back.
    @Test func aReactionGivenInTheChatIsOnTheCard() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        #expect(phone.since == .nothing)

        await phone.viewModel.prepareChat(for: today)
        let page = phone.viewModel.makeChatViewModel(question: today)
        await page.toggleReaction("😂", on: .answer(phone.partnerAnswerID))
        #expect(phone.since == .reacted("😂"))

        await page.toggleReaction("😂", on: .answer(phone.partnerAnswerID))
        #expect(phone.since == .nothing)
    }

    /// The chat's feed ends when it closes, so a reaction still on its way then has nothing else to
    /// bring it back. Without it on this phone, the card has lost it at the next launch.
    @Test func aReactionGivenJustBeforeTheChatClosesIsThereAfterARestart() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        await phone.gateway.goOnline(phone.rounds)
        let viewModel = phone.viewModel
        await viewModel.prepareChat(for: today)

        let page = viewModel.makeChatViewModel(question: today)
        let answerID = phone.partnerAnswerID
        let reaction = Task { await page.toggleReaction("😂", on: .answer(answerID)) }
        #expect(await waitUntil { await !page.reactionEditor.pending.isEmpty })
        // Us does this as the chat slides away.
        await viewModel.keepReactionsFromClosedChat()
        await reaction.value
        let cache = phone.cache
        #expect(await waitUntil {
            await cache.rounds(ownerUserID: Self.me, subjectID: today.questionID)?.reactions.isEmpty == false
        })

        let restarted = try phone.restarted()
        _ = try await restarted.open()
        #expect(restarted.since == .reacted("😂"))
    }

    /// Us has one card for each unread chat, and the question card stands for today's only while it
    /// says that the message came.
    @Test func anUnreadMessageAlwaysShowsOnUs() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        let theirs = phone.message("Tell me tonight", by: Self.partner, after: 60)
        #expect(await phone.cache.saveSummaries([phone.summary(of: theirs)], ownerUserID: Self.me))
        phone.receive(theirs)
        #expect(phone.since == .partnerWrote(.init(words: "Tell me tonight")))
        #expect(phone.viewModel.unreadChatsOnHome.isEmpty)

        // This person's own message is newer, so the card says that one instead.
        var failed = phone.message("Mine too", by: Self.me, after: 120)
        failed.delivery = .failed
        await phone.cache.saveMessages([theirs, failed], ownerUserID: Self.me, subjectID: today.questionID)
        await phone.viewModel.readTodayChat()
        #expect(phone.since == .notSent)
        #expect(phone.viewModel.unreadChatsOnHome.map(\.questionID) == [today.questionID])

        // Hidden, the card says that it came, so no other card shows its words.
        phone.viewModel.hideTodayExchange()
        #expect(phone.viewModel.homeCardState.hiddenExchange == .init(hasUnreadMessage: true))
        #expect(phone.viewModel.unreadChatsOnHome.isEmpty)
    }

    @Test func aMessageBeforeTheDayLoadsCannotShowWordsHiddenOnThisPhone() async throws {
        let phone = try Phone()
        _ = try await phone.open()
        let model = phone.viewModel
        model.hideTodayExchange()
        let day = model.snapshot
        model.snapshot = .empty(currentUserID: Self.me)
        model.hasResolvedTodayState = false
        let message = phone.message("Are you there?", by: Self.partner, after: 60)
        phone.receive(message)
        #expect(model.hidesWords(of: phone.summary(of: message)))
        #expect(model.unreadChatsOnHome.isEmpty)

        model.snapshot = day
        model.hasResolvedTodayState = true
        #expect(model.homeCardState.hiddenExchange?.hasUnreadMessage == true)
        model.showTodayExchange()
        #expect(!model.hidesWords(of: phone.summary(of: message)))
    }

    @Test func hiddenWordsStayHiddenAfterARestartUntilTheNextQuestion() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        phone.viewModel.hideTodayExchange()
        #expect(phone.viewModel.homeCardState.exchange == nil)
        #expect(phone.viewModel.homeCardState.hiddenExchange == .init(hasUnreadMessage: false))
        #expect(await phone.waitUntilHidden(today.id))

        // The words must not show for a moment on the way up either.
        let restarted = try phone.restarted()
        let launch = Task { try await restarted.open() }
        for _ in 0..<2_000 {
            #expect(restarted.viewModel.homeCardState.exchange == nil)
            await Task.yield()
        }
        _ = try await launch.value
        #expect(restarted.viewModel.homeCardState.hiddenExchange != nil)
        restarted.receive(restarted.message("Are you there?", by: Self.partner, after: 60))
        #expect(restarted.viewModel.homeCardState.exchange == nil)
        #expect(restarted.viewModel.homeCardState.hiddenExchange == .init(hasUnreadMessage: true))

        let tomorrow = try Phone(directory: phone.directory)
        _ = try await tomorrow.open()
        #expect(tomorrow.since == .nothing)
        #expect(tomorrow.viewModel.homeCardState.hiddenExchange == nil)
    }

    /// A chat update that was read before the tap can still name the question hidden the day before.
    @Test func anOlderReadDoesNotBringHiddenWordsBack() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        phone.viewModel.hideTodayExchange()
        #expect(await phone.waitUntilHidden(today.id))

        await phone.cache.hideExchange(ownerUserID: Self.me, instanceID: UUID())
        let message = phone.message("Are you there?", by: Self.partner, after: 60)
        #expect(await phone.cache.saveSummaries([phone.summary(of: message)], ownerUserID: Self.me))
        LocalStoreChanges.post(.threadChat, ownerUserID: Self.me)

        let viewModel = phone.viewModel
        #expect(await waitUntil { await viewModel.threadSummary(for: today.questionID) != nil })
        #expect(viewModel.homeCardState.exchange == nil)
        #expect(viewModel.homeCardState.hiddenExchange == .init(hasUnreadMessage: true))
    }

    @Test func wordsBroughtBackStayAfterAnOlderReadAndARestart() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        phone.viewModel.hideTodayExchange()
        phone.viewModel.showTodayExchange()
        #expect(phone.since == .nothing)
        #expect(phone.viewModel.homeCardState.hiddenExchange == nil)
        await phone.viewModel.exchangeHiding?.value

        // Read between the two, so it says that the words are hidden.
        phone.viewModel.applyHiddenExchange(today.id)
        #expect(phone.since == .nothing)

        let restarted = try phone.restarted()
        _ = try await restarted.open()
        #expect(restarted.since == .nothing)

        restarted.viewModel.hideTodayExchange()
        restarted.viewModel.applyHiddenExchange(today.id)
        #expect(restarted.viewModel.homeCardState.exchange == nil)
    }

    /// The note lies folded also while the partner's answer waits for this person's own.
    @Test func bringingWordsBackOpensNoAnswerThatIsStillLocked() async throws {
        let phone = try Phone(row: dailyQuestionRow(
            ownAnswerID: nil, ownAnsweredAt: nil, partnerAnswerID: UUID(),
            partnerAnsweredAt: TestDailyChallengeIDs.answerDate, canViewPartnerAnswer: false
        ))
        let today = try await phone.open()
        phone.viewModel.applyHiddenExchange(today.id)
        #expect(phone.viewModel.homeCardState.hiddenExchange == nil)

        phone.viewModel.showTodayExchange()
        #expect(phone.viewModel.homeCardState.exchange == nil)
        #expect(phone.viewModel.hiddenExchangeID == today.id)
    }

    @Test func signingOutForgetsWhatWasHidden() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        phone.viewModel.hideTodayExchange()
        #expect(await phone.waitUntilHidden(today.id))

        await phone.viewModel.configure(currentUserID: nil)
        await phone.cache.clearAll()
        #expect(phone.viewModel.hiddenExchangeID == nil)
        #expect(await phone.cache.hiddenExchange(ownerUserID: Self.me) == nil)

        let back = try phone.restarted()
        _ = try await back.open()
        #expect(back.since == .nothing)
    }

    /// Premium lapses and comes back the same day. The server remembers that the partner's answer was
    /// opened, so without the choice the words would stand on Us again.
    @Test(arguments: LocalPrivacyPurgeTests.everyPurgeScope)
    func hiddenWordsStayHiddenThroughALapseButNotTheEndOfTheCouple(scope: LocalPrivacyPurgeScope) async throws {
        let phone = try Phone()
        let today = try await phone.open()
        #expect(await phone.cache.saveSummaries(
            [phone.summary(of: phone.message("Tell me tonight", by: Self.partner, after: 60))], ownerUserID: Self.me
        ))
        phone.viewModel.hideTodayExchange()
        #expect(await phone.waitUntilHidden(today.id))

        // The launch that finds the lapse has read nothing of the chats yet.
        try await phone.purge(scope)
        #expect(try !phone.wordsOnDisk().contains("Tell me tonight"))
        let renewed = try phone.restarted()
        _ = try await renewed.open()
        let isLapse = scope == .relationshipAccessHidden
        #expect(renewed.viewModel.homeCardState.hiddenExchange == (isLapse ? .init(hasUnreadMessage: false) : nil))
        #expect((renewed.viewModel.homeCardState.exchange == nil) == isLapse)

        let tomorrow = try Phone(directory: phone.directory)
        _ = try await tomorrow.open()
        #expect(tomorrow.since == .nothing)

        // The couple ends while it is behind the paywall.
        try await phone.purge(.relationshipContentPurged(clearAccessSnapshot: true))
        let next = try phone.restarted()
        #expect(await next.cache.hiddenExchange(ownerUserID: Self.me) == nil)
    }

    @Test func theLineAboutHidingShowsOnTheFirstDayOnly() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        #expect(phone.viewModel.homeCardState.showsHidingTip)
        phone.viewModel.hidingTipShown()
        #expect(phone.viewModel.homeCardState.showsHidingTip)
        let cache = phone.cache
        #expect(await waitUntil { await cache.hidingTipExchange(ownerUserID: Self.me) == today.id })

        let laterToday = try phone.restarted()
        _ = try await laterToday.open()
        #expect(laterToday.viewModel.homeCardState.showsHidingTip)

        let tomorrow = try Phone(directory: phone.directory)
        _ = try await tomorrow.open()
        #expect(tomorrow.since == .nothing)
        #expect(!tomorrow.viewModel.homeCardState.showsHidingTip)

        await cache.clearAll()
        let signedInAgain = try phone.restarted()
        _ = try await signedInAgain.open()
        #expect(signedInAgain.viewModel.homeCardState.showsHidingTip)
    }

    @Test func theLineAboutHidingGoesWithTheWords() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        phone.viewModel.hidingTipShown()
        phone.viewModel.hideTodayExchange()
        #expect(!phone.viewModel.homeCardState.showsHidingTip)
        #expect(await phone.waitUntilHidden(today.id))

        let restarted = try phone.restarted()
        _ = try await restarted.open()
        #expect(restarted.viewModel.homeCardState.hiddenExchange != nil)
        #expect(!restarted.viewModel.homeCardState.showsHidingTip)
    }

    @Test func hidingMakesNoCallToTheServer() async throws {
        let phone = try Phone()
        let today = try await phone.open()
        let before = await phone.gateway.calls

        phone.viewModel.hideTodayExchange()
        #expect(await phone.waitUntilHidden(today.id))
        await phone.viewModel.refreshTodayChat()
        await phone.viewModel.readTodayChat()

        #expect(await phone.gateway.calls == before)
        let queued = try await phone.pending.readyOperations(ownerUserID: Self.me, limit: 10, now: .distantFuture)
        #expect(queued.isEmpty)
    }
}

extension DailyExchangeOnUsTests {
    /// One phone with both answers in and the partner's opened. Its chat cache is on disk, so a
    /// restart reads it again.
    @MainActor
    private struct Phone {
        let viewModel: DailyChallengeViewModel
        let gateway = CountingGateway()
        let cache: FileThreadChatCache
        let pending = InMemoryPendingSyncOperationRepository()
        let partnerAnswerID: UUID
        let directory: URL
        private let row: DailyQuestionRow
        private let chats: ThreadChatService

        init(row kept: DailyQuestionRow? = nil, directory: URL? = nil) throws {
            let ownAnswerID = kept?.ownAnswerID ?? UUID(), partnerAnswerID = kept?.partnerAnswerID ?? UUID()
            var row = kept ?? dailyQuestionRow(
                ownAnswerID: ownAnswerID, ownAnsweredAt: TestDailyChallengeIDs.answerDate.addingTimeInterval(-600),
                partnerAnswerID: partnerAnswerID, partnerAnsweredAt: TestDailyChallengeIDs.answerDate,
                canViewPartnerAnswer: true
            )
            // The server knows that the answer was opened, so the cached day alone could show it.
            row.partnerAnswerSeenAt = TestDailyChallengeIDs.answerDate
            self.row = row
            self.partnerAnswerID = partnerAnswerID
            self.directory = directory ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("DailyExchangeOnUs-\(UUID().uuidString)", isDirectory: true)
            cache = FileThreadChatCache(directoryURL: self.directory)
            chats = ThreadChatService(gateway: gateway, cache: cache, pendingOperationStore: pending)
            let today = Self.day(row, ownAnswerID: ownAnswerID, partnerAnswerID: partnerAnswerID)
            let days = LockedSnapshotCache()
            days.save(today, ownerUserID: DailyExchangeOnUsTests.me)
            let loaded = today.loadResult(
                currentUserID: DailyExchangeOnUsTests.me, locale: Locale(identifier: "en_US")
            )
            viewModel = DailyChallengeViewModel(
                service: RecordingDailyChallengeService(snapshots: [loaded.snapshot]),
                operationProvider: FixedDailyChallengeOperationProvider(),
                draftStore: InMemoryDailyChallengeDraftStore(),
                pendingOperationStore: pending, snapshotCache: days, chatService: chats
            )
        }

        private static func day(
            _ row: DailyQuestionRow, ownAnswerID: UUID, partnerAnswerID: UUID
        ) -> DailyChallengeRemoteSnapshotRow {
            DailyChallengeRemoteSnapshotRow(
                questions: [row],
                answerDetails: [
                    dailyAnswerDetail(answerID: ownAnswerID, isOwnAnswer: true, textBody: "Your coat in the hall."),
                    dailyAnswerDetail(
                        answerUserID: DailyExchangeOnUsTests.partner, answerID: partnerAnswerID, isOwnAnswer: false,
                        textBody: "You humming."
                    ),
                ],
                streak: nil,
                generatedAt: TestDailyChallengeIDs.answerDate, coupleDayID: row.coupleDayID, endsAt: row.endsAt
            )
        }

        /// The app starts again with what this phone kept.
        func restarted() throws -> Phone {
            try Phone(row: row, directory: directory)
        }

        /// What the app removes from this phone, in a launch of its own.
        func purge(_ scope: LocalPrivacyPurgeScope) async throws {
            let media = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: media) }
            let fixture = try LivePurgeFixture(
                widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: media,
                chats: FileThreadChatCache(directoryURL: directory)
            )
            #expect(await fixture.purger.purge(ownerUserID: DailyExchangeOnUsTests.me, scope: scope) == .completed)
        }

        func wordsOnDisk() throws -> String {
            let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
            return try (files?.allObjects as? [URL] ?? []).filter { !$0.hasDirectoryPath }
                .map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        }

        func open() async throws -> DailyChallengeQuestion {
            await viewModel.configure(participants: DailyChallengeParticipants(
                currentUserID: DailyExchangeOnUsTests.me, partnerUserID: DailyExchangeOnUsTests.partner,
                coupleID: TestDailyChallengeIDs.couple
            ))
            await viewModel.readTodayChat()
            return try #require(viewModel.snapshot.todayQuestion)
        }

        var since: DailyQuestionExchange.Since? { viewModel.homeCardState.exchange?.since }

        func message(_ body: String, by sender: UUID, after seconds: TimeInterval) -> ThreadChatMessage {
            ThreadChatMessage(
                id: UUID(), threadID: CountingGateway.threadID, subjectID: row.questionID, senderUserID: sender,
                body: body, createdAt: TestDailyChallengeIDs.answerDate.addingTimeInterval(seconds),
                clientOperationID: UUID(), delivery: .sent
            )
        }

        func summary(of message: ThreadChatMessage) -> ThreadChatSummary {
            ThreadChatSummary(
                threadID: CountingGateway.threadID, coupleID: TestDailyChallengeIDs.couple,
                subject: .question(row.questionID), createdAt: message.createdAt, updatedAt: message.createdAt,
                lastMessageID: message.id, lastMessageAt: message.createdAt,
                lastMessageSenderUserID: message.senderUserID, lastMessageBody: message.body
            )
        }

        /// The chat list's feed brings a message.
        func receive(_ message: ThreadChatMessage) {
            viewModel.applyThreadSummaries([summary(of: message)])
        }

        /// What the server says of the question before anyone reacts.
        var rounds: DailyQuestionChatRoundsRow {
            let day = Self.day(row, ownAnswerID: row.ownAnswerID ?? UUID(), partnerAnswerID: partnerAnswerID)
            return DailyQuestionChatRoundsRow(
                threadID: nil, questions: day.questions, answerDetails: day.answerDetails, reactions: []
            )
        }

        func waitUntilHidden(_ instanceID: UUID) async -> Bool {
            for _ in 0..<1_000 {
                if await cache.hiddenExchange(ownerUserID: DailyExchangeOnUsTests.me) == instanceID { return true }
                await Task.yield()
            }
            return false
        }
    }

    /// Takes reactions and counts every call. Its reads fail until `goOnline`, as they do on a slow
    /// connection, so nothing but the phone itself can bring a reaction back.
    private actor CountingGateway: ThreadChatGateway {
        static let threadID = UUID()
        private(set) var calls = 0
        private var rounds: DailyQuestionChatRoundsRow?

        /// The question's rounds can be read, with the reactions given so far.
        func goOnline(_ rounds: DailyQuestionChatRoundsRow) {
            self.rounds = rounds
        }

        func setReaction(on item: ThreadChatItemID, emoji: String?) async {
            calls += 1
            // Long enough for a read that doesn't wait for it to come first.
            if rounds != nil { try? await Task.sleep(for: .milliseconds(80)) }
            guard case let .answer(answerID) = item, let rounds else { return }
            self.rounds = DailyQuestionChatRoundsRow(
                threadID: rounds.threadID, questions: rounds.questions, answerDetails: rounds.answerDetails,
                reactions: emoji.map {
                    [DailyAnswerReaction(answerID: answerID, userID: TestDailyChallengeIDs.currentUser, emoji: $0)]
                } ?? []
            )
        }

        func loadThreadSummaryPage(after _: ThreadSummaryCursor?) throws -> ThreadSummaryPage { try refuse() }
        func loadMessages(
            threadID _: UUID, subjectID _: UUID, before _: ThreadChatMessageCursor?
        ) throws -> ThreadChatMessagePage { try refuse() }
        func loadRounds(coupleID _: UUID, questionID _: UUID) throws -> DailyQuestionChatRoundsRow {
            guard let rounds else { return try refuse() }
            calls += 1
            return rounds
        }
        func createThreadWithMessage(
            _: CreateChatThreadPayload, mediaAssetIDs _: [UUID], operation _: SyncClientOperation
        ) throws -> ThreadChatMessageResponse { try refuse() }
        func sendMessage(
            threadID _: UUID, payload _: SendChatMessagePayload, mediaAssetIDs _: [UUID],
            operation _: SyncClientOperation
        ) throws -> ThreadChatMessageResponse { try refuse() }
        func markThreadRead(threadID _: UUID, messageID _: UUID) { calls += 1 }
        func markAnswerSeen(instanceID _: UUID) { calls += 1 }

        private func refuse<Value>() throws -> Value {
            calls += 1
            throw URLError(.notConnectedToInternet)
        }
    }
}
