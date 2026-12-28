#if DEBUG
  import Foundation

  /// The Chats tab with every state of a question's card about an answer: the icon in its corner says whose
  /// answer is newest and whether the other has seen it. One scenario has what waits, the other what was seen.
  nonisolated extension DeveloperScenario {
    static let answerStates: [DeveloperScenario] = [answerStatesWaiting, answerStatesSeen]

    static let answerStatesWaiting = answers(
      "chats-answers-waiting", "answers not seen yet",
      "A new answer from Robin, one to answer first, and an own answer Robin has not opened")
    static let answerStatesSeen = answers(
      "chats-answers-seen", "answers seen",
      "Own answers Robin has and has not opened, one of Robin's that was read, and a newer message")

    private static func answers(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, "Chats · \(title)", detail, .questions) { DeveloperPairedScenarioHost(scenario: $0) }
    }
  }

  @MainActor
  enum DeveloperAnswerStatesFixture {
    /// The daily model with the scenario's questions as today's live ones, and its chats on this phone.
    static func viewModel(
      for scenario: DeveloperScenario, operationProvider: DeveloperScenarioOperationProvider
    ) -> DailyChallengeViewModel {
      let isWaiting = scenario == .answerStatesWaiting
      let rows = isWaiting ? waiting : seen
      let pending = InMemoryPendingSyncOperationRepository()
      return DailyChallengeViewModel(
        service: DeveloperDailyChallengeService(
          mode: .answerStates, pendingOperationStore: pending,
          today: DailyChallengeLoadResult(
            snapshot: DailyChallengeSnapshot(
              currentUserID: me, coupleDayID: DeveloperScenarioDailyFixture.coupleDayID,
              questions: rows.map(\.question), refreshedAt: .now),
            streak: CoupleStreak(
              currentCount: 6, longestCount: 12, lastQualifiedDate: nil, restoreAvailable: false,
              restorableCount: 0, restoreDeadline: nil))),
        operationProvider: operationProvider, draftStore: DeveloperLocalFlowDailyDraftStore(),
        mediaDraftStore: DeveloperLocalFlowMediaDraftStore(), pendingOperationStore: pending,
        snapshotCache: DeveloperLocalFlowSnapshotCache(),
        chatService: ThreadChatService(
          gateway: UnavailableThreadChatGateway(),
          cache: InMemoryThreadChatCache(summaries: [me: rows.compactMap(\.chat) + [justUs]]),
          pendingOperationStore: pending)
      )
    }

    /// The topics, for the name of the topic question's topic. The scenario with what was seen has
    /// none, so its cards fit on the screen. Nil in every other scenario.
    static func topics(for scenario: DeveloperScenario) -> TopicsViewModel? {
      guard DeveloperScenario.answerStates.contains(scenario) else { return nil }
      return DeveloperTopicsFixture.viewModel(
        consented: false, language: words("en", "nb"),
        overview: scenario == .answerStatesSeen
          ? RemoteTopicsOverview(topics: [], privateTopicsConsented: false) : nil)
    }

    private struct Row {
      var question: DailyChallengeQuestion
      var chat: ThreadChatSummary?
    }

    private nonisolated static let me = DeveloperScenarioFixture.currentUserID
    private nonisolated static let partner = DeveloperScenarioFixture.partnerUserID
    private static let hour: TimeInterval = 3_600

    private static func words(_ english: String, _ norwegian: String) -> String {
      Bundle.main.preferredLocalizations.first == "nb" ? norwegian : english
    }

    // MARK: Rows

    private static var waiting: [Row] {
      // Robin answered first, and the answer has not been opened after the user's own.
      var topic = row(
        words("Where do you want to go next?", "Hvor vil du dra neste gang?"),
        own: (words("Rome", "Roma"), 7), theirs: (words("Anywhere with you", "Et sted med deg"), 8))
      topic.question.topicKey = "travel_and_places"
      return [
        row(
          words("What made you laugh yesterday?", "Hva fikk deg til å le i går?"),
          own: (words("Your singing", "Syngingen din"), 9),
          theirs: (words("The dog on the tram", "Hunden på trikken"), 2)),
        row(
          words(
            "What is a favourite memory of the two of you from this month?",
            "Hva er et favorittminne av dere to fra denne måneden?"),
          theirs: (words("The lake", "Vannet"), 5)),
        topic,
        row(
          words("What do you want more of this week?", "Hva vil du ha mer av denne uka?"),
          own: (words("Slow mornings", "Rolige morgener"), 1), isToday: true),
      ]
    }

    private static var seen: [Row] {
      var message = row(
        words("What song is stuck in your head?", "Hvilken sang har du på hjernen?"),
        own: (words("The one from the car", "Den fra bilen"), 80), theirs: (words("Same", "Samme"), 79),
        isSeen: true, isOpened: true)
      message.chat = summary(
        .question(message.question.questionID), from: partner,
        body: words("Now I have it too", "Nå har jeg den også"), hoursAgo: 60)
      return [
        row(
          words("What do you want more of this week?", "Hva vil du ha mer av denne uka?"),
          own: (words("Slow mornings", "Rolige morgener"), 1), theirs: (words("You", "Deg"), 3), isSeen: true,
          isOpened: true, isToday: true),
        row(
          words("What does today look like?", "Hvordan ser dagen din ut?"),
          own: (nil, 26), theirs: (nil, 28), isSeen: true, kind: .photo),
        row(
          words("Cabin in the snow, or city by the sea?", "Hytte i snøen, eller by ved havet?"),
          own: (words("City by the sea", "By ved havet"), 50), theirs: (words("Cabin", "Hytte"), 48), isSeen: true,
          kind: .eitherOr),
        message,
        row(
          words("What does a good evening sound like?", "Hvordan høres en god kveld ut?"),
          own: (nil, 76), theirs: (nil, 75), isSeen: true, isOpened: true, kind: .voice),
      ]
    }

    /// Each answer is its words and how many hours ago it was given. One without words is a photo or a recording.
    private static func row(
      _ prompt: String, own: (String?, TimeInterval)? = nil, theirs: (String?, TimeInterval)? = nil,
      isSeen: Bool = false, isOpened: Bool = false, isToday: Bool = false, kind: DailyChallengeAnswerKind = .text
    ) -> Row {
      func detail(_ answer: (String?, TimeInterval), isOwn: Bool) -> DailyQuestionAnswerDetail {
        DailyQuestionAnswerDetail(
          answerUserID: isOwn ? me : partner, answerID: UUID(), answeredAt: .now.addingTimeInterval(-answer.1 * hour),
          isOwnAnswer: isOwn, canViewAnswer: isOwn || own != nil, textBody: kind == .eitherOr ? nil : answer.0,
          selectedUserID: nil, mediaAssetIDs: answer.0 == nil ? [DeveloperMailFixture.photo] : [],
          selectedOption: kind == .eitherOr ? .second : nil,
          selectedOptionLabel: kind == .eitherOr ? answer.0 : nil)
      }
      let ownDetail = own.map { detail($0, isOwn: true) }
      let theirDetail = theirs.map { detail($0, isOwn: false) }
      var question = DailyChallengeQuestion(
        id: UUID(), coupleDayID: DeveloperScenarioDailyFixture.coupleDayID, coupleID: DeveloperScenarioFixture.coupleID,
        localDate: "2026-07-16", effectiveLocalDate: "2026-07-16", startsAt: .now.addingTimeInterval(-100 * hour),
        endsAt: .now.addingTimeInterval(12 * hour), status: .active, questionID: UUID(), questionVersionID: UUID(),
        questionKey: "developer_answer_states", prompt: prompt, shortPrompt: prompt, answerKinds: [kind],
        ownAnswer: ownDetail.map { DailyQuestionAnswerSummary(id: $0.answerID, answeredAt: $0.answeredAt) },
        partnerAnswer: theirDetail.map { DailyQuestionAnswerSummary(id: $0.answerID, answeredAt: $0.answeredAt) },
        canViewPartnerAnswer: own != nil && theirs != nil, ownAnswerDetail: ownDetail, partnerAnswerDetail: theirDetail,
        isCurrentDay: isToday)
      question.partnerAnswerSeenAt = isSeen ? .now : nil
      question.ownAnswerSeenByPartnerAt = isOpened ? .now : nil
      return Row(question: question)
    }

    // MARK: Chats

    private static var justUs: ThreadChatSummary {
      var summary = summary(.couple, from: me, body: nil, hoursAgo: 25)
      summary.lastMessageCall = ThreadChatCall(outcome: .completed, durationSeconds: 720)
      return summary
    }

    private static func summary(
      _ subject: ThreadChatSubject, from sender: UUID, body: String?, hoursAgo: TimeInterval
    ) -> ThreadChatSummary {
      let date = Date.now.addingTimeInterval(-hoursAgo * hour)
      let messageID = UUID()
      var summary = ThreadChatSummary(
        threadID: UUID(), coupleID: DeveloperScenarioFixture.coupleID, subject: subject, createdAt: date,
        updatedAt: date, lastMessageID: messageID, lastMessageAt: date, lastMessageSenderUserID: sender,
        lastMessageBody: body)
      summary.viewerReadThroughAt = date
      summary.viewerReadThroughMessageID = messageID
      return summary
    }
  }
#endif
