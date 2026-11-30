#if DEBUG
  import SwiftUI

  /// Live topic rounds during a call. The picker opens in the real app over a call in its bubble, the
  /// way Together opens it. The round screen shows on its own with Travel and places in each state,
  /// with an in-memory topics backend and send queue.
  nonisolated extension DeveloperScenario {
    static let topicRounds: [DeveloperScenario] = [
      topicRoundPicker, topicRoundAnswering, topicRoundLockedIn, topicRoundPartnerAbsent, topicRoundReveal,
      topicRoundMatch, topicRoundSplit, topicRoundText, topicRoundFinished,
    ]

    static let topicRoundPicker = DeveloperScenario(
      "topic-round-picker", "Local flow · pick a topic during a call",
      "The topic picker from Together over Us, with the call in its bubble. Travel and places opens a round, "
        + "Food is done",
      .localFlows
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active), presentation: .small,
        topicRound: .fresh)
    }

    static let topicRoundAnswering = DeveloperScenario(
      "topic-round-answering", "Topics · live round, answering",
      "A pick of two in a live round on a call. Robin locked in first", .questions
    ) { _ in DeveloperTopicRoundScreenHost(stage: .answering) }

    static let topicRoundLockedIn = DeveloperScenario(
      "topic-round-locked-in", "Topics · live round, locked in",
      "You locked in and Robin is still thinking", .questions
    ) { _ in DeveloperTopicRoundScreenHost(stage: .lockedIn) }

    static let topicRoundPartnerAbsent = DeveloperScenario(
      "topic-round-partner-absent", "Topics · live round, Robin not here yet",
      "Nobody answered, and Robin is on the Us tab, so Robin's card says Not here yet", .questions
    ) { _ in DeveloperTopicRoundScreenHost(stage: .fresh, partner: .at(.tab(.us))) }

    static let topicRoundReveal = DeveloperScenario(
      "topic-round-reveal", "Topics · live round, cards turning over",
      "You locked in, and Robin's same pick arrives through the topic's live feed 2.5 seconds later",
      .questions
    ) { _ in DeveloperTopicRoundScreenHost(stage: .reveal) }

    static let topicRoundMatch = DeveloperScenario(
      "topic-round-match", "Topics · live round, same answer",
      "Both cards turned over on the same pick, with the match count", .questions
    ) { _ in DeveloperTopicRoundScreenHost(stage: .match) }

    static let topicRoundSplit = DeveloperScenario(
      "topic-round-split", "Topics · live round, different answers",
      "Both cards turned over on different picks, with no headline", .questions
    ) { _ in DeveloperTopicRoundScreenHost(stage: .split) }

    static let topicRoundText = DeveloperScenario(
      "topic-round-text", "Topics · live round, words",
      "Both written answers turned over, with no headline", .questions
    ) { _ in DeveloperTopicRoundScreenHost(stage: .text) }

    static let topicRoundFinished = DeveloperScenario(
      "topic-round-finished", "Topics · live round, topic done",
      "No question nobody has started is left in Travel and places", .questions
    ) { _ in DeveloperTopicRoundScreenHost(stage: .finished) }
  }

  /// The production round screen on Travel and places, read from an in-memory topics backend.
  private struct DeveloperTopicRoundScreenHost: View {
    let stage: DeveloperTopicRoundFixture.Stage
    @State private var setup: DeveloperTopicRoundSetup
    /// Where Robin is. Nil gives the screen no presence, as when it does not know.
    @State private var presence: PartnerPresenceModel?

    init(stage: DeveloperTopicRoundFixture.Stage, partner: PartnerState? = nil) {
      self.stage = stage
      _setup = State(initialValue: DeveloperTopicRoundSetup(stage: stage))
      _presence = State(initialValue: partner.map { DeveloperPresenceFixture.model(partner: $0) })
    }

    var body: some View {
      TopicRoundScreen(model: setup.model, onClose: {}, onPickAnotherTopic: {})
        .environment(\.profilePhotoImageProvider, DeveloperAvatarPhotoProvider())
        .environment(presence)
        .task { await setup.load() }
        .task { await presence?.run(coupleID: DeveloperScenarioFixture.coupleID) }
    }
  }

  @MainActor
  private final class DeveloperTopicRoundSetup {
    let stage: DeveloperTopicRoundFixture.Stage
    let topics: TopicsViewModel
    let dailyChallenge: DailyChallengeViewModel
    let model: TopicRoundModel

    init(stage: DeveloperTopicRoundFixture.Stage) {
      self.stage = stage
      topics = DeveloperTopicRoundFixture.topics(stage)
      dailyChallenge = DailyChallengeViewModel(
        service: PreviewDailyChallengeService(),
        operationProvider: DeveloperScenarioOperationProvider(),
        draftStore: DeveloperLocalFlowDailyDraftStore(),
        mediaDraftStore: DeveloperLocalFlowMediaDraftStore(),
        pendingOperationStore: InMemoryPendingSyncOperationRepository(),
        snapshotCache: DeveloperLocalFlowSnapshotCache(),
        chatService: EmptyThreadChatService()
      )
      model = TopicRoundModel(
        round: DeveloperTopicRoundFixture.round(for: stage), topics: topics, dailyChallenge: dailyChallenge)
    }

    func load() async {
      topics.attach(dailyChallenge: dailyChallenge)
      await topics.configure(
        currentUserID: DeveloperScenarioFixture.currentUserID, coupleID: DeveloperScenarioFixture.coupleID)
      // Before following, because following runs until the topic's live feed ends.
      await dailyChallenge.configure(participants: DeveloperCallFixture.participants)
      await topics.follow(DeveloperTopicRoundFixture.travel)
      if stage == .finished { model.next() }
    }
  }

  /// Travel and places with a pick of two, a pick of the two of you, words, and a voice note that a
  /// round never asks. Food is done, and Flirt is open after a yes.
  enum DeveloperTopicRoundFixture {
    nonisolated enum Stage: Sendable {
      /// Nobody has started Travel and places.
      case fresh
      /// Robin locked in on the pick of two.
      case answering
      /// You locked in on the pick of two.
      case lockedIn
      /// You locked in, and Robin's same pick arrives through the live feed a moment later.
      case reveal
      /// Both picked "By the sea".
      case match
      /// You picked "By the sea" and Robin "In the mountains".
      case split
      /// Both wrote an answer to the words question.
      case text
      /// Every question a round asks in Travel and places has both answers.
      case finished
    }

    nonisolated static let travel = "travel_and_places"
    nonisolated static let food = "food_and_drink"
    nonisolated static let flirt = "flirt"

    nonisolated struct Question: Sendable {
      let id: UUID
      let key: String
      let kinds: [DailyChallengeAnswerKind]
      let en: String
      let nb: String
      var options: (en: (String, String), nb: (String, String))?
    }

    nonisolated static let pick = Question(
      id: uuid("70c1c000-0000-4000-8000-000000000001"), key: "travel_sea_or_mountains", kinds: [.eitherOr],
      en: "Would you rather wake up by the sea or in the mountains?",
      nb: "Vil du heller våkne ved sjøen eller i fjellet?",
      options: (en: ("By the sea", "In the mountains"), nb: ("Ved sjøen", "I fjellet"))
    )
    nonisolated static let person = Question(
      id: uuid("70c1c000-0000-4000-8000-000000000002"), key: "travel_lost_first", kinds: [.partnerChoice],
      en: "Which of you would get lost first in a new city?",
      nb: "Hvem av dere går seg bort først i en ny by?"
    )
    nonisolated static let words = Question(
      id: uuid("70c1c000-0000-4000-8000-000000000003"), key: "travel_go_back", kinds: [.text],
      en: "Which place would you go back to tomorrow if you could?",
      nb: "Hvilket sted ville du dratt tilbake til i morgen hvis du kunne?"
    )
    nonisolated static let voice = Question(
      id: uuid("70c1c000-0000-4000-8000-000000000004"), key: "travel_sound_here", kinds: [.voice],
      en: "Record the sound of where you are right now.",
      nb: "Ta opp lyden av der du er akkurat nå."
    )
    nonisolated static let food1 = Question(
      id: uuid("70c1c000-0000-4000-8000-000000000011"), key: "food_breakfast", kinds: [.eitherOr],
      en: "Sweet or salty breakfast?", nb: "Søt eller salt frokost?",
      options: (en: ("Sweet", "Salty"), nb: ("Søt", "Salt"))
    )
    nonisolated static let flirt1 = Question(
      id: uuid("70c1c000-0000-4000-8000-000000000021"), key: "flirt_first_notice", kinds: [.text],
      en: "What did you notice first about me?", nb: "Hva la du merke til først ved meg?"
    )

    nonisolated static func round(for stage: Stage) -> TopicRound {
      switch stage {
      case .fresh, .answering, .lockedIn, .reveal, .match, .split: TopicRound(topicKey: travel, questionID: pick.id)
      case .text, .finished: TopicRound(topicKey: travel, questionID: words.id)
      }
    }

    static func topics(_ stage: Stage) -> TopicsViewModel {
      TopicsViewModel(gateway: DeveloperTopicRoundGateway(stage: stage), cache: DeveloperTopicsCache())
    }

    nonisolated static func overview() -> RemoteTopicsOverview {
      RemoteTopicsOverview(
        topics: [
          summary(travel, sortOrder: 1, en: ("Travel and places", "Places together"),
                  nb: ("Reiser og steder", "Steder sammen"), total: 4),
          summary(food, sortOrder: 2, en: ("Food", "What you love to eat"),
                  nb: ("Mat", "Det dere elsker å spise"), total: 1, together: 1),
          summary(flirt, sortOrder: 3, en: ("Flirt", "A little spark"), nb: ("Flørt", "En liten gnist"),
                  total: 1, isPrivate: true),
        ],
        privateTopicsConsented: true
      )
    }

    nonisolated static func detail(_ key: String, stage: Stage) -> RemoteTopicDetail? {
      guard let topic = overview().topics.first(where: { $0.topicKey == key }) else { return nil }
      let answered: [(Question, Answers)] = switch key {
      case travel: travelAnswers(stage)
      case food: [(food1, Answers(own: .option(.second), partner: .option(.second), revealed: true))]
      default: [(flirt1, Answers())]
      }
      var details: [DailyAnswerDetailRow] = []
      let rows = answered.enumerated().map { index, entry in
        let (question, answers) = entry
        let row = Self.row(question, sortOrder: index + 1, answers: answers)
        details += row.details
        return row.question
      }
      return RemoteTopicDetail(topic: topic, questions: rows, answerDetails: details)
    }

    private nonisolated static func travelAnswers(_ stage: Stage) -> [(Question, Answers)] {
      let samePick = Answers(own: .option(.first), partner: .option(.first), revealed: true)
      let lostFirst = Answers(
        own: .person(DeveloperScenarioFixture.currentUserID),
        partner: .person(DeveloperScenarioFixture.currentUserID), revealed: true)
      let wrote = Answers(
        own: .text("Lisbon, for the little bakery by the tram stop"),
        partner: .text("Tromsø in the dark season, with you"), revealed: true)
      return switch stage {
      case .fresh: [(pick, Answers()), (person, Answers()), (words, Answers()), (voice, Answers())]
      case .answering:
        [(pick, Answers(partner: .option(.second))), (person, Answers()), (words, Answers()), (voice, Answers())]
      case .lockedIn, .reveal:
        [(pick, Answers(own: .option(.first))), (person, Answers()), (words, Answers()), (voice, Answers())]
      case .match: [(pick, samePick), (person, Answers()), (words, Answers()), (voice, Answers())]
      case .split:
        [(pick, Answers(own: .option(.first), partner: .option(.second), revealed: true)), (person, Answers()),
         (words, Answers()), (voice, Answers())]
      case .text, .finished: [(pick, samePick), (person, lostFirst), (words, wrote), (voice, Answers())]
      }
    }

    nonisolated enum Answer: Sendable {
      case option(DailyAnswerOption)
      case person(UUID)
      case text(String)
    }

    nonisolated struct Answers: Sendable {
      var own: Answer?
      var partner: Answer?
      var revealed = false
    }

    private nonisolated static func row(
      _ question: Question, sortOrder: Int, answers: Answers
    ) -> (question: RemoteTopicQuestionRow, details: [DailyAnswerDetailRow]) {
      let instanceID = TopicInstanceID.make(coupleID: DeveloperScenarioFixture.coupleID, questionID: question.id)
      let own = answers.own.map {
        answerDetail($0, by: DeveloperScenarioFixture.currentUserID, instanceID: instanceID, canView: true)
      }
      let partner = answers.partner.map {
        answerDetail(
          $0, by: DeveloperScenarioFixture.partnerUserID, instanceID: instanceID, canView: answers.revealed)
      }
      let started = own != nil || partner != nil
      var row = DailyQuestionRow(
        coupleDayID: instanceID, coupleID: DeveloperScenarioFixture.coupleID, localDate: "2026-11-23",
        effectiveLocalDate: nil, startsAt: DeveloperScenarioFixture.now, endsAt: .distantFuture,
        instanceID: instanceID, instanceStatus: "active", questionID: question.id, questionVersionID: question.id,
        questionKey: question.key, promptEN: question.en, shortPromptEN: question.en,
        promptNB: question.nb, shortPromptNB: question.nb, answerKinds: question.kinds,
        ownAnswerID: own?.answerID, ownAnsweredAt: own?.answeredAt,
        partnerAnswerID: partner?.answerID, partnerAnsweredAt: partner?.answeredAt,
        canViewPartnerAnswer: answers.revealed, isCurrentDay: false
      )
      row.optionAEN = question.options?.en.0
      row.optionBEN = question.options?.en.1
      row.optionANB = question.options?.nb.0
      row.optionBNB = question.options?.nb.1
      let remote = RemoteTopicQuestionRow(
        questionID: question.id, questionKey: question.key, questionVersionID: question.id, sortOrder: sortOrder,
        promptEN: question.en, shortPromptEN: question.en, promptNB: question.nb, shortPromptNB: question.nb,
        answerKinds: question.kinds, isSkipped: false, row: started ? row : nil,
        optionAEN: question.options?.en.0, optionBEN: question.options?.en.1,
        optionANB: question.options?.nb.0, optionBNB: question.options?.nb.1
      )
      return (remote, [own, partner].compactMap(\.self))
    }

    private nonisolated static func answerDetail(
      _ answer: Answer, by userID: UUID, instanceID: UUID, canView: Bool
    ) -> DailyAnswerDetailRow {
      var textBody: String?
      var person: UUID?
      var option: DailyAnswerOption?
      switch answer {
      case let .option(picked): option = picked
      case let .person(picked): person = picked
      case let .text(text): textBody = text
      }
      var detail = DailyAnswerDetailRow(
        coupleDayID: instanceID, instanceID: instanceID, answerUserID: userID, answerID: UUID(),
        answeredAt: DeveloperScenarioFixture.now, isOwnAnswer: userID == DeveloperScenarioFixture.currentUserID,
        canViewAnswer: canView, textBody: textBody, selectedUserID: person, mediaAssetIDs: []
      )
      detail.selectedOption = option
      return detail
    }

    private nonisolated static func summary(
      _ key: String, sortOrder: Int, en: (String, String), nb: (String, String), total: Int, together: Int = 0,
      isPrivate: Bool = false
    ) -> RemoteTopicSummary {
      RemoteTopicSummary(
        topicKey: key, collectionID: uuid("70c1c000-0000-4000-8000-0000000001\(String(format: "%02d", sortOrder))"),
        sortOrder: sortOrder, isPrivate: isPrivate, titleEN: en.0, subtitleEN: en.1, titleNB: nb.0, subtitleNB: nb.1,
        totalCount: total, togetherCount: together, forYouCount: 0, waitingForPartnerCount: 0
      )
    }

    private nonisolated static func uuid(_ string: String) -> UUID {
      UUID(uuidString: string) ?? UUID()
    }
  }

  private actor DeveloperTopicRoundGateway: TopicsGateway {
    let stage: DeveloperTopicRoundFixture.Stage

    init(stage: DeveloperTopicRoundFixture.Stage) {
      self.stage = stage
    }

    func loadOverview() -> RemoteTopicsOverview {
      DeveloperTopicRoundFixture.overview()
    }

    func loadTopic(key: String) throws -> RemoteTopicDetail {
      guard let detail = DeveloperTopicRoundFixture.detail(key, stage: stage) else {
        throw URLError(.resourceUnavailable)
      }
      return detail
    }

    func setSkipped(questionID _: UUID, skipped _: Bool) {}
    func setPrivateTopicsConsent(_: Bool, notice _: String) {}

    nonisolated func topicUpdates(key: String) -> AsyncStream<RemoteTopicDetail> {
      guard stage == .reveal, let revealed = DeveloperTopicRoundFixture.detail(key, stage: .match) else {
        return AsyncStream { $0.finish() }
      }
      return AsyncStream { continuation in
        let task = Task {
          try? await Task.sleep(for: .seconds(2.5))
          continuation.yield(revealed)
          continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
      }
    }
  }
#endif
