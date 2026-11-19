#if DEBUG
  import Foundation
  import PencilKit

  /// Deterministic Exquisite corpse states for the scenarios. Alex is the
  /// signed-in person and Robin is the partner. Alex starts the odd creatures and
  /// Robin the even ones, so Alex drew the first head. Every date counts from
  /// `DeveloperScenarioFixture.now`.
  ///
  /// Every file is one of the preview drawings: a cat's head, a striped sweater,
  /// thin legs and three-toed feet. `drawing(forAsset:)` finds the drawing for an asset id.
  enum ExquisiteCorpseDeveloperFixture {
    nonisolated static let gameID = UUID(uuidString: "aaaaaaaa-0000-4000-8000-0000000000c1") ?? UUID()
    nonisolated static let me = DeveloperGamesFixture.me
    nonisolated static let partner = DeveloperGamesFixture.partner
    nonisolated static let now = DeveloperGamesFixture.now

    // MARK: Who draws what

    nonisolated static func starter(ofFigure number: Int) -> UUID {
      number.isMultiple(of: 2) ? partner : me
    }

    nonisolated static func drawer(ofFigure number: Int, partIndex: Int) -> UUID {
      let starter = starter(ofFigure: number)
      guard !partIndex.isMultiple(of: 2) else { return starter }
      return starter == me ? partner : me
    }

    nonisolated static func figureID(_ number: Int) -> UUID {
      ExquisiteCorpseIDs.figure(gameID: gameID, number: number)
    }

    nonisolated static func partID(figure number: Int, partIndex: Int) -> UUID {
      ExquisiteCorpseIDs.part(
        gameID: gameID,
        figureNumber: number,
        partIndex: partIndex,
        drawerID: drawer(ofFigure: number, partIndex: partIndex)
      )
    }

    // MARK: Files

    /// The file of a part, or its strip. The last two hex digits say which part
    /// and whether it is the strip, so the transfer can answer without a table.
    nonisolated static func assetID(figure number: Int, partIndex: Int, isStrip: Bool) -> UUID {
      let code = partIndex * 2 + (isStrip ? 1 : 0)
      return UUID(uuidString: String(format: "cccc0000-%04x-4000-8000-0000000000%02x", number, code)) ?? UUID()
    }

    /// The drawing behind an asset id of `assetID(figure:partIndex:isStrip:)`.
    @MainActor
    static func drawing(forAsset assetID: UUID) -> PKDrawing? {
      guard assetID.uuidString.lowercased().hasPrefix("cccc0000-"),
            let code = Int(assetID.uuidString.suffix(2), radix: 16),
            let kind = ExquisiteCorpsePartKind(rawValue: code / 2)
      else { return nil }
      let part = previewDrawing(kind)
      return code.isMultiple(of: 2) ? part : ExquisiteCorpseFold.strip(of: part)
    }

    @MainActor
    static func previewDrawing(_ kind: ExquisiteCorpsePartKind) -> PKDrawing {
      switch kind {
      case .head: ExquisiteCorpsePreviewDrawings.head
      case .body: ExquisiteCorpsePreviewDrawings.body
      case .legs: ExquisiteCorpsePreviewDrawings.legs
      case .feet: ExquisiteCorpsePreviewDrawings.feet
      }
    }

    // MARK: Pieces

    nonisolated static let ideas = [
      "a grandma", "a robot", "a very tired knight", "a cloud with opinions", "a fox in a raincoat", "a teapot",
    ].map { RemoteExquisiteCorpseIdea(id: "idea-\($0.replacingOccurrences(of: " ", with: "-"))", text: $0) }

    /// A part as this person may read it: their own, or any part of a finished creature.
    nonisolated static func part(
      figure number: Int,
      partIndex: Int,
      idea: String? = nil,
      isFinished: Bool
    ) -> RemoteExquisiteCorpsePart {
      let drawer = drawer(ofFigure: number, partIndex: partIndex)
      let isReadable = isFinished || drawer == me
      return RemoteExquisiteCorpsePart(
        id: partID(figure: number, partIndex: partIndex),
        partIndex: partIndex,
        drawerUserID: drawer,
        createdAt: now.addingTimeInterval(
          -Double(ExquisiteCorpsePartKind.allCases.count - partIndex) * 3_600 - Double(number) * 86_400
        ),
        stripMediaAssetID: ExquisiteCorpsePartKind(rawValue: partIndex)?.hasStrip == true
          ? assetID(figure: number, partIndex: partIndex, isStrip: true) : nil,
        drawingMediaAssetID: isReadable ? assetID(figure: number, partIndex: partIndex, isStrip: false) : nil,
        idea: isReadable ? idea.map { RemoteExquisiteCorpseIdea(id: "idea-\($0)", text: $0) } : nil
      )
    }

    nonisolated static func figure(
      _ number: Int,
      parts count: Int = ExquisiteCorpsePartKind.allCases.count,
      ideas: [String?] = [],
      name: String? = nil,
      isRevealSeen: Bool = true
    ) -> RemoteExquisiteCorpseFigure {
      let isFinished = count == ExquisiteCorpsePartKind.allCases.count
      let finishedAt = now.addingTimeInterval(-Double(number) * 86_400)
      return RemoteExquisiteCorpseFigure(
        id: figureID(number),
        number: number,
        starterUserID: starter(ofFigure: number),
        createdAt: finishedAt.addingTimeInterval(-7_200),
        finishedAt: isFinished ? finishedAt : nil,
        name: isFinished ? name : nil,
        myRevealSeenAt: isFinished && isRevealSeen ? finishedAt.addingTimeInterval(600) : nil,
        parts: (0..<count).map { index in
          let idea = ideas.indices.contains(index) ? ideas[index] : nil
          return part(figure: number, partIndex: index, idea: idea, isFinished: isFinished)
        }
      )
    }

    nonisolated static func game(
      figure number: Int,
      partIndex: Int,
      turn: UUID,
      figuresFinished: Int,
      version: Int = 5
    ) -> RemoteExquisiteCorpseGame {
      RemoteExquisiteCorpseGame(
        id: gameID,
        turnUserID: turn,
        turnStartedAt: now.addingTimeInterval(-600),
        figureID: partIndex == 0 ? nil : figureID(number),
        figureNumber: number,
        partIndex: partIndex,
        figuresFinished: figuresFinished,
        version: version,
        createdAt: now.addingTimeInterval(-86_400 * 14),
        updatedAt: now.addingTimeInterval(-600)
      )
    }

    nonisolated static func state(
      game: RemoteExquisiteCorpseGame?,
      current: RemoteExquisiteCorpseFigure? = nil,
      recent: [RemoteExquisiteCorpseFigure] = [],
      ideas: [RemoteExquisiteCorpseIdea] = []
    ) -> RemoteExquisiteCorpseState {
      RemoteExquisiteCorpseState(
        userID: me,
        partnerUserID: partner,
        coupleID: DeveloperScenarioFixture.coupleID,
        dataEpoch: "",
        game: game,
        currentFigure: current,
        recentFigures: recent,
        ideas: ideas
      )
    }

    // MARK: States

    /// Creature 1 is new and Alex draws its head.
    nonisolated static func headTurn() -> RemoteExquisiteCorpseState {
      state(game: game(figure: 1, partIndex: 0, turn: me, figuresFinished: 0), ideas: ideas)
    }

    /// Robin drew the head of creature 2, and Alex draws the body.
    nonisolated static func bodyTurn(figuresFinished: Int = 1, version: Int = 5) -> RemoteExquisiteCorpseState {
      state(
        game: game(figure: 2, partIndex: 1, turn: me, figuresFinished: figuresFinished, version: version),
        current: figure(2, parts: 1),
        recent: figuresFinished > 0 ? [figure(1, ideas: ["a cat", nil, "a flamingo", "duck feet"])] : [],
        ideas: ideas
      )
    }

    /// Alex drew the head of creature 3 and Robin the body. Alex draws the legs.
    nonisolated static func legsTurn(version: Int = 6) -> RemoteExquisiteCorpseState {
      state(
        game: game(figure: 3, partIndex: 2, turn: me, figuresFinished: 2, version: version),
        current: figure(3, parts: 2),
        recent: [figure(2)],
        ideas: ideas
      )
    }

    nonisolated static func feetTurn() -> RemoteExquisiteCorpseState {
      state(
        game: game(figure: 4, partIndex: 3, turn: me, figuresFinished: 3),
        current: figure(4, parts: 3),
        recent: [figure(3)],
        ideas: ideas
      )
    }

    /// Alex drew the head of creature 3, and Robin draws the body.
    nonisolated static func partnerBodyTurn(figuresFinished: Int = 2) -> RemoteExquisiteCorpseState {
      state(
        game: game(figure: 3, partIndex: 1, turn: partner, figuresFinished: figuresFinished),
        current: figure(3, parts: 1),
        recent: [figure(2)]
      )
    }

    /// Robin starts creature 4 and has drawn the head. Alex drew the body. Robin draws the legs.
    nonisolated static func partnerLegsTurn(figuresFinished: Int = 12) -> RemoteExquisiteCorpseState {
      state(
        game: game(figure: 4, partIndex: 2, turn: partner, figuresFinished: figuresFinished),
        current: figure(4, parts: 2),
        recent: [figure(3)]
      )
    }

    /// Alex drew the feet of creature 2 and has not named it yet.
    nonisolated static func unseenReveal(figuresFinished: Int = 2) -> RemoteExquisiteCorpseState {
      state(
        game: game(figure: 3, partIndex: 0, turn: me, figuresFinished: figuresFinished),
        recent: [figure(2, ideas: ["a cat", nil, "a flamingo", "duck feet"], isRevealSeen: false), figure(1)]
      )
    }

    /// Robin drew the feet of creature 3, named it and draws the next head. Alex
    /// has not seen it yet.
    nonisolated static func unseenRevealNamedByPartner() -> RemoteExquisiteCorpseState {
      state(
        game: game(figure: 4, partIndex: 0, turn: partner, figuresFinished: 3),
        recent: [
          figure(3, ideas: ["a robot", "a teapot", nil, "roller skates"], name: "Captain Teapot", isRevealSeen: false),
          figure(2, name: historyNames[2]),
          figure(1),
        ]
      )
    }

    /// The game does not exist yet.
    nonisolated static func notStarted() -> RemoteExquisiteCorpseState {
      state(game: nil)
    }

    // MARK: Overview

    /// The shared overview: the couple's settings, and Robin's heartbeat for this game.
    static func overview(partnerIsHere: Bool) -> RemoteGamesOverview {
      RemoteGamesOverview(
        userID: me,
        partnerUserID: partner,
        coupleID: DeveloperScenarioFixture.coupleID,
        settings: DeveloperGamesFixture.settings(),
        presence: partnerIsHere ? [
          RemoteGamePresence(
            kind: .exquisiteCorpse,
            myPresent: false,
            partnerPresent: true,
            lastInviteAt: nil
          ),
        ] : []
      )
    }

    @MainActor
    static func queuedFeet() -> ExquisiteCorpseSubmitPartPayload {
      func upload(_ data: Data, sequence: Int64) -> ExquisiteCorpseQueuedUpload {
        ExquisiteCorpseQueuedUpload(
          data: data,
          reserveOperation: SyncClientOperation(clientID: UUID(), clientSequence: sequence),
          finalizeOperation: SyncClientOperation(clientID: UUID(), clientSequence: sequence + 1)
        )
      }
      return ExquisiteCorpseSubmitPartPayload(
        gameID: gameID,
        figureID: figureID(4),
        partID: partID(figure: 4, partIndex: ExquisiteCorpsePartKind.feet.rawValue),
        partIndex: ExquisiteCorpsePartKind.feet.rawValue,
        coupleID: DeveloperScenarioFixture.coupleID,
        drawing: upload(ExquisiteCorpsePreviewDrawings.feet.dataRepresentation(), sequence: 101),
        strip: nil,
        idea: nil,
        createdAt: now.addingTimeInterval(-120)
      )
    }
  }

  extension ExquisiteCorpseDeveloperFixture {
    // MARK: History

    nonisolated private static let historyIdeas: [[String?]] = [
      ["a cat", nil, "a flamingo", "duck feet"],
      [nil, "a sweater", nil, nil],
      ["a robot", "a teapot", nil, "roller skates"],
    ]

    /// The names of creatures 1 to 12. Creatures 1 and 5 have none.
    nonisolated private static let historyNames: [Int: String] = [
      2: "Sir Wiggles", 3: "Mrs. Fluffington", 4: "Toast Lord", 6: "Captain Noodle", 7: "Wobbly Pete",
      8: "Gerald", 9: "Professor Beans", 10: "Sparkle Pants", 11: "The Duchess of Socks", 12: "Bob",
    ]

    /// Newest first, creature 12 down to creature 1.
    nonisolated static func historyFigures() -> [RemoteExquisiteCorpseFigure] {
      (1...12).reversed().map { number in
        figure(number, ideas: historyIdeas[number % historyIdeas.count], name: historyNames[number])
      }
    }

    /// The creatures this person has starred: 12, 9, 6 and 3.
    nonisolated static let historyStarredFigureIDs: Set<UUID> = Set([12, 9, 6, 3].map(figureID))

    /// The favorites of the "Our creatures" scenarios: the starred creatures.
    @MainActor
    static func favoritesStore() -> FavoritesStore {
      FavoritesStore.preloaded(
        ownerUserID: me,
        favorites: historyStarredFigureIDs.map { FavoriteRef(target: .corpseFigure($0), createdAt: now) }
      )
    }

    /// The server's answer for a page: creatures before the cursor, optionally
    /// only the starred ones. The tests use it too.
    nonisolated static func historyPage(
      from figures: [RemoteExquisiteCorpseFigure] = historyFigures(),
      starred: Set<UUID> = historyStarredFigureIDs,
      starredOnly: Bool,
      before: Int?,
      limit: Int
    ) -> RemoteExquisiteCorpseHistoryPage {
      let matching = figures.filter { figure in
        (before.map { figure.number < $0 } ?? true) && (!starredOnly || starred.contains(figure.id))
      }
      let page = Array(matching.prefix(limit))
      return RemoteExquisiteCorpseHistoryPage(
        figures: page,
        nextBeforeFigureNumber: matching.count > limit ? page.last?.number : nil
      )
    }
  }
#endif
