import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

@MainActor
struct DailyChallengeLiveTests {
    /// Each test gets its own verified pair. The current user reads with `alice`.
    let keys = LiveFeedKeys()
    let alice: PaeoniaEncryption
    let bob: PaeoniaEncryption
    let user: UUID
    let partner: UUID
    let couple: UUID
    let dayID = dailyFixedUUID("a1a1a1a1-0000-0000-0000-0000000000d1")

    init() throws {
        (alice, bob) = (keys.alice, keys.bob)
        let identity = try alice.requireIdentity()
        user = identity.userID
        partner = try bob.requireIdentity().userID
        couple = try #require(identity.coupleID)
    }

    /// The live service the app builds for this account, reading with this test's keys only.
    func liveService(_ transport: DailyPushTransport) -> LiveQueryService {
        LiveQueryService(transport: transport, encryption: alice)
    }

    /// What the server sends for `rows`, with each visible answer sealed by its author.
    /// `reader` seals the current user's answers.
    func sealed(_ rows: [DailyChallengeRemoteSnapshotRow], reader: PaeoniaEncryption? = nil) throws -> Data {
        try DailyAnswerSealer(authors: [user: reader ?? alice, partner: bob]).wire(rows)
    }

    /// `withheldPartnerAnswer` adds the partner's answer as the server sends it before the
    /// round is revealed: present, with none of its content.
    func row(
        dayID: UUID?,
        endsAt: Date?,
        ownAnswered: Bool = true,
        partnerAnswered: Bool = false,
        withheldPartnerAnswer: Bool = false,
        revealed: Bool = false,
        streak: Int = 0
    ) -> DailyChallengeRemoteSnapshotRow {
        let instanceID = dailyFixedUUID("a1a1a1a1-0000-0000-0000-0000000000e1")
        let ownAnswerID = dailyFixedUUID("a1a1a1a1-0000-0000-0000-0000000000f1")
        let partnerAnswerID = dailyFixedUUID("a1a1a1a1-0000-0000-0000-0000000000f2")
        let questions: [DailyQuestionRow] = dayID == nil ? [] : [
            dailyQuestionRow(
                coupleDayID: dayID ?? UUID(),
                instanceID: instanceID,
                ownAnswerID: ownAnswered ? ownAnswerID : nil,
                ownAnsweredAt: ownAnswered ? TestDailyChallengeIDs.answerDate : nil,
                partnerAnswerID: partnerAnswered ? partnerAnswerID : nil,
                partnerAnsweredAt: partnerAnswered ? TestDailyChallengeIDs.answerDate : nil,
                canViewPartnerAnswer: revealed
            ),
        ]
        // Both answers belong to the question's round, as the server returns them.
        func detail(_ author: UUID, _ answerID: UUID, own: Bool, _ text: String?) -> DailyAnswerDetailRow {
            DailyAnswerDetailRow(
                coupleDayID: dayID ?? UUID(), instanceID: instanceID, answerUserID: author, answerID: answerID,
                answeredAt: TestDailyChallengeIDs.answerDate, isOwnAnswer: own, canViewAnswer: text != nil,
                textBody: text, selectedUserID: nil, mediaAssetIDs: []
            )
        }
        let details: [DailyAnswerDetailRow] = revealed ? [
            detail(user, ownAnswerID, own: true, "A walk."),
            detail(partner, partnerAnswerID, own: false, "Dinner."),
        ] : withheldPartnerAnswer ? [detail(partner, partnerAnswerID, own: false, nil)] : []
        return DailyChallengeRemoteSnapshotRow(
            questions: questions,
            answerDetails: details,
            streak: CoupleStreakRow(
                currentCount: streak, longestCount: streak, lastQualifiedDate: nil,
                restoreAvailable: false, restorableCount: 0, restoreDeadline: nil
            ),
            generatedAt: Date(timeIntervalSince1970: 1_782_450_000),
            coupleDayID: dayID,
            endsAt: endsAt
        )
    }

    /// A view model whose one-shot load returns `today`, so a live result is the only change.
    func makeViewModel(
        cache: LockedSnapshotCache,
        today: DailyChallengeRemoteSnapshotRow
    ) -> (DailyChallengeViewModel, RecordingDailyChallengeService) {
        let loaded = today.loadResult(currentUserID: user, locale: Locale(identifier: "en_US"))
        let service = RecordingDailyChallengeService(snapshots: [loaded.snapshot], streak: loaded.streak)
        let viewModel = DailyChallengeViewModel(
            service: service,
            operationProvider: FixedDailyChallengeOperationProvider(),
            snapshotCache: cache
        )
        return (viewModel, service)
    }

    @Test func partnerAnswerRevealAndStreakAppearWithoutAReload() async throws {
        let endsAt = Date().addingTimeInterval(3_600)
        let cache = LockedSnapshotCache()
        let initial = row(dayID: dayID, endsAt: endsAt, partnerAnswered: false, streak: 2)
        cache.save(initial, ownerUserID: user)
        let (viewModel, service) = makeViewModel(cache: cache, today: initial)
        let transport = DailyPushTransport()
        let session = SyncSession(userID: user, activeCoupleID: couple)
        let feed = DailyChallengeLiveFeed(cache: cache, liveWrites: DailyChallengeLiveWriteClock())
        let live = liveService(transport)
        let task = Task { await feed.run(session: session, live: live) }

        await viewModel.configure(currentUserID: user)
        #expect(viewModel.snapshot.questions.first?.canViewPartnerAnswer == false)

        let answered = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true, revealed: true, streak: 3)
        let wire = try sealed([answered])
        let body = try #require(String(data: wire, encoding: .utf8))
        #expect(!body.contains("Dinner.") && !body.contains("A walk."))
        await transport.push(wire: wire, to: "daily:get_daily_challenge_snapshot")

        let revealed = await waitForDaily {
            viewModel.snapshot.questions.first?.canViewPartnerAnswer == true && viewModel.streak.currentCount == 3
        }
        #expect(revealed)
        // The partner's answer is opened on this phone, so the cache holds the text the partner wrote.
        #expect(cache.load(ownerUserID: user)?.answerDetails.map(\.textBody) == ["A walk.", "Dinner."])
        #expect(await service.loadCount == 1)
        #expect(transport.openedPaths.value == ["daily:get_daily_challenge_snapshot"])
        #expect(transport.openedArgs.value == [["p_couple_day_id": "\"\(dayID.uuidString.lowercased())\""]])
        task.cancel()
        await task.value
    }

    /// An encrypted account never accepts a plaintext answer from the server, and the feed
    /// keeps following the day, so the next sealed result still shows.
    @Test func aPlaintextPartnerAnswerIsRefusedAndTheNextSealedResultStillShows() async throws {
        let endsAt = Date().addingTimeInterval(3_600)
        let cache = LockedSnapshotCache()
        let initial = row(dayID: dayID, endsAt: endsAt, partnerAnswered: false, streak: 2)
        cache.save(initial, ownerUserID: user)
        let (viewModel, _) = makeViewModel(cache: cache, today: initial)
        let transport = DailyPushTransport()
        let feed = DailyChallengeLiveFeed(cache: cache, liveWrites: DailyChallengeLiveWriteClock())
        let live = liveService(transport)
        let session = SyncSession(userID: user, activeCoupleID: couple)
        let task = Task { await feed.run(session: session, live: live) }
        await viewModel.configure(currentUserID: user)

        let path = "daily:get_daily_challenge_snapshot"
        let downgrade = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true, revealed: true, streak: 4)
        try await transport.push([downgrade], to: path)
        let answered = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true, revealed: true, streak: 3)
        await transport.push(wire: try sealed([answered]), to: path)

        #expect(await waitForDaily {
            viewModel.snapshot.questions.first?.canViewPartnerAnswer == true && viewModel.streak.currentCount == 3
        })
        #expect(!cache.saved.value.contains { $0.streak?.currentCount == 4 })
        #expect(cache.load(ownerUserID: user)?.answerDetails.map(\.textBody) == ["A walk.", "Dinner."])
        task.cancel()
        await task.value
    }

    @Test func partnerStartingTheDayMovesTheFeedFromTodayToThatDay() async throws {
        let endsAt = Date().addingTimeInterval(3_600)
        let cache = LockedSnapshotCache()
        let (viewModel, _) = makeViewModel(cache: cache, today: row(dayID: nil, endsAt: nil))
        let transport = DailyPushTransport()
        let session = SyncSession(userID: user, activeCoupleID: couple)
        let feed = DailyChallengeLiveFeed(cache: cache, liveWrites: DailyChallengeLiveWriteClock())
        let live = liveService(transport)
        let task = Task { await feed.run(session: session, live: live) }
        await viewModel.configure(currentUserID: user)
        #expect(!viewModel.snapshot.hasAnyQuestions)

        try await transport.push([row(dayID: nil, endsAt: nil)], to: "daily:get_today_daily_challenge_snapshot")
        try await transport.push([row(dayID: dayID, endsAt: endsAt)], to: "daily:get_today_daily_challenge_snapshot")

        #expect(await waitForDaily { viewModel.snapshot.hasAnyQuestions })
        #expect(await waitUntil {
            transport.openedPaths.value == [
                "daily:get_today_daily_challenge_snapshot",
                "daily:get_daily_challenge_snapshot",
            ]
        })
        #expect(transport.openedArgs.value.first?["p_day_key"] != nil)
        task.cancel()
        await task.value
    }

    @Test func dayEndOpensANewTodaySubscriptionWithADifferentKey() async throws {
        let startOfTest = Date(timeIntervalSince1970: 1_800_000_000)
        let endsAt = startOfTest.addingTimeInterval(3_600)
        let clock = LockedBox(startOfTest)
        let dayEnded = LockedBox(false)
        let sleeps = LockedBox(0)
        let cache = LockedSnapshotCache()
        let initial = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true)
        cache.save(initial, ownerUserID: user)
        let (viewModel, _) = makeViewModel(cache: cache, today: initial)
        let transport = DailyPushTransport()
        let session = SyncSession(userID: user, activeCoupleID: couple)
        let feed = DailyChallengeLiveFeed(
            cache: cache, liveWrites: DailyChallengeLiveWriteClock(), now: { clock.value },
            sleep: { _ in
                // The first sleep is the wait for the day to end. Later ones wait for the renewal time.
                let isDayEndWait = sleeps.value == 0
                sleeps.mutate { $0 += 1 }
                if isDayEndWait {
                    _ = await waitUntil { dayEnded.value }
                    clock.mutate { $0 = endsAt.addingTimeInterval(1) }
                } else {
                    try await Task.sleep(for: .seconds(3_600))
                }
            }
        )
        let live = liveService(transport)
        let task = Task { await feed.run(session: session, live: live) }
        await viewModel.configure(currentUserID: user)
        #expect(viewModel.snapshot.hasAnyQuestions)

        // The old day is still on screen until its end passes.
        #expect(await waitUntil { transport.openedPaths.value == ["daily:get_daily_challenge_snapshot"] })
        dayEnded.mutate { $0 = true }
        #expect(await waitUntil { transport.openedPaths.value.count == 2 })
        #expect(transport.openedPaths.value.last == "daily:get_today_daily_challenge_snapshot")
        let key = try #require(transport.openedArgs.value.last?["p_day_key"])
        // Args arrive JSON encoded, so the string keeps its quotes.
        #expect(UUID(uuidString: key.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) != nil)

        // The new day has no couple day yet, and nothing starts one for the user.
        try await transport.push([row(dayID: nil, endsAt: nil)], to: "daily:get_today_daily_challenge_snapshot")
        #expect(await waitForDaily { !viewModel.snapshot.hasAnyQuestions })
        #expect(viewModel.homeCardState.kind == .noChallenge)
        #expect(transport.openedPaths.value.count == 2)
        task.cancel()
        await task.value
    }

    /// After a partner deleted their account, the server refused the daily query and the feed asked
    /// again every 20 to 50 ms. Right after pairing it also refuses until both phones have the
    /// couple's keys, so the feed waits and asks again. A refused day, such as one saved before a
    /// new pairing, goes straight to today's query instead.
    @Test(arguments: [false, true])
    func aRefusalWaitsBeforeAskingAgain(followsADay: Bool) async throws {
        let cache = LockedSnapshotCache()
        if followsADay {
            cache.save(row(dayID: dayID, endsAt: Date().addingTimeInterval(3_600)), ownerUserID: user)
        }
        let transport = DailyPushTransport()
        let feed = DailyChallengeLiveFeed(cache: cache, liveWrites: DailyChallengeLiveWriteClock())
        let live = liveService(transport)
        let session = SyncSession(userID: user, activeCoupleID: couple)
        let task = Task { await feed.run(session: session, live: live) }
        defer { task.cancel() }
        let path = followsADay ? Self.dayPath : Self.todayPath
        let started = ContinuousClock.now

        await transport.fail(
            PaeoniaConvexError.server(code: PaeoniaConvexError.accessDeniedCode, message: "refused"), to: path
        )

        #expect(await waitUntil { transport.openedPaths.value == [path, Self.todayPath] })
        // Today's query after a refused day opens at once. After a refused today it waits a second.
        #expect((ContinuousClock.now - started >= .seconds(1)) == !followsADay)
    }
}

// MARK: - Encrypted answers the feed must refuse or mark

extension DailyChallengeLiveTests {
    nonisolated static let dayPath = "daily:get_daily_challenge_snapshot"
    nonisolated static let todayPath = "daily:get_today_daily_challenge_snapshot"

    /// A feed following `dayID` that reads with `reader`, and a view model that loaded the cached `initial` once.
    nonisolated struct FollowedDay: Sendable {
        let cache: LockedSnapshotCache
        let transport: DailyPushTransport
        let viewModel: DailyChallengeViewModel
        let task: Task<Void, Never>

        func stop() async {
            task.cancel()
            await task.value
        }
    }

    func followDay(initial: DailyChallengeRemoteSnapshotRow, reader: PaeoniaEncryption? = nil) async -> FollowedDay {
        let cache = LockedSnapshotCache()
        cache.save(initial, ownerUserID: user)
        let (viewModel, _) = makeViewModel(cache: cache, today: initial)
        let transport = DailyPushTransport()
        let feed = DailyChallengeLiveFeed(cache: cache, liveWrites: DailyChallengeLiveWriteClock())
        let live = LiveQueryService(transport: transport, encryption: reader ?? alice)
        let session = SyncSession(userID: user, activeCoupleID: couple)
        let task = Task { await feed.run(session: session, live: live) }
        await viewModel.configure(currentUserID: user)
        return FollowedDay(cache: cache, transport: transport, viewModel: viewModel, task: task)
    }

    /// Each change a server could make to a sealed answer is refused before the cache, and the
    /// feed keeps following the day, so the next untouched result still shows.
    @Test(arguments: DailyAnswerTamper.allCases)
    func aTamperedAnswerIsRefusedAndTheNextSealedResultStillShows(_ tamper: DailyAnswerTamper) async throws {
        let endsAt = Date().addingTimeInterval(3_600)
        let day = await followDay(initial: row(dayID: dayID, endsAt: endsAt, streak: 2))

        let tampered = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true, revealed: true, streak: 4)
        let sealedTampered = try sealed([tampered])
        let wire = try tamper.apply(to: sealedTampered)
        #expect(wire != sealedTampered)
        await day.transport.push(wire: wire, to: Self.dayPath)
        let answered = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true, revealed: true, streak: 3)
        await day.transport.push(wire: try sealed([answered]), to: Self.dayPath)

        #expect(await waitForDaily {
            let shown = day.viewModel
            return shown.snapshot.questions.first?.canViewPartnerAnswer == true && shown.streak.currentCount == 3
        })
        #expect(!day.cache.saved.value.contains { $0.streak?.currentCount == 4 })
        #expect(day.cache.load(ownerUserID: user)?.answerDetails.map(\.textBody) == ["A walk.", "Dinner."])
        #expect(day.transport.openedPaths.value == [Self.dayPath])
        await day.stop()
    }

    /// The partner's answer, sealed under a relationship key this phone never received, shows as
    /// unavailable here. The user's own answer in the same round still opens.
    @Test func aPartnerAnswerUnderAMissingEarlierKeyShowsAsUnavailableHere() async throws {
        let reader = keys.aliceWithoutTheEarlierKey()
        let endsAt = Date().addingTimeInterval(3_600)
        let day = await followDay(initial: row(dayID: dayID, endsAt: endsAt, streak: 2), reader: reader)

        let answered = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true, revealed: true, streak: 3)
        await day.transport.push(wire: try sealed([answered], reader: reader), to: Self.dayPath)

        #expect(await waitForDaily { day.viewModel.snapshot.questions.first?.partnerAnswerDetail?.unreadable == true })
        let stored = try #require(day.cache.load(ownerUserID: user)?.answerDetails)
        #expect(stored.map(\.textBody) == ["A walk.", nil])
        #expect(stored.map(\.unreadable) == [nil, true])
        #expect(day.viewModel.snapshot.questions.first?.ownAnswerDetail?.textBody == "A walk.")
        await day.stop()
    }

    /// Before the user answers, the partner's answer arrives withheld: it counts as answered and
    /// carries no content. Once the round is revealed the partner's text shows live.
    @Test func aWithheldPartnerAnswerCarriesNoContentUntilTheRoundIsRevealed() async throws {
        let endsAt = Date().addingTimeInterval(3_600)
        let day = await followDay(initial: row(dayID: dayID, endsAt: endsAt, ownAnswered: false, streak: 2))

        let withheld = row(
            dayID: dayID, endsAt: endsAt, ownAnswered: false, partnerAnswered: true, withheldPartnerAnswer: true
        )
        await day.transport.push(wire: try sealed([withheld]), to: Self.dayPath)
        #expect(await waitForDaily { day.viewModel.snapshot.questions.first?.partnerAnswerDetail != nil })
        let question = try #require(day.viewModel.snapshot.questions.first)
        #expect(!question.canViewPartnerAnswer)
        #expect(question.partnerAnswerDetail?.canViewAnswer == false)
        #expect(question.partnerAnswerDetail?.textBody == nil)
        #expect(day.cache.load(ownerUserID: user)?.answerDetails.map(\.textBody) == [nil])

        let answered = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true, revealed: true, streak: 3)
        await day.transport.push(wire: try sealed([answered]), to: Self.dayPath)
        #expect(await waitForDaily {
            day.viewModel.snapshot.questions.first?.partnerAnswerDetail?.textBody == "Dinner."
        })
        await day.stop()
    }

    /// A lock ends the day's subscription, and nothing that arrives with or after it reaches the
    /// cache. After unlocking, the feed finds the day again and shows the partner's answer.
    @Test func aLockedReaderStoresNothingAndFindsTheDayAgainAfterUnlocking() async throws {
        let endsAt = Date().addingTimeInterval(3_600)
        let day = await followDay(initial: row(dayID: dayID, endsAt: endsAt, streak: 2))
        #expect(await waitUntil { day.transport.openedPaths.value == [Self.dayPath] })
        let answered = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true, revealed: true, streak: 3)
        let wire = try sealed([answered])

        alice.lock()
        await day.transport.push(wire: wire, to: Self.dayPath)
        #expect(await waitUntil { day.transport.openedPaths.value == [Self.dayPath, Self.todayPath] })
        keys.unlockAlice()
        // The today subscription opened while locked ends at its next result, unread.
        await day.transport.push(wire: wire, to: Self.todayPath)
        #expect(await waitUntil { day.transport.openedPaths.value.count == 3 })
        #expect(!day.cache.saved.value.contains { $0.streak?.currentCount == 3 })
        #expect(day.viewModel.snapshot.questions.first?.canViewPartnerAnswer == false)

        await day.transport.push(wire: wire, to: Self.todayPath)
        #expect(await waitForDaily {
            day.viewModel.snapshot.questions.first?.partnerAnswerDetail?.textBody == "Dinner."
        })
        #expect(await waitUntil { day.transport.openedPaths.value.last == Self.dayPath })
        await day.stop()
    }
}
