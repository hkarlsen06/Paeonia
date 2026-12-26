#if DEBUG
  import SwiftUI

  /// The note on Us once today's question is answered, in the paired local flow. The
  /// question's chat works: a reply, a reaction and what Robin sends go through the real chat,
  /// cache and outbox, and only the server is replaced.
  nonisolated enum DeveloperDailyExchange: String, CaseIterable, Sendable {
    // Each id is written out, because scripts/scenario-screenshot looks for it in the source.
    case words = "us-exchange-words"
    case firstDay = "us-exchange-first-day"
    case short = "us-exchange-short"
    case long = "us-exchange-long"
    case longWord = "us-exchange-long-word"
    case photo = "us-exchange-photo"
    case voice = "us-exchange-voice"
    case choice = "us-exchange-choice"
    case unopened = "us-exchange-unopened"
    case reacted = "us-exchange-reacted"
    case partnerReacted = "us-exchange-partner-reacted"
    case replied = "us-exchange-replied"
    case partnerWrote = "us-exchange-partner-wrote"
    case partnerWrites = "us-exchange-partner-writes"
    case partnerRead = "us-exchange-partner-read"
    case hidden = "us-exchange-hidden"
    case hiddenMessage = "us-exchange-hidden-message"
    case notSent = "us-exchange-not-sent"
    case waiting = "us-exchange-waiting"
    case partnerFirst = "us-exchange-partner-first"
    case earlierWaits = "us-exchange-earlier-waits"
    case sealBreaks = "us-exchange-seal-breaks"
    case firstSeal = "us-exchange-first-seal"
    case partnerAnswers = "us-exchange-partner-answers"

    fileprivate var title: String {
      switch self {
      case .words: "Robin's words"
      case .firstDay: "the first day Robin's words stand on Us"
      case .short: "one line"
      case .long: "long words"
      case .longWord: "one very long word"
      case .photo: "photo with a caption"
      case .voice: "voice message"
      case .choice: "one of two, with words"
      case .unopened: "answer not opened"
      case .reacted: "you reacted"
      case .partnerReacted: "Robin reacted"
      case .replied: "you wrote last"
      case .partnerWrote: "Robin wrote last"
      case .partnerWrites: "Robin writes while you look"
      case .partnerRead: "you have read Robin's message"
      case .hidden: "hidden until tomorrow"
      case .hiddenMessage: "hidden, and Robin has written"
      case .notSent: "your message wasn't sent"
      case .waiting: "waiting for Robin"
      case .partnerFirst: "Robin has answered and you haven't"
      case .earlierWaits: "an earlier question waits too"
      case .sealBreaks: "your answer lands while you look, and the seal breaks"
      case .firstSeal: "the couple's first answers, and the flower that follows"
      case .partnerAnswers: "Robin answers while you wait"
      }
    }

    fileprivate var isHidden: Bool { self == .hidden || self == .hiddenMessage }

    /// How the day stands when Us opens, and after an answer has landed on the open screen.
    fileprivate var days: (opening: Self, later: Self?) {
      switch self {
      case .sealBreaks, .firstSeal: (.partnerFirst, .words)
      case .partnerAnswers: (.waiting, .unopened)
      default: (self, nil)
      }
    }

    fileprivate var scenario: DeveloperScenario {
      DeveloperScenario(
        rawValue, "Us · today's exchange, \(title)",
        "Both have answered today's question. Tap the note for the chat, and react and write there", .questions
      ) { _ in DeveloperLocalFlowHost(seed: .paired, homeLaunch: .duringReveal, exchange: self) }
    }
  }

  nonisolated extension DeveloperScenario {
    static let dailyExchange: [DeveloperScenario] = DeveloperDailyExchange.allCases.map(\.scenario) + [
      dailyExchangeCards
    ]

    static let dailyExchangeCards = DeveloperScenario(
      "us-exchange-cards", "Us · today's exchange, all the notes",
      "The note in one state after another. Nothing opens from here", .questions
    ) { _ in DeveloperDailyExchangeCards() }
  }

  /// `DailyPromptNote` in its states under each other, and one that no local flow can reach: this
  /// person's own answer has not been sent.
  private struct DeveloperDailyExchangeCards: View {
    private let kinds: [DeveloperDailyExchange] = [
      .short, .words, .long, .longWord, .firstDay, .reacted, .partnerWrote, .replied, .unopened, .hidden,
      .hiddenMessage, .waiting,
    ]

    private var unsent: DailyChallengeCardState {
      var state = DeveloperDailyExchangeFixture(.unopened).cardState
      state.isOwnAnswerUnsent = true
      return state
    }

    var body: some View {
      PaeoniaReadableScroll(maxWidth: 560) {
        VStack(spacing: PaeoniaSpacing.space16) {
          ForEach(kinds, id: \.self) { kind in
            DailyPromptCard(
              state: DeveloperDailyExchangeFixture(kind).cardState, partnerName: "Robin", ownName: "Alex")
          }
          DailyPromptCard(state: unsent, partnerName: "Robin", ownName: "Alex")
        }
        .padding(.vertical, PaeoniaSpacing.space20)
      }
      .background(.paeoniaBackgroundPrimary)
      .preferredColorScheme(.dark)
    }
  }

  /// The chat, outbox and today's question of one `DeveloperDailyExchange`.
  @MainActor
  struct DeveloperDailyExchangeFlow {
    let chat: ThreadChatService
    let sync: PaeoniaSyncService
    let today: DailyChallengeLoadResult
    /// The day after an answer has landed on the open screen.
    let todayLater: DailyChallengeLoadResult?
    private let kind: DeveloperDailyExchange
    private let gateway: DeveloperDailyExchangeGateway
    private let cache: InMemoryThreadChatCache

    init(_ kind: DeveloperDailyExchange, pending: any PendingSyncOperationPersisting) {
      self.kind = kind
      let me = DeveloperScenarioFixture.currentUserID
      cache = InMemoryThreadChatCache(
        hiddenExchanges: kind.isHidden ? [me: DeveloperDailyExchangeFixture.instanceID] : [:],
        // An earlier question had the line about hiding, except on the first day.
        hidingTips: kind == .firstDay ? [:] : [me: UUID()])
      let fixture = DeveloperDailyExchangeFixture(kind.days.later ?? kind)
      gateway = DeveloperDailyExchangeGateway(fixture)
      chat = ThreadChatService(gateway: gateway, cache: cache, pendingOperationStore: pending)
      sync = PaeoniaSyncService(
        streams: [
          PendingSyncOperationDrainStream(handlers: [
            CreateChatThreadOperationHandler(gateway: gateway, cache: cache),
            SendChatMessageOperationHandler(gateway: gateway, cache: cache),
          ])
        ],
        stateStore: InMemorySyncStateRepository(),
        pendingOperationStore: pending,
        localPrivacyPurger: NoOpLocalPrivacyPurger()
      )
      today = DeveloperDailyExchangeFixture(kind.days.opening).today
      todayLater = kind.days.later == nil ? nil : fixture.today
    }

    /// Puts the chat on this phone as the live feeds do, then plays what happens later.
    func run() async {
      if kind == .notSent {
        await cache.saveMessages(
          [DeveloperDailyExchangeFixture.unsentReply], ownerUserID: DeveloperScenarioFixture.currentUserID,
          subjectID: DeveloperDailyExchangeFixture.questionID)
      }
      await receive()
      if kind == .partnerRead { await read() }
      guard kind == .partnerWrites else { return }
      try? await Task.sleep(for: .seconds(12))
      guard !Task.isCancelled else { return }
      await gateway.partnerWrites()
      await receive()
    }

    /// The chat was opened, so its messages are on this phone and read.
    private func read() async {
      let owner = DeveloperScenarioFixture.currentUserID
      let messages = try? await chat.refreshMessages(
        ownerUserID: owner, subjectID: DeveloperDailyExchangeFixture.questionID,
        threadID: DeveloperDailyExchangeGateway.threadID)
      guard let newest = messages?.last else { return }
      await chat.markThreadRead(
        ownerUserID: owner, threadID: DeveloperDailyExchangeGateway.threadID,
        through: ThreadChatMessageCursor(createdAt: newest.createdAt, messageID: newest.id))
    }

    private func receive() async {
      let owner = DeveloperScenarioFixture.currentUserID
      _ = try? await chat.refreshThreadSummaries(ownerUserID: owner)
      _ = try? await chat.refreshRounds(
        ownerUserID: owner, coupleID: DeveloperScenarioFixture.coupleID,
        questionID: DeveloperDailyExchangeFixture.questionID)
      LocalStoreChanges.post(.threadChat, ownerUserID: owner)
    }
  }

  /// Today's question, both answers and what the couple has said about them.
  private nonisolated struct DeveloperDailyExchangeFixture: Sendable {
    static let questionID = UUID(uuidString: "e1000000-0000-4000-8000-000000000001") ?? UUID()
    static let instanceID = UUID(uuidString: "e1000000-0000-4000-8000-000000000002") ?? UUID()
    private static let ownAnswerID = UUID(uuidString: "e1000000-0000-4000-8000-000000000003") ?? UUID()
    private static let partnerAnswerID = UUID(uuidString: "e1000000-0000-4000-8000-000000000004") ?? UUID()
    private static let dayID = DeveloperScenarioDailyFixture.coupleDayID
    private static let me = DeveloperScenarioFixture.currentUserID
    private static let partner = DeveloperScenarioFixture.partnerUserID
    private static let couple = DeveloperScenarioFixture.coupleID

    let questions: [DailyQuestionRow]
    let details: [DailyAnswerDetailRow]
    let reactions: [DailyAnswerReaction]
    let messages: [ThreadChatMessage]

    private let kind: DeveloperDailyExchange
    private let now = Date.now

    init(_ kind: DeveloperDailyExchange) {
      self.kind = kind
      var details = kind == .partnerFirst ? [] : [Self.ownAnswer(at: now.addingTimeInterval(-3_000))]
      if kind != .waiting { details.append(Self.partnerAnswer(kind, at: now.addingTimeInterval(-2_400))) }
      self.details = details
      var questions = [Self.today(kind, details: details, now: now)]
      if kind == .earlierWaits { questions.append(Self.earlier(now: now)) }
      self.questions = questions
      reactions = switch kind {
      case .reacted: [DailyAnswerReaction(answerID: Self.partnerAnswerID, userID: Self.me, emoji: "❤️")]
      case .partnerReacted: [DailyAnswerReaction(answerID: Self.ownAnswerID, userID: Self.partner, emoji: "😂")]
      default: []
      }
      messages = switch kind {
      case .replied:
        [Self.message(Self.reply, by: Self.me, at: now.addingTimeInterval(-1_200))]
      case .partnerWrote, .partnerRead, .hiddenMessage:
        [
          Self.message(Self.reply, by: Self.me, at: now.addingTimeInterval(-1_200)),
          Self.message(Self.partnerReply, by: Self.partner, at: now.addingTimeInterval(-600)),
        ]
      default: []
      }
    }

    var today: DailyChallengeLoadResult {
      DailyChallengeLoadResult(
        snapshot: .make(currentUserID: Self.me, rows: questions, answerDetails: details),
        streak: CoupleStreak(
          currentCount: 6, longestCount: 12, lastQualifiedDate: "2026-07-15", restoreAvailable: false,
          restorableCount: 0, restoreDeadline: nil))
    }

    /// What the view model says once it has read this.
    var cardState: DailyChallengeCardState {
      let snapshot = today.snapshot
      var state = snapshot.homeCardState
      let exchange = snapshot.todayQuestion.flatMap { question in
        DailyQuestionExchange(
          question: question,
          participants: DailyChallengeParticipants(
            currentUserID: Self.me, partnerUserID: Self.partner, partnerDisplayName: "Robin"),
          seen: [],
          chat: DailyQuestionExchange.Chat(
            summary: DeveloperDailyExchangeGateway.summary(of: messages),
            isUnread: kind != .partnerRead && messages.last?.senderUserID == Self.partner, messages: messages,
            reactions: Dictionary(grouping: reactions) { ThreadChatItemID.answer($0.answerID) }
              .mapValues { $0.map(\.reaction) }))
      }
      if kind.isHidden {
        state.hiddenExchange = .init(hasUnreadMessage: exchange?.hasUnreadMessage == true)
      } else {
        state.exchange = exchange
        state.showsHidingTip = kind == .firstDay
      }
      return state
    }

    static var unsentReply: ThreadChatMessage {
      var message = message(reply, by: me, at: .now.addingTimeInterval(-60))
      message.delivery = .failed
      return message
    }

    static var partnerReply: String {
      words("Haha, I had no idea you could hear me", "Haha, jeg ante ikke at du hørte meg")
    }

    private static var reply: String {
      words("You do it every time you make coffee", "Du gjør det hver gang du lager kaffe")
    }

    static func message(_ body: String, by sender: UUID, at date: Date) -> ThreadChatMessage {
      ThreadChatMessage(
        id: UUID(), threadID: DeveloperDailyExchangeGateway.threadID, subjectID: questionID, senderUserID: sender,
        body: body, createdAt: date, clientOperationID: UUID(), delivery: .sent)
    }

    /// What Robin says is in the app's language, so a screenshot in Bokmål reads as one screen.
    private static func words(_ english: String, _ norwegian: String) -> String {
      Bundle.main.preferredLocalizations.first == "nb" ? norwegian : english
    }

    private static func ownAnswer(at date: Date) -> DailyAnswerDetailRow {
      DailyAnswerDetailRow(
        coupleDayID: dayID, instanceID: instanceID, answerUserID: me, answerID: ownAnswerID, answeredAt: date,
        isOwnAnswer: true, canViewAnswer: true,
        textBody: words("Your scarf on the chair, still here.", "Skjerfet ditt på stolen, det henger her ennå."),
        selectedUserID: nil, mediaAssetIDs: [])
    }

    private static func partnerAnswer(_ kind: DeveloperDailyExchange, at date: Date) -> DailyAnswerDetailRow {
      let text: String? = switch kind {
      case .long:
        words(
          "On the tram home I sat across from two old people sharing one pair of earphones, and she kept "
            + "tapping the beat on his knee. I thought about us in the kitchen in Trondheim, that winter the "
            + "heating broke and we danced to stay warm. I want that when we are eighty.",
          "På trikken hjem satt jeg overfor to gamle som delte ett par ørepropper, og hun trommet takten på "
            + "kneet hans. Jeg tenkte på oss på kjøkkenet i Trondheim, den vinteren varmen røk og vi danset "
            + "for å holde oss varme. Det vil jeg ha når vi er åtti.")
      case .short: words("Your laugh", "Latteren din")
      case .longWord: words("Supercalifragilisticexpialidocious", "Menneskerettighetsorganisasjonene")
      case .photo: words("The bakery put the lights up", "Bakeriet har hengt opp lysene")
      case .voice, .partnerFirst: nil
      case .choice: words("But only if you carry the bags", "Men bare hvis du bærer bagasjen")
      default: words("You humming while you made coffee", "At du nynnet mens du lagde kaffe")
      }
      return DailyAnswerDetailRow(
        coupleDayID: dayID, instanceID: instanceID, answerUserID: partner, answerID: partnerAnswerID, answeredAt: date,
        isOwnAnswer: false, canViewAnswer: kind != .partnerFirst, textBody: text, selectedUserID: nil,
        mediaAssetIDs: kind == .photo || kind == .voice ? [DeveloperMailFixture.photo] : [],
        selectedOption: kind == .choice ? .second : nil)
    }

    private static func today(
      _ kind: DeveloperDailyExchange, details: [DailyAnswerDetailRow], now: Date
    ) -> DailyQuestionRow {
      let choice = kind == .choice
      let theirs = details.first { !$0.isOwnAnswer }
      var row = row(
        day: dayID, instance: instanceID, question: questionID, start: Calendar.current.startOfDay(for: now),
        prompt: choice
          ? ("A cabin in the snow, or a city by the sea?", "Hytte i snøen, eller by ved havet?")
          : ("What small moment made you think of your partner today?",
             "Hvilket lite øyeblikk fikk deg til å tenke på partneren din i dag?"),
        short: choice ? ("Snow or sea", "Snø eller hav") : ("A small moment today", "Et lite øyeblikk i dag"),
        kinds: kind == .photo ? [.photo, .text] : kind == .voice ? [.voice, .text] : [.text],
        own: details.first { $0.isOwnAnswer }, theirs: theirs)
      if kind != .unopened, kind != .partnerFirst { row.partnerAnswerSeenAt = theirs?.answeredAt }
      if choice {
        row.optionAEN = "A cabin in the snow"
        row.optionBEN = "A city by the sea"
        row.optionANB = "Hytte i snøen"
        row.optionBNB = "By ved havet"
      }
      return row
    }

    /// Yesterday's question, which Robin answered and this person did not.
    private static func earlier(now: Date) -> DailyQuestionRow {
      let start = Calendar.current.startOfDay(for: now).addingTimeInterval(-86_400)
      return row(
        day: UUID(), instance: UUID(), question: UUID(), start: start,
        prompt: ("What is a favourite memory of the two of you from this month?",
                 "Hva er et favorittminne av dere to fra denne måneden?"),
        short: ("A favourite memory", "Et favorittminne"), kinds: [.text], own: nil,
        theirs: partnerAnswer(.words, at: start.addingTimeInterval(70_000)), isToday: false)
    }

    // swiftlint:disable:next function_parameter_count
    private static func row(
      day: UUID, instance: UUID, question: UUID, start: Date, prompt: (en: String, nb: String),
      short: (en: String, nb: String), kinds: [DailyChallengeAnswerKind], own: DailyAnswerDetailRow?,
      theirs: DailyAnswerDetailRow?, isToday: Bool = true
    ) -> DailyQuestionRow {
      let date = start.formatted(.iso8601.year().month().day().timeZone(separator: .omitted))
      return DailyQuestionRow(
        coupleDayID: day, coupleID: couple, localDate: String(date.prefix(10)), effectiveLocalDate: nil,
        startsAt: start, endsAt: start.addingTimeInterval(86_400), instanceID: instance, instanceStatus: "active",
        questionID: question, questionVersionID: UUID(), questionKey: "developer_exchange", promptEN: prompt.en,
        shortPromptEN: short.en, promptNB: prompt.nb, shortPromptNB: short.nb, answerKinds: kinds,
        ownAnswerID: own?.answerID, ownAnsweredAt: own?.answeredAt, partnerAnswerID: theirs?.answerID,
        partnerAnsweredAt: theirs?.answeredAt, canViewPartnerAnswer: own != nil && theirs != nil,
        isCurrentDay: isToday, chatAvailable: own != nil && theirs != nil)
    }
  }

  /// The server's side of the question's chat: one thread, its messages and the reactions.
  private actor DeveloperDailyExchangeGateway: ThreadChatGateway {
    static let threadID = UUID(uuidString: "e1000000-0000-4000-8000-000000000005") ?? UUID()
    private let fixture: DeveloperDailyExchangeFixture
    private var messages: [ThreadChatMessage]
    private var reactions: [DailyAnswerReaction]

    init(_ fixture: DeveloperDailyExchangeFixture) {
      self.fixture = fixture
      messages = fixture.messages
      reactions = fixture.reactions
    }

    static func summary(of messages: [ThreadChatMessage]) -> ThreadChatSummary? {
      guard let first = messages.first, let last = messages.last else { return nil }
      return ThreadChatSummary(
        threadID: threadID, coupleID: DeveloperScenarioFixture.coupleID,
        subject: .question(DeveloperDailyExchangeFixture.questionID), createdAt: first.createdAt,
        updatedAt: last.createdAt, lastMessageID: last.id, lastMessageAt: last.createdAt,
        lastMessageSenderUserID: last.senderUserID, lastMessageBody: last.body)
    }

    func partnerWrites() {
      messages.append(
        DeveloperDailyExchangeFixture.message(
          DeveloperDailyExchangeFixture.partnerReply, by: DeveloperScenarioFixture.partnerUserID, at: .now))
    }

    func loadThreadSummaryPage(after _: ThreadSummaryCursor?) -> ThreadSummaryPage {
      guard let summary = Self.summary(of: messages) else { return ThreadSummaryPage(changes: [], cursor: nil) }
      return ThreadSummaryPage(
        changes: [ThreadSummaryPage.Change(threadID: Self.threadID, summary: summary)],
        cursor: ThreadSummaryCursor(
          coupleID: summary.coupleID, updatedAt: summary.updatedAt, threadID: summary.threadID))
    }

    func loadMessages(
      threadID _: UUID, subjectID _: UUID, before _: ThreadChatMessageCursor?
    ) -> ThreadChatMessagePage {
      ThreadChatMessagePage(messages: messages, hasMore: false)
    }

    func loadRounds(coupleID _: UUID, questionID: UUID) -> DailyQuestionChatRoundsRow {
      DailyQuestionChatRoundsRow(
        threadID: messages.isEmpty ? nil : Self.threadID,
        questions: fixture.questions.filter { $0.questionID == questionID }, answerDetails: fixture.details,
        reactions: reactions)
    }

    func createThreadWithMessage(
      _ payload: CreateChatThreadPayload, mediaAssetIDs _: [UUID], operation: SyncClientOperation
    ) -> ThreadChatMessageResponse {
      record(payload.body, operation: operation)
    }

    func sendMessage(
      threadID _: UUID, payload: SendChatMessagePayload, mediaAssetIDs _: [UUID], operation: SyncClientOperation
    ) -> ThreadChatMessageResponse {
      record(payload.body, operation: operation)
    }

    func setReaction(on item: ThreadChatItemID, emoji: String?) {
      guard case let .answer(answerID) = item else { return }
      let me = DeveloperScenarioFixture.currentUserID
      reactions.removeAll { $0.answerID == answerID && $0.userID == me }
      if let emoji { reactions.append(DailyAnswerReaction(answerID: answerID, userID: me, emoji: emoji)) }
    }

    private func record(_ body: String, operation: SyncClientOperation) -> ThreadChatMessageResponse {
      let message = DeveloperDailyExchangeFixture.message(
        body, by: DeveloperScenarioFixture.currentUserID, at: operation.localCreatedAt)
      messages.append(message)
      return ThreadChatMessageResponse(threadID: Self.threadID, messageID: message.id)
    }
  }
#endif
