import Foundation
import Testing

@testable import PaeoniaApp

@MainActor
struct GameChatTimelineTests {
    private let coupleID = UUID()
    private let ownerID = UUID()
    private var subject: GameChatSubject { GameChatSubject(coupleID: coupleID, kind: .mindMeld) }

    @Test func resultReplySurvivesFirstSendOutboxAndWireEncoding() async throws {
        let fixture = ChatTestFixture()
        let service = fixture.makeService()
        let source = GameConversationSource.mindMeld(UUID())
        let operation = fixture.operationProvider.makeOperation()
        let queued = try await service.queueMessage(
            ownerUserID: ownerID, coupleID: coupleID,
            subject: .game(subject), threadID: nil, body: "That was close", attachments: nil,
            createThread: true, replyTo: .gameResult(source), operation: operation)
        #expect(queued.replyTo == .gameResult(source))
        let pending = try await fixture.pendingStore.inFlightOperations(
            ownerUserID: ownerID,
            kind: .createChatThreadWithMessage)
        let data = try #require(pending.first?.requestData)
        let payload = try JSONDecoder().decode(CreateChatThreadPayload.self, from: data)
        #expect(payload.replyToGameResultSource == source)
        let restored = await service.pendingMessages(
            ownerUserID: ownerID, coupleID: coupleID, subjectID: subject.id)
        #expect(restored.first?.replyTo == .gameResult(source))
        let request = CreateThreadMessageRequest(
            payload: payload, mediaAssetIDs: [], operation: operation)
        let json = try #require(
            JSONSerialization.jsonObject(with: PaeoniaConvexClient.encoder.encode(request))
                as? [String: Any])
        #expect(json["p_game_kind"] as? String == "mind_meld")
        #expect(json["p_source"] == nil)
        let reply = try #require(json["p_reply_to_game_result_source"] as? [String: Any])
        #expect((reply["id"] as? String)?.lowercased() == source.id.uuidString.lowercased())
        #expect(ThreadChatItemID.gameResult(source).reactionTarget == nil)
        let send = SendThreadMessageRequest(
            threadID: UUID(), body: "Again", mediaAssetIDs: [],
            replyTo: .gameResult(source), operation: operation)
        let sentJSON = try #require(
            JSONSerialization.jsonObject(with: PaeoniaConvexClient.encoder.encode(send))
                as? [String: Any])
        #expect(sentJSON["p_reply_to_game_result_source"] != nil)
        #expect(sentJSON["p_reply_to_message_id"] == nil)
        #expect(sentJSON["p_reply_to_answer_id"] == nil)
    }

    @Test func searchReachesAMessageBeyondAPageOfOnlyGameResults() async {
        let fixture = ChatTestFixture()
        let target = message(at: Date(timeIntervalSince1970: 10))
        func page(_ result: GameChatResultReference) -> GameChatTimeline {
            GameChatTimeline(
                threadID: target.threadID, messages: [], results: [result], hasMore: true,
                nextBefore: .init(at: result.finishedAt, itemKind: "result", key: result.key))
        }
        await fixture.gateway.setGameTimelinePages([
            page(result(at: 30)), page(result(at: 20)),
            GameChatTimeline(threadID: target.threadID, messages: [target], results: [], hasMore: false),
        ])
        let model = ThreadChatViewModel(
            subject: .game(subject), coupleID: coupleID,
            participants: .init(currentUserID: ownerID, partnerDisplayName: "Robin"), service: fixture.makeService())
        await model.load()
        #expect(await model.bringBack(.message(target.id)))
    }

    @Test func timelineOrdersTiesAndContinuesAcrossAResultOnlyPage() throws {
        let at = Date(timeIntervalSince1970: 100)
        let message = message(at: at)
        let source = GameConversationSource.mindMeld(UUID())
        let reference = GameChatResultReference(source: source, finishedAt: at, key: "0000000000000007")
        let resultPage = GameChatTimeline(
            messages: [], results: [reference], hasMore: true,
            nextBefore: .init(at: at, itemKind: "result", key: reference.key))
        let messagePage = GameChatTimeline(messages: [message], results: [], hasMore: false)
        let timeline = resultPage.merging(messagePage, older: true)
        #expect(timeline.messages == [message])
        #expect(timeline.results == [reference])
        #expect(!timeline.hasMore)
        let projection = ThreadChatProjection.make(
            input: .init(
                rounds: [], messages: timeline.messages, currentUserID: ownerID, partnerName: "Robin",
                youName: "You",
                gameResults: [
                    .init(reference: reference, result: nil, isExpanded: false, loadState: .loading)
                ]))
        #expect(
            projection.rowIDs == [
                ThreadChatProjection.rowID(for: message),
                ThreadChatProjection.gameResultRowID(reference.id),
            ])
    }

    @Test func refreshingRemovesDeletedResultsAndDisjointPagesDoNotLeaveAGap() {
        let old = result(at: 10)
        let newest = result(at: 20)
        let cached = GameChatTimeline(
            messages: [], results: [old, newest], hasMore: true,
            nextBefore: .init(at: old.finishedAt, itemKind: "result", key: old.key))
        let refreshed = cached.merging(
            .init(messages: [], results: [old], hasMore: false), older: false)
        #expect(refreshed.results == [old])
        let distant = result(at: 200)
        let disjoint = cached.merging(
            .init(
                messages: [], results: [distant], hasMore: true,
                nextBefore: .init(at: distant.finishedAt, itemKind: "result", key: distant.key)),
            older: false)
        #expect(disjoint.results == [distant])
        #expect(disjoint.nextBefore?.at == distant.finishedAt)
    }

    @Test func anOlderResultOutsideANewPageIsNotAConfirmedDeletion() {
        let old = result(at: 10)
        let newest = result(at: 200)
        let page = GameChatTimeline(
            messages: [], results: [newest], hasMore: true,
            nextBefore: .init(at: newest.finishedAt, itemKind: "result", key: newest.key))
        #expect(!page.confirmsRemoval(of: old))
        #expect(!page.confirmsRemoval(of: newest))
        #expect(GameChatTimeline.empty.confirmsRemoval(of: old))
    }

    @Test func aLiveRemovalClearsCachedDetailsAndKeepsUnrelatedMessages() async throws {
        let fixture = ChatTestFixture()
        let service = fixture.makeService()
        let source = GameConversationSource.mindMeld(UUID())
        let result = GameConversationResult.mindMeld(
            RemoteMindMeldHistoryGame(
                id: source.id, gameNumber: 1, state: .melded, endReason: nil, endedByUserID: nil,
                createdAt: .distantPast, endedAt: .distantPast, meldNumber: 1, rounds: []))
        await service.keepGameResult(result, ownerUserID: ownerID, source: source)
        let message = fixture.remoteMessage(body: "Keep this conversation")
        await fixture.cache.saveMessages([message], ownerUserID: ownerID, subjectID: subject.id)
        await fixture.gateway.setGameResultUpdates([nil])
        for await _ in service.liveGameResultUpdates(ownerUserID: ownerID, coupleID: coupleID, source: source) {
            break
        }
        #expect(await service.cachedGameResult(ownerUserID: ownerID, source: source) == nil)
        #expect(await service.cachedMessages(ownerUserID: ownerID, subjectID: subject.id) == [message])
    }

    @Test func takingAMessageBackAlsoClearsTheGameTimelineSearchReads() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let sent = message(at: Date(timeIntervalSince1970: 20))
        let timeline = GameChatTimeline(messages: [sent], results: [result(at: 10)], hasMore: false)
        let generation = await cache.purgeGeneration()
        await cache.saveGameTimeline(
            timeline, ownerUserID: ownerID, subjectID: subject.id, older: false, unlessPurgedSince: generation)
        await cache.markDeletedInAnyChat(ownerUserID: ownerID, messageID: sent.id, at: .now)
        let reopened = FileThreadChatCache(directoryURL: directory)
        let saved = try #require(await reopened.gameTimeline(ownerUserID: ownerID, subjectID: subject.id))
        #expect(saved.results == timeline.results)
        #expect(saved.messages.first?.isDeleted == true)
        #expect(saved.messages.first?.body.isEmpty == true)
        #expect(await reopened.messages(ownerUserID: ownerID, subjectID: subject.id) == saved.messages)
    }

    @Test func timelineAndResultRepliesPersistByOwnerAndCannotReturnAfterPurge() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let reference = result(at: 10)
        var sent = message(at: Date(timeIntervalSince1970: 20))
        sent.replyTo = .gameResult(reference.source)
        let timeline = GameChatTimeline(
            messages: [sent], results: [reference], hasMore: true,
            nextBefore: .init(at: reference.finishedAt, itemKind: "result", key: reference.key))
        let generation = await cache.purgeGeneration()
        #expect(
            await cache.saveGameTimeline(
                timeline, ownerUserID: ownerID, subjectID: subject.id,
                older: false, unlessPurgedSince: generation))
        let reopened = FileThreadChatCache(directoryURL: directory)
        #expect(await reopened.gameTimeline(ownerUserID: ownerID, subjectID: subject.id) == timeline)
        #expect(await reopened.gameTimeline(ownerUserID: UUID(), subjectID: subject.id) == nil)
        await cache.clearAll()
        #expect(
            await cache.saveGameTimeline(
                timeline, ownerUserID: ownerID, subjectID: subject.id,
                older: false, unlessPurgedSince: generation) == false)
        #expect(await cache.gameTimeline(ownerUserID: ownerID, subjectID: subject.id) == nil)
    }

    /// Results open only when the person opens one, so nothing grows in after the chat appears.
    @Test func resultsStartCollapsedAndStayOpenOnceOpened() async {
        let fixture = ChatTestFixture()
        let service = fixture.makeService()
        let older = result(at: 10)
        let latest = result(at: 40)
        let generation = await fixture.cache.purgeGeneration()
        await fixture.cache.saveGameTimeline(
            .init(messages: [message(at: Date(timeIntervalSince1970: 20))], results: [older, latest], hasMore: false),
            ownerUserID: ownerID, subjectID: subject.id, older: false, unlessPurgedSince: generation)
        let model = ThreadChatViewModel(
            subject: .game(subject), coupleID: coupleID,
            participants: .init(currentUserID: ownerID, partnerDisplayName: "Robin"), service: service)
        await model.prepare()
        #expect(model.gameResultCards.allSatisfy { !$0.isExpanded })
        model.toggleGameResult(older)
        await model.prepare()
        #expect(model.gameResultCards.filter(\.isExpanded).map(\.reference.id) == [older.id])
        model.toggleGameResult(older)
        #expect(model.gameResultCards.allSatisfy { !$0.isExpanded })
    }
}

extension GameChatTimelineTests {
    @Test func resultsNextToEachOtherFoldIntoRunsThatAMessageEnds() {
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let first = result(at: day, hour: 10, minute: 0)
        let second = result(at: day, hour: 10, minute: 5)
        let between = message(at: day.addingTimeInterval(10 * 3_600 + 10 * 60))
        let third = result(at: day, hour: 10, minute: 15)
        let fourth = result(at: day, hour: 10, minute: 20)
        let last = message(at: day.addingTimeInterval(10 * 3_600 + 25 * 60))
        let lone = result(at: day, hour: 10, minute: 30)
        let projection = gameProjection(
            messages: [between, last], results: [first, second, third, fourth, lone])
        #expect(
            projection.rowIDs == [
                ThreadChatProjection.gameRunRowID(first.id),
                ThreadChatProjection.rowID(for: between),
                ThreadChatProjection.gameRunRowID(third.id),
                ThreadChatProjection.rowID(for: last),
                ThreadChatProjection.gameResultRowID(lone.id),
            ])
        #expect(runResultIDs(projection, first) == [first.id, second.id])
        #expect(runResultIDs(projection, third) == [third.id, fourth.id])
    }

    @Test func aRunEndsWhereANewDayBegins() throws {
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let nextDay = try #require(Calendar.current.date(byAdding: .day, value: 1, to: day))
        let late = result(at: day, hour: 23, minute: 0)
        let later = result(at: day, hour: 23, minute: 50)
        let afterMidnight = result(at: nextDay, hour: 0, minute: 10)
        let projection = gameProjection(messages: [], results: [late, later, afterMidnight])
        #expect(
            projection.rowIDs == [
                ThreadChatProjection.gameRunRowID(late.id),
                ThreadChatProjection.gameResultRowID(afterMidnight.id),
            ])
        #expect(runResultIDs(projection, late) == [late.id, later.id])
    }

    /// An opened run lists its games, and a game opened inside it keeps the run open.
    @Test func anOpenRunListsItsGamesInOrder() {
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let first = result(at: day, hour: 9, minute: 0)
        let second = result(at: day, hour: 9, minute: 4)
        let expectedIDs = [
            ThreadChatProjection.gameRunRowID(first.id),
            ThreadChatProjection.gameResultRowID(first.id),
            ThreadChatProjection.gameResultRowID(second.id),
        ]
        let openedRun = gameProjection(messages: [], results: [first, second], expandedRunIDs: [first.id])
        #expect(openedRun.rowIDs == expectedIDs)
        let openedGame = gameProjection(messages: [], results: [first, second], expandedResultIDs: [second.id])
        #expect(openedGame.rowIDs == expectedIDs)
    }

    @Test func tiedScoresStayWithTheirHeadingsWhenOnlyOneHasLoaded() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let message = message(at: at)
        let first = GameChatResultReference(source: .mindMeld(UUID()), finishedAt: at, key: "a")
        let second = GameChatResultReference(source: .mindMeld(UUID()), finishedAt: at, key: "b")
        let result = GameConversationResult.mindMeld(
            RemoteMindMeldHistoryGame(
                id: first.id, gameNumber: 1, state: .melded, endReason: nil, endedByUserID: nil,
                createdAt: at, endedAt: at, meldNumber: 1, rounds: []))
        let projection = ThreadChatProjection.make(input: .init(
            rounds: [], messages: [message], currentUserID: ownerID, partnerName: "Robin", youName: "You",
            gameResults: [
                .init(reference: second, result: nil, isExpanded: true, loadState: .loading),
                .init(reference: first, result: result, isExpanded: true, loadState: .loading),
            ]))
        let firstHeading = ThreadChatProjection.gameResultRowID(first.id)
        #expect(projection.rowIDs == [
            ThreadChatProjection.rowID(for: message),
            ThreadChatProjection.gameRunRowID(first.id),
            firstHeading,
            ThreadChatProjection.gameDetailsRowID(for: firstHeading),
            ThreadChatProjection.gameResultRowID(second.id),
        ])
    }

    private func gameProjection(
        messages: [ThreadChatMessage],
        results: [GameChatResultReference],
        expandedRunIDs: Set<UUID> = [],
        expandedResultIDs: Set<UUID> = []
    ) -> ThreadChatProjection {
        ThreadChatProjection.make(
            input: .init(
                rounds: [], messages: messages, currentUserID: ownerID, partnerName: "Robin", youName: "You",
                gameResults: results.map {
                    .init(
                        reference: $0, result: nil, isExpanded: expandedResultIDs.contains($0.id),
                        loadState: .loading)
                },
                expandedGameRunIDs: expandedRunIDs))
    }

    private func runResultIDs(_ projection: ThreadChatProjection, _ oldest: GameChatResultReference) -> [UUID]? {
        guard case let .gameResultRun(run)? = projection.rowsByID[ThreadChatProjection.gameRunRowID(oldest.id)]?.kind
        else { return nil }
        return run.results.map(\.reference.id)
    }

    private func result(at day: Date, hour: Int, minute: Int) -> GameChatResultReference {
        let source = GameConversationSource.mindMeld(UUID())
        return .init(
            source: source, finishedAt: day.addingTimeInterval(TimeInterval(hour * 3_600 + minute * 60)),
            key: source.id.uuidString.lowercased())
    }

    private func result(at time: TimeInterval) -> GameChatResultReference {
        let source = GameConversationSource.mindMeld(UUID())
        return .init(
            source: source, finishedAt: Date(timeIntervalSince1970: time),
            key: source.id.uuidString.lowercased())
    }

    private func message(at date: Date) -> ThreadChatMessage {
        ThreadChatMessage(
            id: UUID(), threadID: UUID(), subjectID: subject.id, senderUserID: ownerID,
            body: "Hello", createdAt: date, clientOperationID: nil, delivery: .sent)
    }
}
