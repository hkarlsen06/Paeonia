import Foundation

nonisolated struct DailyChallengeLoadResult: Equatable, Sendable {
    let snapshot: DailyChallengeSnapshot
    let streak: CoupleStreak
}

protocol DailyChallengeServicing: Actor {
    func loadToday(currentUserID: UUID) async throws -> DailyChallengeLoadResult
    func startToday(currentUserID: UUID, operation: SyncClientOperation) async throws -> DailyChallengeLoadResult
    /// Every daily question the current user has answered, across all days, as a flat
    /// chronological list. The caller groups it by day for the history overview.
    func loadHistory(currentUserID: UUID) async throws -> [DailyChallengeQuestion]
    func loadStreak() async throws -> CoupleStreak
    func shuffleQuestion(
        currentUserID: UUID,
        operation: SyncClientOperation
    ) async throws -> DailyChallengeLoadResult
    /// Tells the server whether this phone has unsent work on a daily question. While
    /// one partner has some, the other can't skip it.
    func reportDraft(instanceID: UUID, hasDraft: Bool) async throws
}

extension DailyChallengeServicing {
    /// Services with no server behind them, such as previews and test doubles, have
    /// no partner to tell.
    func reportDraft(instanceID _: UUID, hasDraft _: Bool) {}
}

protocol DailyChallengeGateway: Actor {
    func loadTodaySnapshot() async throws -> DailyChallengeRemoteSnapshotRow
    /// The snapshot of one couple day, or nil when the server doesn't give this person that day.
    func loadSnapshot(coupleDayID: UUID) async throws -> DailyChallengeRemoteSnapshotRow?
    func startDailyChallenge(operation: SyncClientOperation) async throws -> DailyChallengeRemoteSnapshotRow
    func loadHistoryQuestions() async throws -> [DailyQuestionRow]
    func loadHistoryAnswerDetails() async throws -> [DailyAnswerDetailRow]
    func loadCoupleStreak() async throws -> CoupleStreak
    func submitAnswer(
        instanceID: UUID,
        answerID: UUID,
        payload: DailyAnswerPayload,
        operation: SyncClientOperation
    ) async throws -> UUID
    func shuffleQuestion(operation: SyncClientOperation) async throws -> DailyChallengeRemoteSnapshotRow
    /// Answers a topic question. The server starts the couple's instance of the
    /// question when nobody has answered it yet.
    func submitTopicAnswer(
        questionID: UUID,
        instanceID: UUID,
        answerID: UUID,
        payload: DailyAnswerPayload,
        operation: SyncClientOperation
    ) async throws
    func setDailyDraft(instanceID: UUID, hasDraft: Bool) async throws
}

extension DailyChallengeGateway {
    /// Test gateways only know today.
    func loadSnapshot(coupleDayID _: UUID) -> DailyChallengeRemoteSnapshotRow? { nil }

    /// Test gateways have no partner to tell.
    func setDailyDraft(instanceID _: UUID, hasDraft _: Bool) {}

    /// Gateways that only serve the daily questions, such as test doubles, never send
    /// topic answers.
    func submitTopicAnswer(
        questionID _: UUID,
        instanceID _: UUID,
        answerID _: UUID,
        payload _: DailyAnswerPayload,
        operation _: SyncClientOperation
    ) throws {
        throw DailyChallengeServiceUnavailableError()
    }
}

actor DailyChallengeService: DailyChallengeServicing {
    private let gateway: any DailyChallengeGateway
    private let locale: Locale
    /// Injected so tests can supply an in-memory stand-in; the live path uses
    /// `FileDailyChallengeSnapshotCache.live()` by default. The cache is an
    /// implementation detail of the live service — it is not part of the
    /// `DailyChallengeServicing` protocol, which stays unchanged.
    private let cache: any DailyChallengeSnapshotCaching
    private let liveWrites: DailyChallengeLiveWriteClock

    init(
        gateway: any DailyChallengeGateway,
        locale: Locale = .current,
        cache: (any DailyChallengeSnapshotCaching)? = nil,
        liveWrites: DailyChallengeLiveWriteClock = .shared
    ) {
        self.gateway = gateway
        self.locale = locale
        self.cache = cache ?? FileDailyChallengeSnapshotCache.live()
        self.liveWrites = liveWrites
    }

    static func live() throws -> DailyChallengeService {
        let client = try PaeoniaConvexClientProvider.shared.client()
        return DailyChallengeService(
            gateway: LiveDailyChallengeGateway(client: client)
        )
    }

    func loadToday(currentUserID: UUID) async throws -> DailyChallengeLoadResult {
        let liveWritesBefore = liveWrites.count(ownerUserID: currentUserID)
        let remote = try await loadCurrentSnapshot(currentUserID: currentUserID)
        // Persist the raw row so the view model can seed itself on the next cold
        // launch before this network call returns. A newer live result wins.
        return makeResult(
            currentUserID: currentUserID,
            remote: liveWrites.saveResponse(
                remote,
                ownerUserID: currentUserID,
                since: liveWritesBefore,
                cache: cache
            )
        )
    }

    /// Asks for the couple day the phone knows with the live feed's own query and arguments, so the
    /// server runs it once for both. Close to the day's end it asks for today by the server's clock,
    /// which also covers a phone whose clock is up to an hour slow.
    private func loadCurrentSnapshot(currentUserID: UUID) async throws -> DailyChallengeRemoteSnapshotRow {
        let soon = Date().addingTimeInterval(3_600)
        if let cached = cache.load(ownerUserID: currentUserID),
           let dayID = cached.coupleDayID, let cachedEnd = cached.endsAt, cachedEnd > soon,
           let day = try await gateway.loadSnapshot(coupleDayID: dayID),
           let endsAt = day.endsAt, endsAt > soon {
            return day
        }
        return try await gateway.loadTodaySnapshot()
    }

    func startToday(
        currentUserID: UUID,
        operation: SyncClientOperation
    ) async throws -> DailyChallengeLoadResult {
        let liveWritesBefore = liveWrites.count(ownerUserID: currentUserID)
        let remote = try await gateway.startDailyChallenge(operation: operation)
        return makeResult(
            currentUserID: currentUserID,
            remote: liveWrites.saveResponse(
                remote,
                ownerUserID: currentUserID,
                since: liveWritesBefore,
                cache: cache
            )
        )
    }

    /// Reads the couple's full answered-question history in two parallel calls — the
    /// question rows and the answer details — then merges them into domain questions
    /// the same way today's snapshot does. The backend only returns instances the
    /// viewer has answered, so every row carries the viewer's own answer.
    func loadHistory(currentUserID: UUID) async throws -> [DailyChallengeQuestion] {
        async let rowsTask = gateway.loadHistoryQuestions()
        async let detailsTask = gateway.loadHistoryAnswerDetails()
        let rows = try await rowsTask
        let answerDetails = try await detailsTask
        return DailyChallengeQuestion.list(
            rows: rows,
            answerDetails: answerDetails,
            locale: locale
        )
    }

    func loadStreak() async throws -> CoupleStreak {
        try await gateway.loadCoupleStreak()
    }

    func shuffleQuestion(
        currentUserID: UUID,
        operation: SyncClientOperation
    ) async throws -> DailyChallengeLoadResult {
        let liveWritesBefore = liveWrites.count(ownerUserID: currentUserID)
        let remote: DailyChallengeRemoteSnapshotRow
        do {
            remote = try await gateway.shuffleQuestion(operation: operation)
        } catch {
            // The backend caps each person at a few swaps per day, and refuses a
            // question the partner is answering or has answered. Those get typed
            // errors so the UI can say what happened instead of a generic failure.
            let description = String(describing: error)
            if description.contains("daily shuffle limit reached") {
                throw DailyChallengeShuffleLimitError()
            }
            if description.contains("partner is answering this daily question")
                || description.contains("answered daily questions cannot be shuffled") {
                throw DailyChallengePartnerAnsweringError()
            }
            throw error
        }
        return makeResult(
            currentUserID: currentUserID,
            remote: liveWrites.saveResponse(
                remote,
                ownerUserID: currentUserID,
                since: liveWritesBefore,
                cache: cache
            )
        )
    }

    func reportDraft(instanceID: UUID, hasDraft: Bool) async throws {
        try await gateway.setDailyDraft(instanceID: instanceID, hasDraft: hasDraft)
    }

    private func makeResult(
        currentUserID: UUID,
        remote: DailyChallengeRemoteSnapshotRow
    ) -> DailyChallengeLoadResult {
        // Delegates to the shared helper on the row itself so the row→domain
        // mapping is defined in exactly one place (DailyChallengeRemoteRows.swift).
        remote.loadResult(currentUserID: currentUserID, locale: locale)
    }
}

actor LiveDailyChallengeGateway: DailyChallengeGateway {
    private let client: PaeoniaConvexClient

    init(client: PaeoniaConvexClient) {
        self.client = client
    }

    func loadTodaySnapshot() async throws -> DailyChallengeRemoteSnapshotRow {
        // A query since the backend moved it off the mutation path. The server
        // ignores `p_day_key`, but each key is a separate cached query. The couple's
        // day ends at the westmost partner's midnight, not this phone's, so a key per
        // local date could still be served a result from before the couple's day
        // ended. A fresh key per load is never served a stale result.
        let rows: [DailyChallengeRemoteSnapshotRow] = try await client.query(
            "daily:get_today_daily_challenge_snapshot",
            args: DailyChallengeTodayRequest(dayKey: UUID().uuidString.lowercased())
        )
        return Self.firstOrEmpty(rows)
    }

    func loadSnapshot(coupleDayID: UUID) async throws -> DailyChallengeRemoteSnapshotRow? {
        do {
            let rows: [DailyChallengeRemoteSnapshotRow] = try await client.query(
                "daily:get_daily_challenge_snapshot",
                args: DailyChallengeDayRequest(coupleDayID: coupleDayID.uuidString.lowercased())
            )
            return rows.first
        } catch PaeoniaConvexError.server {
            // The day is not this couple's, such as one saved before a new pairing.
            return nil
        }
    }

    private static func firstOrEmpty(_ rows: [DailyChallengeRemoteSnapshotRow]) -> DailyChallengeRemoteSnapshotRow {
        rows.first ?? DailyChallengeRemoteSnapshotRow(
            questions: [],
            answerDetails: [],
            streak: nil,
            generatedAt: Date()
        )
    }

    func startDailyChallenge(operation: SyncClientOperation) async throws -> DailyChallengeRemoteSnapshotRow {
        try await snapshotMutation(
            "daily:start_daily_challenge_snapshot",
            args: DailyChallengeClientOperationRequest(operation: operation)
        )
    }

    private func snapshotMutation(
        _ path: String,
        args: some Encodable & Sendable
    ) async throws -> DailyChallengeRemoteSnapshotRow {
        let rows: [DailyChallengeRemoteSnapshotRow] = try await client.mutation(path, args: args)
        return Self.firstOrEmpty(rows)
    }

    func loadHistoryQuestions() async throws -> [DailyQuestionRow] {
        let rows: [DailyQuestionRow] = try await allHistoryPages("daily:get_daily_questions_history")
        // Pages go by this person's own answers, and a row's day is when the exchange finished,
        // so a later page can hold a later day. Newest day first, keeping the server's order within a day.
        return rows.enumerated()
            .sorted { ($0.element.effectiveLocalDate ?? $0.element.localDate, $1.offset)
                > ($1.element.effectiveLocalDate ?? $1.element.localDate, $0.offset) }
            .map(\.element)
    }

    func loadHistoryAnswerDetails() async throws -> [DailyAnswerDetailRow] {
        try await allHistoryPages("daily:get_daily_answer_history_details")
    }

    /// Every page of a history read. The server reads a bounded page and names where the next starts.
    private func allHistoryPages<Row: Decodable & Sendable>(_ path: String) async throws -> [Row] {
        var rows: [Row] = []
        var before: String?
        repeat {
            let request = DailyHistoryPageRequest(before: before)
            let page: DailyHistoryPage<Row> = try await client.query(path, args: request)
            rows.append(contentsOf: page.rows)
            before = page.nextBefore
        } while before != nil
        return rows
    }

    func loadCoupleStreak() async throws -> CoupleStreak {
        let rows: [CoupleStreakRow] = try await client.query(
            "streaks:get_couple_streak",
            args: DailyChallengeTodayRequest(dayKey: UUID().uuidString.lowercased())
        )
        return rows.first?.streak ?? .none
    }

    func submitAnswer(
        instanceID: UUID,
        answerID: UUID,
        payload: DailyAnswerPayload,
        operation: SyncClientOperation
    ) async throws -> UUID {
        try await client.mutation(
            "daily:submit_daily_answer",
            args: SubmitDailyAnswerRequest(
                instanceID: instanceID,
                answerID: answerID,
                payload: payload,
                operation: operation
            )
        )
    }

    func submitTopicAnswer(
        questionID: UUID,
        instanceID: UUID,
        answerID: UUID,
        payload: DailyAnswerPayload,
        operation: SyncClientOperation
    ) async throws {
        let _: SubmitTopicAnswerResult = try await client.mutation(
            "topics:submit_topic_answer",
            args: SubmitTopicAnswerRequest(
                questionID: questionID,
                instanceID: instanceID,
                answerID: answerID,
                payload: payload,
                operation: operation
            )
        )
    }

    func shuffleQuestion(operation: SyncClientOperation) async throws -> DailyChallengeRemoteSnapshotRow {
        try await snapshotMutation(
            "daily:shuffle_daily_question_snapshot",
            args: ShuffleDailyQuestionRequest(operation: operation)
        )
    }

    func setDailyDraft(instanceID: UUID, hasDraft: Bool) async throws {
        try await client.mutation(
            "daily:set_daily_draft",
            args: SetDailyDraftRequest(instanceID: instanceID, hasDraft: hasDraft)
        )
    }
}

nonisolated enum DailyChallengeServiceFactory {
    static func makeDefault() -> any DailyChallengeServicing {
        guard let service = try? DailyChallengeService.live() else {
            return EmptyDailyChallengeService()
        }
        return service
    }
}

private actor EmptyDailyChallengeService: DailyChallengeServicing {
    func loadToday(currentUserID: UUID) throws -> DailyChallengeLoadResult {
        DailyChallengeLoadResult(snapshot: .empty(currentUserID: currentUserID), streak: .none)
    }

    func startToday(
        currentUserID: UUID,
        operation _: SyncClientOperation
    ) throws -> DailyChallengeLoadResult {
        DailyChallengeLoadResult(snapshot: .empty(currentUserID: currentUserID), streak: .none)
    }

    func loadHistory(currentUserID _: UUID) throws -> [DailyChallengeQuestion] {
        []
    }

    func loadStreak() throws -> CoupleStreak {
        .none
    }

    func shuffleQuestion(
        currentUserID: UUID,
        operation _: SyncClientOperation
    ) throws -> DailyChallengeLoadResult {
        DailyChallengeLoadResult(snapshot: .empty(currentUserID: currentUserID), streak: .none)
    }
}

nonisolated struct DailyChallengeServiceUnavailableError: Error, Equatable, Sendable {}

/// Raised when the backend rejects a question swap because the user has already
/// used all of today's swaps. The view model maps this to a friendly message.
nonisolated struct DailyChallengeShuffleLimitError: Error, Equatable, Sendable {}

/// Raised when the backend refuses a skip because the partner is answering the
/// question or has answered it.
nonisolated struct DailyChallengePartnerAnsweringError: Error, Equatable, Sendable {}
