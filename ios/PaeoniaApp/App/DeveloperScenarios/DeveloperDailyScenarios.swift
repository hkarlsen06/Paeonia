#if DEBUG
  import SwiftUI

  actor DeveloperDailyChallengeService: DailyChallengeServicing {
    enum Mode {
      case unanswered
      case homeLaunch
      /// Like `homeLaunch`, but both partners have answered today's question.
      case homeLaunchAnswered
      case partial
      case revealed
      case empty
      case loading
      case failing
      case offline
      /// Like `unanswered`, but the partner answers today's question just as the user's
      /// answer lands, so the phone hears of both at once.
      case partnerAnswersMeanwhile
      /// Like `unanswered`, but the partner has unsent work on today's question, so Skip is off.
      case partnerWriting
      /// Like `unanswered`, but the streak broke yesterday and today is its free save day.
      case streakSaveDay
      /// Like `unanswered`, but the partners are together today, so the streak rests.
      case together
      /// Like `unanswered`, but a visit ended yesterday, so the streak needs both partners by tonight.
      case dayAfterVisit

      static func mode(for scenario: DeveloperScenario) -> Mode {
        switch scenario {
        case .streakSaveHome: .streakSaveDay
        case .visitTogether: .together
        case .visitEndedYesterday: .dayAfterVisit
        case .questionPartnerWriting: .partnerWriting
        default: questionsMode(for: scenario)
        }
      }

      private static func questionsMode(for scenario: DeveloperScenario) -> Mode {
        switch scenario {
        case .questionPartnerAnswersMeanwhile: .partnerAnswersMeanwhile
        case .questionsPartial: .partial
        case .questionsRevealed: .revealed
        case .questionsEmpty: .empty
        case .questionsLoading: .loading
        case .questionsError: .failing
        case .questionsOfflineQueued: .offline
        default: .unanswered
        }
      }
    }

    private let mode: Mode
    private let base = PreviewDailyChallengeService()
    private let answerFormat = UserDefaults.standard.string(forKey: "paeonia-answer-format")
    private let pendingOperationStore: any PendingSyncOperationPersisting
    private var today: DailyChallengeLoadResult?
    private var initialLoadDelay: Duration

    init(mode: Mode, pendingOperationStore: any PendingSyncOperationPersisting, initialLoadDelay: Duration = .zero) {
      self.mode = mode
      self.pendingOperationStore = pendingOperationStore
      self.initialLoadDelay = initialLoadDelay
    }

    func loadToday(currentUserID: UUID) async throws -> DailyChallengeLoadResult {
      let delay = initialLoadDelay
      initialLoadDelay = .zero
      try await Task.sleep(for: delay)
      switch mode {
      case .loading:
        try await Task.sleep(for: .seconds(3_600))
        return try await base.loadToday(currentUserID: currentUserID)
      case .failing:
        throw URLError(.notConnectedToInternet)
      case .empty:
        return DailyChallengeLoadResult(
          snapshot: .empty(currentUserID: currentUserID),
          streak: .none
        )
      case .unanswered, .homeLaunch, .homeLaunchAnswered, .partnerAnswersMeanwhile, .partnerWriting:
        return try await todayLandingQueuedAnswers(currentUserID: currentUserID)
      case .streakSaveDay, .together, .dayAfterVisit:
        let loaded = try await todayLandingQueuedAnswers(currentUserID: currentUserID)
        return DailyChallengeLoadResult(snapshot: loaded.snapshot, streak: loadStreak())
      case .offline:
        return offlineResult(currentUserID: currentUserID)
      case .partial:
        let loaded = try await base.loadToday(currentUserID: currentUserID)
        return partialResult(loaded: loaded, currentUserID: currentUserID)
      case .revealed:
        return revealedResult(currentUserID: currentUserID)
      }
    }

    /// Stands in for the outbox and the server, which the scenarios don't run. Today's
    /// questions keep their ids across loads, and an answer queued since the last load
    /// lands on its question and unlocks the partner's answer.
    private func todayLandingQueuedAnswers(currentUserID: UUID) async throws -> DailyChallengeLoadResult {
      let loaded: DailyChallengeLoadResult
      if let today {
        loaded = today
      } else if mode == .homeLaunch || mode == .homeLaunchAnswered {
        loaded = homeLaunchResult(currentUserID: currentUserID)
      } else {
        loaded = try await initialQuestions(currentUserID: currentUserID)
      }
      var questions = loaded.snapshot.questions
      let operations = try await pendingOperationStore.inFlightOperations(
        ownerUserID: currentUserID,
        kind: .submitDailyAnswer
      )
      for operation in operations {
        guard
          let data = operation.requestData,
          let payload = try? JSONDecoder().decode(DailySubmitAnswerOperationPayload.self, from: data),
          let index = questions.firstIndex(where: { $0.id == payload.instanceID }),
          let ownDetail = payload.ownAnswerDetail(currentUserID: currentUserID)
        else { continue }
        let partnerAnswer = mode == .partnerAnswersMeanwhile && questions[index].partnerAnswer == nil
          ? DailyQuestionAnswerSummary(id: UUID(), answeredAt: Date())
          : questions[index].partnerAnswer
        questions[index] = questions[index].answered(with: ownDetail, partnerAnswer: partnerAnswer)
        try await pendingOperationStore.markSucceeded(clientOperationID: operation.operation.id, at: Date())
      }
      if mode == .partnerWriting { questions = questions.map { $0.withPartnerWriting() } }
      let result = DailyChallengeLoadResult(
        snapshot: DailyChallengeSnapshot(
          currentUserID: currentUserID,
          coupleDayID: loaded.snapshot.coupleDayID,
          questions: questions,
          refreshedAt: loaded.snapshot.refreshedAt
        ),
        streak: loaded.streak
      )
      today = result
      return result
    }

    private func initialQuestions(currentUserID: UUID) async throws -> DailyChallengeLoadResult {
      let loaded = try await base.loadToday(currentUserID: currentUserID)
      guard let answerFormat,
        let question = DeveloperDailyComposerFixture.question(
          format: answerFormat, dayID: loaded.snapshot.coupleDayID ?? UUID()
        )
      else { return loaded }
      return DailyChallengeLoadResult(
        snapshot: DailyChallengeSnapshot(
          currentUserID: currentUserID, coupleDayID: question.coupleDayID,
          questions: [question], refreshedAt: loaded.snapshot.refreshedAt
        ),
        streak: loaded.streak
      )
    }

    private func offlineResult(currentUserID: UUID) -> DailyChallengeLoadResult {
      DailyChallengeLoadResult(
        snapshot: DailyChallengeSnapshot(
          currentUserID: currentUserID,
          coupleDayID: DeveloperScenarioDailyFixture.coupleDayID,
          questions: [
            offlineQuestion()
          ],
          refreshedAt: DeveloperScenarioFixture.now
        ),
        streak: healthyStreak
      )
    }

    private func partialResult(
      loaded: DailyChallengeLoadResult, currentUserID: UUID
    ) -> DailyChallengeLoadResult {
      let answered = previewHistoryQuestion(
        localDate: "2026-07-15",
        prompt: "What made you smile today?",
        ownText: "Your good-morning photo.",
        partnerText: "The voice note you sent on the bus.",
        currentUserID: currentUserID
      )
      return replacingQuestions(in: loaded, with: [answered] + loaded.snapshot.questions)
    }

    private func revealedResult(currentUserID: UUID) -> DailyChallengeLoadResult {
      let questions = [
        previewHistoryQuestion(
          localDate: "2026-07-15",
          prompt: "What small moment made you think of your partner today?",
          ownText: "I walked past the bakery we like.",
          partnerText: "Our song played while I was making dinner.",
          currentUserID: currentUserID, partnerAnswerDelay: 60, partnerAnswerSeen: false
        ),
        previewHistoryQuestion(
          localDate: "2026-07-14",
          prompt: "What are the two of you looking forward to?",
          ownText: "A slow Sunday morning.",
          partnerText: "The train ride to Bergen.",
          currentUserID: currentUserID
        ),
      ]
      return DailyChallengeLoadResult(
        snapshot: DailyChallengeSnapshot(
          currentUserID: currentUserID,
          coupleDayID: nil,
          questions: questions,
          refreshedAt: DeveloperScenarioFixture.now
        ),
        streak: healthyStreak
      )
    }

    func startToday(currentUserID: UUID, operation _: SyncClientOperation) async throws
      -> DailyChallengeLoadResult
    {
      try await loadToday(currentUserID: currentUserID)
    }

    func loadHistory(currentUserID: UUID) async throws -> [DailyChallengeQuestion] {
      try await base.loadHistory(currentUserID: currentUserID)
    }

    func loadStreak() -> CoupleStreak {
      switch mode {
      case .streakSaveDay: DeveloperStreakScenarioView.brokenStreak(saveEndsIn: 6 * 3_600)
      case .together: togetherStreak
      case .dayAfterVisit: endsTonightStreak
      default: healthyStreak
      }
    }

    private var healthyStreak: CoupleStreak {
      CoupleStreak(
        currentCount: 6,
        longestCount: 12,
        lastQualifiedDate: "2026-07-15",
        restoreAvailable: false,
        restorableCount: 0,
        restoreDeadline: nil
      )
    }

    private func offlineQuestion() -> DailyChallengeQuestion {
      DailyChallengeQuestion(
        id: DeveloperScenarioDailyFixture.questionID,
        coupleDayID: DeveloperScenarioDailyFixture.coupleDayID,
        coupleID: DeveloperScenarioFixture.coupleID,
        localDate: "2026-07-16",
        effectiveLocalDate: "2026-07-16",
        startsAt: DeveloperScenarioFixture.now,
        endsAt: DeveloperScenarioFixture.now.addingTimeInterval(86_400),
        status: .active,
        questionID: UUID(),
        questionVersionID: UUID(),
        questionKey: "developer_offline_question",
        prompt: "What made you feel close to your partner today?",
        shortPrompt: "A close moment today",
        answerKinds: [.text],
        ownAnswer: nil,
        partnerAnswer: DailyQuestionAnswerSummary(
          id: UUID(),
          answeredAt: DeveloperScenarioFixture.now.addingTimeInterval(-600)
        ),
        canViewPartnerAnswer: false,
        ownAnswerDetail: nil,
        partnerAnswerDetail: nil,
        isCurrentDay: true
      )
    }

    private func replacingQuestions(
      in result: DailyChallengeLoadResult,
      with questions: [DailyChallengeQuestion]
    ) -> DailyChallengeLoadResult {
      DailyChallengeLoadResult(
        snapshot: DailyChallengeSnapshot(
          currentUserID: result.snapshot.currentUserID,
          coupleDayID: result.snapshot.coupleDayID,
          questions: questions,
          refreshedAt: result.snapshot.refreshedAt
        ),
        streak: healthyStreak
      )
    }
  }

  extension DeveloperDailyChallengeService {
    /// The partner answers today's question, as the live feed would bring it: the answer is there
    /// but stays locked until this person answers too.
    func partnerAnswersToday(currentUserID: UUID) async throws -> DailyChallengeLoadResult {
      let loaded = try await loadToday(currentUserID: currentUserID)
      let questions = loaded.snapshot.questions.map { question in
        guard question.isCurrentDay, question.partnerAnswer == nil else { return question }
        return question.withLockedPartnerAnswer(DailyQuestionAnswerSummary(id: UUID(), answeredAt: Date()))
      }
      let result = DailyChallengeLoadResult(
        snapshot: DailyChallengeSnapshot(
          currentUserID: currentUserID, coupleDayID: loaded.snapshot.coupleDayID,
          questions: questions, refreshedAt: Date()
        ),
        streak: loaded.streak
      )
      today = result
      return result
    }
  }

  extension DeveloperDailyChallengeService {
    /// Swaps today's question for another after a short wait, as the server does, so a
    /// skip shows its spinner and the new question arriving.
    func shuffleQuestion(currentUserID: UUID, operation _: SyncClientOperation)
      async throws -> DailyChallengeLoadResult
    {
      let loaded = try await loadToday(currentUserID: currentUserID)
      try await Task.sleep(for: .milliseconds(600))
      return replacingToday(in: loaded, currentUserID: currentUserID, skippedByPartner: false)
    }

    /// The partner skips today's question, as the live feed would bring it: a new question
    /// that names the one they skipped.
    func partnerSkipsToday(currentUserID: UUID) async throws -> DailyChallengeLoadResult {
      let loaded = try await loadToday(currentUserID: currentUserID)
      return replacingToday(in: loaded, currentUserID: currentUserID, skippedByPartner: true)
    }

    private func replacingToday(
      in loaded: DailyChallengeLoadResult, currentUserID: UUID, skippedByPartner: Bool
    ) -> DailyChallengeLoadResult {
      let questions = loaded.snapshot.questions.map { question in
        guard question.isCurrentDay else { return question }
        var replacement = previewDailyQuestion(
          coupleDayID: question.coupleDayID, localDate: question.localDate,
          prompt: "Which song would you put on for the two of you tonight?", short: "A song for tonight"
        )
        if skippedByPartner { replacement.partnerSkippedInstanceID = question.id }
        return replacement
      }
      let result = DailyChallengeLoadResult(
        snapshot: DailyChallengeSnapshot(
          currentUserID: currentUserID, coupleDayID: loaded.snapshot.coupleDayID,
          questions: questions, refreshedAt: loaded.snapshot.refreshedAt
        ),
        streak: loaded.streak
      )
      today = result
      return result
    }
  }

  private nonisolated extension DailySubmitAnswerOperationPayload {
    func ownAnswerDetail(currentUserID: UUID) -> DailyQuestionAnswerDetail? {
      var text: String?
      var selectedUserID: UUID?
      var option: DailyAnswerOption?
      switch content {
      case let .text(body):
        text = body
      case let .partnerChoice(userID):
        selectedUserID = userID
      case let .textAndPartnerChoice(body, userID):
        text = body
        selectedUserID = userID
      case let .optionChoice(choice):
        option = choice
      case let .textAndOptionChoice(body, choice):
        text = body
        option = choice
      case .media, .textAndMedia:
        // Nothing is uploaded here, so a photo or voice answer stays sending and keeps
        // showing the copy saved on this phone.
        return nil
      }
      return DailyQuestionAnswerDetail(
        answerUserID: currentUserID,
        answerID: answerID,
        answeredAt: Date(),
        isOwnAnswer: true,
        canViewAnswer: true,
        textBody: text,
        selectedUserID: selectedUserID,
        mediaAssetIDs: [],
        selectedOption: option
      )
    }
  }

  private nonisolated extension DailyChallengeQuestion {
    /// Today's unanswered question, with the partner writing an answer to it.
    func withPartnerWriting() -> DailyChallengeQuestion {
      guard isCurrentDay, !hasOwnAnswer else { return self }
      var question = self
      question.partnerHasDraft = true
      return question
    }

    func withLockedPartnerAnswer(_ partnerAnswer: DailyQuestionAnswerSummary) -> DailyChallengeQuestion {
      DailyChallengeQuestion(
        id: id,
        coupleDayID: coupleDayID,
        coupleID: coupleID,
        localDate: localDate,
        effectiveLocalDate: effectiveLocalDate,
        startsAt: startsAt,
        endsAt: endsAt,
        status: status,
        questionID: questionID,
        questionVersionID: questionVersionID,
        questionKey: questionKey,
        prompt: prompt,
        shortPrompt: shortPrompt,
        answerKinds: answerKinds,
        ownAnswer: ownAnswer,
        partnerAnswer: partnerAnswer,
        canViewPartnerAnswer: ownAnswer != nil,
        ownAnswerDetail: ownAnswerDetail,
        partnerAnswerDetail: nil,
        isCurrentDay: isCurrentDay
      )
    }

    func answered(
      with ownDetail: DailyQuestionAnswerDetail,
      partnerAnswer: DailyQuestionAnswerSummary?
    ) -> DailyChallengeQuestion {
      let partnerDetail = partnerAnswer.map { summary in
        DailyQuestionAnswerDetail(
          answerUserID: DeveloperScenarioFixture.partnerUserID,
          answerID: summary.id,
          answeredAt: summary.answeredAt,
          isOwnAnswer: false,
          canViewAnswer: true,
          textBody: "The lake walk when it started pouring and we just kept going.",
          selectedUserID: nil,
          mediaAssetIDs: []
        )
      }
      return DailyChallengeQuestion(
        id: id,
        coupleDayID: coupleDayID,
        coupleID: coupleID,
        localDate: localDate,
        effectiveLocalDate: effectiveLocalDate,
        startsAt: startsAt,
        endsAt: endsAt,
        status: status,
        questionID: questionID,
        questionVersionID: questionVersionID,
        questionKey: questionKey,
        prompt: prompt,
        shortPrompt: shortPrompt,
        answerKinds: answerKinds,
        ownAnswer: DailyQuestionAnswerSummary(id: ownDetail.answerID, answeredAt: ownDetail.answeredAt),
        partnerAnswer: partnerAnswer,
        canViewPartnerAnswer: partnerDetail != nil,
        ownAnswerDetail: ownDetail,
        partnerAnswerDetail: partnerDetail,
        isCurrentDay: isCurrentDay,
        hasSharedRound: partnerDetail != nil
      )
    }
  }

  extension DeveloperDailyChallengeService {
    fileprivate func homeLaunchResult(currentUserID: UUID) -> DailyChallengeLoadResult {
      let loaded = offlineResult(currentUserID: currentUserID)
      guard mode == .homeLaunchAnswered else { return loaded }
      let own = DailyQuestionAnswerDetail(
        answerUserID: currentUserID,
        answerID: UUID(),
        answeredAt: DeveloperScenarioFixture.now.addingTimeInterval(-300),
        isOwnAnswer: true,
        canViewAnswer: true,
        textBody: "Your voice note on the way home.",
        selectedUserID: nil,
        mediaAssetIDs: []
      )
      return replacingQuestions(
        in: loaded,
        with: loaded.snapshot.questions.map { $0.answered(with: own, partnerAnswer: $0.partnerAnswer) }
      )
    }

    fileprivate var endsTonightStreak: CoupleStreak {
      var streak = healthyStreak
      streak.endsAt = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))
      return streak
    }

    /// The streak during `visit-together`'s visit, from yesterday to two days from now, which it
    /// rests through. It needs both partners again the day after.
    fileprivate var togetherStreak: CoupleStreak {
      var streak = healthyStreak
      let calendar = Calendar.current
      let today = calendar.startOfDay(for: Date())
      let day = { (offset: Int) in calendar.date(byAdding: .day, value: offset, to: today) ?? today }
      streak.endsAt = day(4)
      streak.rest = day(-1)..<day(3)
      return streak
    }
  }
#endif
