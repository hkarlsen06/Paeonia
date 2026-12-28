#if DEBUG
  import SwiftUI

  /// The partner's avatar over the real paired app, for screenshots and the presence journey. Each
  /// scenario brings a partner who stays where the scenario puts them.
  nonisolated extension DeveloperScenario {
    static let presence: [DeveloperScenario] = [
      presenceUsTab, presenceBusy, presenceLimited, presencePlaying, presenceMessage, presenceTyping,
      presenceWrites, presenceTucked, presenceOverCover,
      presenceInChat, presenceLetter, presenceUnread, presencePillGame, presencePillDrawing, presencePillRound,
      presencePillTodaysQuestion, presenceAway, presenceLeaves, presenceOpenedJustUs, presenceOpenedGameChat,
      presenceYourTurn, presenceYourTurnBanner,
      presenceMemoryPhoto, presenceSeesYou, localFlowPresence, localFlowPresenceActivity, localFlowMapStatus,
      localFlowPresenceGameChat,
    ]

    static let presenceUsTab = DeveloperScenario(
      "presence-us-tab", "Presence · Robin is here", "Robin's picture over Us while you both have the app open",
      .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.tab(.us))) }

    static let presenceBusy = DeveloperScenario(
      "presence-busy", "Presence · Robin is busy", "Robin has Us open and is busy for two hours", .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.tab(.us)), reading: DeveloperPartnerStatusFixture.busy) }

    static let presenceLimited = DeveloperScenario(
      "presence-limited", "Presence · Only Robin's time",
      "Robin shares neither battery nor weather. Tap the name to see the time", .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.tab(.us)), reading: DeveloperPartnerStatusFixture.none) }

    static let presencePlaying = DeveloperScenario(
      "presence-playing", "Presence · Robin plays Mind Meld",
      "Robin is in Mind Meld and writes there, and the toolbar is open with Call and Message", .presence
    ) { _ in
      DeveloperPresenceFlow(partner: .at(.game(.mindMeld)), mode: .expanded(pending: nil), partnerWrites: true)
    }

    static let presenceMessage = DeveloperScenario(
      "presence-message", "Presence · Robin's message",
      "Robin writes in Just us, and the message shows beside the picture instead of a banner", .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.chat(.couple)), notice: DeveloperPresenceFixture.message) }

    static let presenceTyping = DeveloperScenario(
      "presence-typing", "Presence · Robin types", "Robin types in Just us", .presence
    ) { _ in DeveloperPresenceFlow(partner: .here(PartnerPresence(place: .chat(.couple), typing: .couple))) }

    static let presenceWrites = DeveloperScenario(
      "presence-writes", "Presence · Robin types and writes",
      "Robin types, sends two messages and stops, over and over, on whichever screen you open", .presence
    ) { _ in DeveloperPresenceWriting() }

    static let presenceTucked = DeveloperScenario(
      "presence-tucked", "Presence · tucked away",
      "The picture thrown past the right edge, with a dot for Robin's message, which a banner says", .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: .at(.chat(.couple)), mode: .tucked(edge: .trailing, pending: nil), partnerWrites: true)
    }

    static let presenceOverCover = DeveloperScenario(
      "presence-over-cover", "Presence · over the answer flow",
      "Today's question is open, so Robin's picture is a tab with a dot for the message a banner says",
      .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: .at(.chat(.couple)), launchLink: "paeonia://daily/today", partnerWrites: true)
    }

    static let presenceInChat = DeveloperScenario(
      "presence-in-chat", "Presence · in Just us",
      "Robin is in Just us too, and the open toolbar keeps clear of the composer", .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: .at(.chat(.couple)), mode: .expanded(pending: nil), launchLink: "paeonia://chat")
    }

    static let presenceLetter = DeveloperScenario(
      "presence-letter", "Presence · Robin's letter",
      "Robin sends a letter while you both have the app open, and the picture says so instead of a banner",
      .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.tab(.us)), pushNotice: DeveloperPresenceFixture.letterPush) }

    static let presenceUnread = DeveloperScenario(
      "presence-unread", "Presence · Robin writes in Mind Meld",
      "Robin's message grows out of the picture, goes back in after a few seconds, and leaves a count", .presence
    ) { _ in
      DeveloperPresenceFlow(partner: .at(.game(.mindMeld)), noticeDuration: .seconds(4), partnerWrites: true)
    }

    static let presencePillGame = DeveloperScenario(
      "presence-pill-game", "Presence · Robin in Dots and Boxes",
      "Robin is in Dots and Boxes. Tap the picture to see the game and join", .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.game(.dotsAndBoxes))) }

    static let presencePillDrawing = DeveloperScenario(
      "presence-pill-drawing", "Presence · Robin draws",
      "Robin has your drawing open. Tap the picture to join", .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.drawing)) }

    static let presencePillRound = DeveloperScenario(
      "presence-pill-round", "Presence · Robin answers a topic",
      "Robin is in a live topic round. Tap the picture to join", .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.round(DeveloperTopicRoundFixture.round(for: .fresh)))) }

    static let presencePillTodaysQuestion = DeveloperScenario(
      "presence-pill-todays-question", "Presence · Robin answers today's question",
      "Robin has today's question open. Tap the picture to join", .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.todaysQuestion)) }

    static let presenceAway = DeveloperScenario(
      "presence-away", "Presence · Robin is away",
      "Robin is out of the app, so the picture is gray, and the card says when Robin left", .presence
    ) { _ in
      DeveloperPresenceFlow(partner: .away(since: .now.addingTimeInterval(-24 * 60)), mode: .expanded(pending: nil))
    }

    static let presenceLeaves = DeveloperScenario(
      "presence-leaves", "Presence · Robin leaves the app",
      "Robin is in Ludo, then leaves the app a few seconds after it shows, and the picture turns gray", .presence
    ) { _ in
      DeveloperPresenceFlow(partner: .at(.game(.ludo)), later: .away(since: nil), noticeDuration: .seconds(5))
    }

    static let presenceOpenedJustUs = DeveloperScenario(
      "presence-opened-just-us", "Presence · Robin opens Just us",
      "Robin opens Just us a few seconds after the app shows, and its edge peeks in with Robin's face", .presence
    ) { _ in DeveloperPresenceFlow(partner: .at(.tab(.us)), later: .at(.chat(.couple))) }

    static let presenceOpenedGameChat = DeveloperScenario(
      "presence-opened-game-chat", "Presence · Robin opens Four in a Row's chat",
      "Robin opens Four in a Row's chat a few seconds after the board shows, and the chat peeks up with Robin's face",
      .presence
    ) { _ in
      let subject = GameChatSubject(coupleID: DeveloperScenarioFixture.coupleID, kind: .connectFour)
      return DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .connectFourPartnerTurn, launchLink: "paeonia://games/connect-four",
        avatarStories: .noStory,
        presence: DeveloperPresenceFixture.model(
          partner: .at(.game(.connectFour)), later: .at(.chat(.game(subject)))))
    }

    static let presenceYourTurn = DeveloperScenario(
      "presence-your-turn", "Presence · your turn on the Games tab",
      "Robin plays in Four in a Row a few seconds after Games shows, and the picture says it is your turn",
      .presence
    ) { _ in yourTurn(partner: .at(.game(.connectFour))) }

    static let presenceYourTurnBanner = DeveloperScenario(
      "presence-your-turn-banner", "Presence · your turn while Robin is hidden",
      "Robin hides their presence and plays in Four in a Row, and a banner says it is your turn", .presence
    ) { _ in yourTurn(partner: .hidden) }

    @MainActor private static func yourTurn(partner: PartnerState) -> some View {
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .connectFourPartnerTurn, launchLink: "paeonia://games",
        avatarStories: .noStory,
        presence: DeveloperPresenceFixture.model(partner: partner, noticeDuration: .seconds(5)),
        partnerMovesAfter: .seconds(6))
    }

    static let presenceMemoryPhoto = DeveloperScenario(
      "presence-memory-photo", "Presence · Robin on another photo",
      "You both have the same memory open, and Robin's face sits at the edge toward the photo Robin looks at",
      .presence
    ) { _ in DeveloperPresenceMemoryPhoto() }

    static let presenceSeesYou = DeveloperScenario(
      "presence-sees-you", "Presence · Robin sees you too",
      "Once, a moment after Us shows, Robin's picture says that Robin sees when you're here. Tap it for the setting",
      .presence
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, homeLaunch: .duringReveal, avatarStories: .noStory,
        presence: DeveloperPresenceFixture.model(
          partner: .at(.tab(.us)), noticeDuration: .seconds(5), saysPartnerSeesYou: true))
    }

    static let localFlowPresence = DeveloperScenario(
      "local-flow-presence", "Local flow · Robin in Mind Meld",
      "Tap Robin's picture over Us, open Just us from Message, and join Robin's game from the status card",
      .localFlows
    ) { _ in DeveloperPresenceFlow(partner: .at(.game(.mindMeld)), noticeDuration: .seconds(5)) }

    static let localFlowPresenceActivity = DeveloperScenario(
      "local-flow-presence-activity", "Local flow · Robin opens Mind Meld",
      "Robin moves from Games into Mind Meld. Join from the brief label or from the picture after it fades.",
      .localFlows
    ) { _ in
      DeveloperPresenceFlow(
        partner: .at(.tab(.games)), later: .at(.game(.mindMeld)), launchLink: "paeonia://memories")
    }

    static let localFlowMapStatus = DeveloperScenario(
      "local-flow-map-status", "Local flow · Robin's status on the map",
      "Tap Robin's battery or temperature to bring the status card out from the edge", .localFlows
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, homeLaunch: .duringReveal, avatarStories: .noStory,
        presence: DeveloperPresenceFixture.model(
          partner: .away(since: nil), mode: .tucked(edge: .trailing, pending: nil)))
    }

    static let localFlowPresenceGameChat = DeveloperScenario(
      "local-flow-presence-game-chat", "Local flow · Message in Four in a Row",
      "Message from Robin's picture opens the game's chat over the board, and Message again opens Just us",
      .localFlows
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .connectFourPartnerTurn, launchLink: "paeonia://games/connect-four",
        avatarStories: .noStory,
        presence: DeveloperPresenceFixture.model(partner: .at(.game(.connectFour))))
    }
  }

  extension PartnerState {
    /// The partner here, at `place`.
    static func at(_ place: AppPlace) -> PartnerState {
      .here(PartnerPresence(place: place))
    }
  }

  nonisolated enum DeveloperPresenceFixture {
    static let message = PresenceNotice.message(
      PresenceMessageNotice(
        messageID: UUID(uuidString: "9e5e9ce0-0000-4000-8000-000000000001") ?? UUID(), chat: .couple,
        preview: longText))

    static let longText = "Are you coming home soon? I made too much pasta 🍝"

    /// The push a letter sends, as it arrives while the app is open.
    static let letterPush = PaeoniaForegroundNotice(
      title: "Robin sent you a letter", message: "Open it in the Us tab.", deepLink: .mail(letterID: nil),
      showsPartnerAvatar: true, isPartnersDoing: true)

    /// A model whose partner is always `partner`. Screenshot scenarios keep a notice on screen for
    /// an hour.
    @MainActor
    static func model(
      partner: PartnerState, later: PartnerState? = nil, mode: PresencePillMode = .avatar(notice: nil),
      noticeDuration: Duration = .seconds(3_600), saysPartnerSeesYou: Bool = false
    ) -> PartnerPresenceModel {
      model(
        feed: DeveloperPresenceFeed(partner: partner, later: later), mode: mode, noticeDuration: noticeDuration,
        saysPartnerSeesYou: saysPartnerSeesYou)
    }

    @MainActor
    static func model(
      feed: DeveloperPresenceFeed, mode: PresencePillMode = .avatar(notice: nil), noticeDuration: Duration,
      saysPartnerSeesYou: Bool = false
    ) -> PartnerPresenceModel {
      var hasSaidIt = !saysPartnerSeesYou
      return PartnerPresenceModel(
        gateway: DeveloperPartnerPresenceGateway(feed: feed),
        partnerSeesYouMark: PartnerSeesYouMark(isSet: { hasSaidIt }, set: { hasSaidIt = true }),
        noticeDuration: noticeDuration, mode: mode)
    }
  }

  /// The paired app with the partner's avatar. `notice` arrives a moment after the app shows, as a
  /// live message does, and `pushNotice` as a push that arrives while the app is open. The partner
  /// moves to `later` a few seconds after the app shows. `launchLink`
  /// opens as the app starts. Mind Meld is on Games, so Join opens it.
  private struct DeveloperPresenceFlow: View {
    @State private var model: PartnerPresenceModel
    /// When the partner left, for a partner who starts away.
    private let leftAt: Date?
    private let notice: PresenceNotice?
    private let pushNotice: PaeoniaForegroundNotice?
    private let launchLink: String?
    private let partnerWrites: Bool
    private let reading: PartnerStatusReading

    init(
      partner: PartnerState, later: PartnerState? = nil, mode: PresencePillMode = .avatar(notice: nil),
      notice: PresenceNotice? = nil,
      pushNotice: PaeoniaForegroundNotice? = nil, noticeDuration: Duration = .seconds(3_600),
      launchLink: String? = nil, partnerWrites: Bool = false,
      reading: PartnerStatusReading = DeveloperPartnerStatusFixture.shared
    ) {
      self.partnerWrites = partnerWrites
      var reading = reading
      if case .here = partner {
        reading.partnerInApp = true
        reading.partnerLastInAppAt = nil
      }
      self.reading = reading
      leftAt = if case let .away(since) = partner { since } else { nil }
      _model = State(
        initialValue: DeveloperPresenceFixture.model(
          partner: partner, later: later, mode: mode, noticeDuration: noticeDuration))
      self.notice = notice
      self.pushNotice = pushNotice
      self.launchLink = launchLink
    }

    var body: some View {
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .mindMeldWrite, launchLink: launchLink, avatarStories: .noStory,
        presence: model, partnerStatus: reading, partnerWritesAfter: partnerWrites ? .seconds(1.5) : nil)
        .task {
          if let leftAt {
            while !model.isShown, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
            model.lastInAppAt = leftAt
          }
          guard notice != nil || pushNotice != nil else { return }
          // A moment after the avatar shows, as a live notice would.
          while !model.isShown, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
          try? await Task.sleep(for: .seconds(1.5))
          guard !Task.isCancelled else { return }
          if let notice { model.receive(notice) }
          if let pushNotice { PaeoniaNotificationRouter.shared.presentForegroundNotice(pushNotice) }
        }
    }
  }

  /// The partner types in Just us, writes twice and stops, again and again, so each step can be watched on
  /// every screen that has the avatar.
  private struct DeveloperPresenceWriting: View {
    private static let start = PartnerPresence(place: .tab(.us))
    @State private var feed: DeveloperPresenceFeed
    @State private var model: PartnerPresenceModel

    init() {
      let feed = DeveloperPresenceFeed(partner: .here(Self.start))
      _feed = State(initialValue: feed)
      _model = State(initialValue: DeveloperPresenceFixture.model(feed: feed, noticeDuration: .seconds(3)))
    }

    var body: some View {
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .mindMeldWrite, avatarStories: .noStory, presence: model)
        .task {
          while !Task.isCancelled {
            await pause(2.5)
            feed.move(to: .here(PartnerPresence(place: .tab(.us), typing: .couple)))
            await pause(2)
            feed.move(to: .here(Self.start))
            write("Hei")
            await pause(1.5)
            write(DeveloperPresenceFixture.longText)
            await pause(3)
          }
        }
    }

    private func write(_ text: String) {
      model.receive(.message(PresenceMessageNotice(messageID: UUID(), chat: .couple, preview: text)))
    }

    private func pause(_ seconds: Double) async {
      try? await Task.sleep(for: .seconds(seconds))
    }
  }

  /// A memory with two photos open on the first, while Robin has the same memory open on the second.
  private struct DeveloperPresenceMemoryPhoto: View {
    @State private var model = DeveloperPresenceFixture.model(
      partner: .here(PartnerPresence(
        place: .memory(DeveloperMemoryGalleryFixture.memoryID),
        memoryPhoto: MemoryPhotoPlace(
          memoryID: DeveloperMemoryGalleryFixture.memoryID,
          mediaAssetID: DeveloperMemoryGalleryFixture.secondPhotoID))))

    var body: some View {
      DeveloperMemoryDetailScenarioView()
        .environment(model)
        .environment(\.threadChatContext, ThreadChatContext(participants: DeveloperCallFixture.participants))
        .environment(\.profilePhotoImageProvider, DeveloperAvatarPhotoProvider())
        .task { await model.run(coupleID: DeveloperScenarioFixture.coupleID) }
    }
  }

  /// The partner in a scenario, through the server's rooms only, as when no relay is set up. "Show
  /// when I'm here" hides them and brings them back as the server would. A partner with somewhere to go
  /// `later` goes there a few seconds after the first reading. A partner who is away left at the time
  /// the model's `lastInAppAt` says, which the scenario sets.
  @MainActor
  final class DeveloperPresenceFeed {
    private var partner: PartnerState
    private var later: PartnerState?
    private var showsPresence = true
    private var continuations: [UUID: AsyncStream<PartnerPresenceReading?>.Continuation] = [:]

    init(partner: PartnerState, later: PartnerState? = nil) {
      self.partner = partner
      self.later = later
    }

    private var reading: PartnerPresenceReading {
      PartnerPresenceReading(
        showsPresence: showsPresence, partnerShowsPresence: partner != .hidden,
        partner: showsPresence ? partner.presence : nil)
    }

    func add(_ continuation: AsyncStream<PartnerPresenceReading?>.Continuation, id: UUID) {
      continuations[id] = continuation
      continuation.yield(reading)
      guard let later else { return }
      self.later = nil
      Task {
        try? await Task.sleep(for: .seconds(4))
        move(to: later)
      }
    }

    func move(to partner: PartnerState) {
      self.partner = partner
      yieldReading()
    }

    func remove(id: UUID) {
      continuations[id] = nil
    }

    func setShowsPresence(_ shows: Bool) {
      showsPresence = shows
      yieldReading()
    }

    private func yieldReading() {
      for continuation in continuations.values {
        continuation.yield(reading)
      }
    }
  }

  nonisolated struct DeveloperPartnerPresenceGateway: PartnerPresenceGateway {
    let feed: DeveloperPresenceFeed

    func setInApp(_: Bool, isDrawing _: Bool, memoryPhoto _: MemoryPhotoPlace?) {}

    func setShowsPresence(_ shows: Bool) async -> Bool {
      await feed.setShowsPresence(shows)
      return shows
    }

    func readings(coupleID _: UUID) -> AsyncStream<PartnerPresenceReading?> {
      AsyncStream { continuation in
        let id = UUID()
        Task { @MainActor in feed.add(continuation, id: id) }
        continuation.onTermination = { _ in Task { @MainActor in feed.remove(id: id) } }
      }
    }

    @MainActor func openRelay(coupleID _: UUID) -> (any PresenceRelayLink)? { nil }
  }
#endif
