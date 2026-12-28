#if DEBUG
  import Foundation

  /// The production root, game, chat, cache and outbox with only the remote endpoint replaced.
  @MainActor
  struct DeveloperGameConversationFlow {
    let chat: ThreadChatService
    let sync: PaeoniaSyncService
    let games: GamesViewModel
    private let gateway: DeveloperGameConversationGateway
    private let boardGamesCache: any BoardGamesCaching
    private let boardGame: DeveloperBoardGameSetup?

    /// `games` is the game scenario whose state the Games tab shows. `finishedGameRuns` adds
    /// two runs of quick finished games to the Mind Meld chat, with a message between them.
    /// `coupleCalls` fills "Just us" with call rows, a call card or asks to talk
    /// (`DeveloperCallFixture.coupleChat`).
    init(
      pending: any PendingSyncOperationPersisting, games scenario: DeveloperScenario = .mindMeldWrite,
      result: GameConversationResult? = nil, finishedGameRuns: Bool = false,
      coupleCalls: DeveloperCallFixture.CoupleChatKind? = nil
    ) {
      let gateway = DeveloperGameConversationGateway(
        result: result ?? Self.historicalResult(), finishedGameRuns: finishedGameRuns, coupleCalls: coupleCalls,
        presence: DeveloperChatPresenceFeed())
      self.gateway = gateway
      let cache = InMemoryThreadChatCache()
      chat = ThreadChatService(gateway: gateway, cache: cache, pendingOperationStore: pending)
      sync = PaeoniaSyncService(
        streams: [
          PendingSyncOperationDrainStream(handlers: [
            CreateChatThreadOperationHandler(
              gateway: gateway, cache: cache, mediaUploadService: DeveloperChatMediaUpload()),
            SendChatMessageOperationHandler(
              gateway: gateway, cache: cache, mediaUploadService: DeveloperChatMediaUpload()),
          ])
        ],
        stateStore: InMemorySyncStateRepository(),
        pendingOperationStore: pending,
        localPrivacyPurger: NoOpLocalPrivacyPurger()
      )
      let dependencies = DeveloperGamesScenarioFactory.dependencies(for: scenario)
      games = GamesViewModel(dependencies: dependencies)
      boardGamesCache = dependencies.boardGamesCache
      boardGame = DeveloperBoardGamesFixture.setups(for: scenario).first
    }

    /// Plays the partner's next move in the scenario's board game, and tells the screens to read it
    /// again, as the board games feed does when a move arrives from the server.
    func playPartnerBoardMove() async {
      guard var setup = boardGame, let move = setup.partnerMove() else { return }
      setup.moves.append(move)
      setup.movedAt = .now
      await boardGamesCache.saveGame(setup.remoteGame(), ownerUserID: DeveloperGamesFixture.me)
      LocalStoreChanges.post(.games, ownerUserID: DeveloperGamesFixture.me)
    }

    func receivePartnerMessage() async {
      await gateway.receivePartnerMessage()
      _ = try? await chat.refreshThreadSummaries(
        ownerUserID: DeveloperScenarioFixture.currentUserID)
      try? await chat.refreshGameTimeline(
        ownerUserID: DeveloperScenarioFixture.currentUserID,
        subject: GameChatSubject(coupleID: DeveloperScenarioFixture.coupleID, kind: .mindMeld))
      LocalStoreChanges.post(.threadChat, ownerUserID: DeveloperScenarioFixture.currentUserID)
    }

    /// Adds a finished call's row to "Just us", as the server does when a call ends.
    func recordCall(_ call: ThreadChatCall) async {
      let owner = DeveloperScenarioFixture.currentUserID
      let threadID = await gateway.recordCall(call)
      _ = try? await chat.refreshThreadSummaries(ownerUserID: owner)
      _ = try? await chat.refreshMessages(
        ownerUserID: owner, subjectID: ThreadChatSubject.couple.id, threadID: threadID)
      LocalStoreChanges.post(.threadChat, ownerUserID: owner)
    }

    /// Plays the partner opening the Mind Meld chat, typing, then leaving, a few seconds apart.
    func playPartnerInChat() async {
      let steps: [ThreadChatPresence] = [
        .init(partnerIsInChat: true), .init(partnerIsInChat: true, partnerIsTyping: true),
        .init(partnerIsInChat: true), .none,
      ]
      for step in steps {
        gateway.presence.send(step)
        try? await Task.sleep(for: .seconds(4))
      }
    }

    private static func historicalResult() -> GameConversationResult? {
      guard let game = DeveloperMindMeldScenarioFactory.state(for: .mindMeldOver)?.current,
        case .mindMeld(let history)? = game.conversationResult,
        let historicalID = UUID(uuidString: "a9000000-0000-4000-8000-000000000001")
      else { return nil }
      return .mindMeld(
        RemoteMindMeldHistoryGame(
          id: historicalID,
          gameNumber: max(1, history.gameNumber - 1), state: history.state,
          endReason: history.endReason,
          endedByUserID: history.endedByUserID, createdAt: history.createdAt,
          endedAt: history.endedAt, meldNumber: history.meldNumber, rounds: history.rounds))
    }
  }

  /// The partner's presence in the local flow's chats, sent by the debug controls.
  @MainActor
  final class DeveloperChatPresenceFeed {
    private var continuations: [UUID: AsyncStream<ThreadChatPresence>.Continuation] = [:]
    private var latest = ThreadChatPresence.none

    func send(_ presence: ThreadChatPresence) {
      latest = presence
      for continuation in continuations.values { continuation.yield(presence) }
    }

    nonisolated func stream() -> AsyncStream<ThreadChatPresence> {
      AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
        let id = UUID()
        Task { @MainActor in
          continuations[id] = continuation
          continuation.yield(latest)
        }
        continuation.onTermination = { _ in Task { @MainActor in self.continuations[id] = nil } }
      }
    }
  }

  /// Accepts every file at once and keeps none.
  private nonisolated struct DeveloperChatMediaUpload: DailyAnswerMediaUploading {
    func uploadMedia(
      _: DailyAnswerUploadMedia, answerID _: UUID, coupleID _: UUID,
      reserveOperation _: SyncClientOperation, finalizeOperation _: SyncClientOperation
    ) -> UUID { UUID() }
  }

  private actor DeveloperGameConversationGateway: ThreadChatGateway {
    nonisolated let presence: DeveloperChatPresenceFeed
    private var summaries: [ThreadChatSummary] = []
    private var messages: [ThreadChatMessage] = []
    /// One thread per chat, such as the Mind Meld chat and the couple chat.
    private var threadIDs: [ThreadChatSubject: UUID] = [:]
    private let result: GameConversationResult?
    private var references: [GameChatResultReference] = []

    init(
      result: GameConversationResult?, finishedGameRuns: Bool,
      coupleCalls: DeveloperCallFixture.CoupleChatKind?, presence: DeveloperChatPresenceFeed
    ) {
      self.result = result
      self.presence = presence
      if let coupleCalls {
        let chat = DeveloperCallFixture.coupleChat(kind: coupleCalls)
        threadIDs[.couple] = chat.summary.threadID
        messages = chat.messages
        summaries = [chat.summary]
      }
      guard case .mindMeld(let game)? = result else { return }
      references = [
        GameChatResultReference(
          source: .mindMeld(game.id), finishedAt: result?.date ?? game.createdAt,
          key: game.id.uuidString.lowercased())
      ]
      guard finishedGameRuns else { return }
      let start = Calendar.current.startOfDay(for: .now).addingTimeInterval(10 * 60)
      // Five games before the message at 00:12:30 and four after it.
      let minutes = [0, 0, 1, 2, 2, 3, 36, 37, 58]
      references = minutes.enumerated().compactMap { index, minute in
        guard let id = UUID(uuidString: String(format: "a9100000-0000-4000-8000-%012d", index)) else { return nil }
        return GameChatResultReference(
          source: .mindMeld(id), finishedAt: start.addingTimeInterval(TimeInterval(minute * 60 + index)),
          key: id.uuidString.lowercased())
      }
      let subject = ThreadChatSubject.game(
        GameChatSubject(coupleID: DeveloperScenarioFixture.coupleID, kind: .mindMeld))
      let threadID = UUID()
      let message = ThreadChatMessage(
        id: UUID(), threadID: threadID, subjectID: subject.id, senderUserID: DeveloperScenarioFixture.currentUserID,
        body: "How did you get that one?", createdAt: start.addingTimeInterval(2 * 60 + 30),
        clientOperationID: UUID(), delivery: .sent, replyTo: nil)
      threadIDs[subject] = threadID
      messages.append(message)
      summaries += [
        ThreadChatSummary(
          threadID: threadID, coupleID: DeveloperScenarioFixture.coupleID, subject: subject,
          createdAt: message.createdAt, updatedAt: message.createdAt, lastMessageID: message.id,
          lastMessageAt: message.createdAt, lastMessageSenderUserID: message.senderUserID,
          lastMessageBody: message.body)
      ]
    }

    nonisolated func livePresence(coupleID _: UUID, subject _: ThreadChatSubject) -> AsyncStream<ThreadChatPresence> {
      presence.stream()
    }

    func loadThreadSummaryPage(after cursor: ThreadSummaryCursor?) -> ThreadSummaryPage {
      let changed = summaries.filter { summary in cursor.map { summary.updatedAt > $0.updatedAt } ?? true }
        .sorted { $0.updatedAt < $1.updatedAt }
      return ThreadSummaryPage(
        changes: changed.map { ThreadSummaryPage.Change(threadID: $0.threadID, summary: $0) },
        cursor: changed.last.map {
          ThreadSummaryCursor(coupleID: $0.coupleID, updatedAt: $0.updatedAt, threadID: $0.threadID)
        })
    }

    func receivePartnerMessage() {
      _ = record(
        body: "Your move!",
        subject: .game(
          GameChatSubject(coupleID: DeveloperScenarioFixture.coupleID, kind: .mindMeld)),
        coupleID: DeveloperScenarioFixture.coupleID, replyTo: nil,
        operation: SyncClientOperation(clientID: UUID(), clientSequence: 1, localCreatedAt: .now),
        senderUserID: DeveloperScenarioFixture.partnerUserID)
    }

    func recordCall(_ call: ThreadChatCall) -> UUID {
      let threadID = threadIDs[.couple] ?? UUID()
      append(
        ThreadChatMessage(
          id: UUID(), threadID: threadID, subjectID: ThreadChatSubject.couple.id,
          senderUserID: DeveloperScenarioFixture.currentUserID, body: "", createdAt: .now, clientOperationID: nil,
          delivery: .sent, call: call),
        subject: .couple, coupleID: DeveloperScenarioFixture.coupleID)
      return threadID
    }

    func loadGameResult(coupleID _: UUID, source: GameConversationSource) -> GameConversationResult?
    {
      references.contains { $0.source == source } ? result : nil
    }

    func loadGameTimeline(subject: GameChatSubject, before _: GameChatTimelineCursor?)
      -> GameChatTimeline
    {
      GameChatTimeline(
        threadID: summaries.first { $0.subject == .game(subject) }?.threadID,
        messages: messages.filter { $0.subjectID == subject.id },
        results: references.filter { $0.source.kind == subject.kind }, hasMore: false)
    }

    func loadMessages(threadID: UUID, subjectID _: UUID, before _: ThreadChatMessageCursor?)
      -> ThreadChatMessagePage
    {
      ThreadChatMessagePage(messages: messages.filter { $0.threadID == threadID }, hasMore: false)
    }

    func createThreadWithMessage(
      _ payload: CreateChatThreadPayload, mediaAssetIDs _: [UUID], operation: SyncClientOperation
    ) -> ThreadChatMessageResponse {
      record(
        body: payload.body, subject: payload.subject, coupleID: payload.coupleID,
        replyTo: payload.replyToGameResultSource.map(ThreadChatItemID.gameResult),
        operation: operation)
    }

    func sendMessage(
      threadID: UUID, payload: SendChatMessagePayload, mediaAssetIDs _: [UUID],
      operation: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
      guard let summary = summaries.first(where: { $0.threadID == threadID }) else {
        throw ThreadChatServiceError.unavailable
      }
      return record(
        body: payload.body, subject: summary.subject, coupleID: summary.coupleID,
        replyTo: payload.replyTo, operation: operation)
    }

    private func record(
      body: String, subject: ThreadChatSubject, coupleID: UUID,
      replyTo: ThreadChatItemID?, operation: SyncClientOperation,
      senderUserID: UUID = DeveloperScenarioFixture.currentUserID
    )
      -> ThreadChatMessageResponse
    {
      let threadID = threadIDs[subject] ?? UUID()
      let message = ThreadChatMessage(
        id: UUID(), threadID: threadID, subjectID: subject.id, senderUserID: senderUserID,
        body: body, createdAt: operation.localCreatedAt, clientOperationID: operation.id,
        delivery: .sent, replyTo: replyTo
      )
      append(message, subject: subject, coupleID: coupleID)
      return ThreadChatMessageResponse(threadID: threadID, messageID: message.id)
    }

    /// Adds `message` to its thread and makes it the thread's newest line.
    private func append(_ message: ThreadChatMessage, subject: ThreadChatSubject, coupleID: UUID) {
      guard let threadID = message.threadID else { return }
      threadIDs[subject] = threadID
      messages.append(message)
      let firstInThread = messages.first { $0.threadID == threadID } ?? message
      summaries.removeAll { $0.subject == subject }
      summaries.append(
        ThreadChatSummary(
          threadID: threadID, coupleID: coupleID, subject: subject,
          createdAt: firstInThread.createdAt, updatedAt: message.createdAt,
          lastMessageID: message.id, lastMessageAt: message.createdAt,
          lastMessageSenderUserID: message.senderUserID, lastMessageBody: message.body,
          lastMessageCall: message.call
        ))
    }
  }

  /// Local flows that open straight into a game, to see its chat panel over it.
  nonisolated extension DeveloperScenario {
    static let localFlowGameChatDrawing = DeveloperScenario(
      "local-flow-game-chat-drawing", "Local flow · chat over Draw & Guess",
      "Open the chat while Robin draws. The drawing stays in view above it", .localFlows
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .drawWatchingLive, launchLink: "paeonia://games/draw-and-guess")
    }

    static let localFlowGameChatBoard = DeveloperScenario(
      "local-flow-game-chat-board", "Local flow · chat over Four in a Row",
      "Open the chat on Robin's turn. The board stays in view above it", .localFlows
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .connectFourPartnerTurn, launchLink: "paeonia://games/connect-four")
    }

    static let localFlowGameChatFinishedRuns = DeveloperScenario(
      "local-flow-game-chat-finished-runs", "Local flow · many finished games in a chat",
      "The Mind Meld chat after nine quick games, with a message between two runs of them", .localFlows
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .mindMeldWrite, finishedGameRuns: true,
        launchLink: "paeonia://daily/game-chat?kind=mind_meld")
    }
  }
#endif
