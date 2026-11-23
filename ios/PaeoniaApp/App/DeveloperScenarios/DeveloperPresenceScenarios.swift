#if DEBUG
  import SwiftUI

  /// The partner's avatar over the real paired app, for screenshots and the presence journey. Each
  /// scenario brings a partner who stays where the scenario puts them.
  nonisolated extension DeveloperScenario {
    static let presence: [DeveloperScenario] = [
      presenceUsTab, presencePlaying, presenceMessage, presenceTyping, presenceTucked, presenceOverCover,
      presenceInChat, presenceLetter, presenceUnread, presenceOpenedGame, presenceOpenedDrawing,
      presenceOpenedJustUs, presenceOpenedGameChat, presenceMemoryPhoto, localFlowPresence, localFlowPresenceGameChat,
    ]

    static let presenceUsTab = DeveloperScenario(
      "presence-us-tab", "Presence · Robin is here", "Robin's picture over Us while you both have the app open",
      .presence
    ) { _ in DeveloperPresenceFlow(partner: PartnerPresence()) }

    static let presencePlaying = DeveloperScenario(
      "presence-playing", "Presence · Robin plays Mind Meld",
      "Robin is in Mind Meld and writes there, and the toolbar is open with Call, Message and Join", .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: PartnerPresence(games: [.mindMeld]), mode: .expanded(pending: nil), partnerWrites: true)
    }

    static let presenceMessage = DeveloperScenario(
      "presence-message", "Presence · Robin's message",
      "Robin writes in Just us, and the message shows beside the picture instead of a banner", .presence
    ) { _ in DeveloperPresenceFlow(partner: PartnerPresence(chat: .couple), notice: DeveloperPresenceFixture.message) }

    static let presenceTyping = DeveloperScenario(
      "presence-typing", "Presence · Robin types", "Robin types in Just us", .presence
    ) { _ in DeveloperPresenceFlow(partner: PartnerPresence(chat: .couple, typing: .couple)) }

    static let presenceTucked = DeveloperScenario(
      "presence-tucked", "Presence · tucked away",
      "The picture thrown past the right edge, with a dot for Robin's message that came meanwhile", .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: PartnerPresence(chat: .couple), mode: .tucked(edge: .trailing, pending: nil),
        notice: DeveloperPresenceFixture.message)
    }

    static let presenceOverCover = DeveloperScenario(
      "presence-over-cover", "Presence · over the answer flow",
      "Today's question is open, so Robin's picture waits as a tab at the edge, with a dot for Robin's message",
      .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: PartnerPresence(chat: .couple), notice: DeveloperPresenceFixture.message,
        launchLink: "paeonia://daily/today")
    }

    static let presenceInChat = DeveloperScenario(
      "presence-in-chat", "Presence · in Just us",
      "Robin is in Just us too, and the open toolbar keeps clear of the composer", .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: PartnerPresence(chat: .couple), mode: .expanded(pending: nil), launchLink: "paeonia://chat")
    }

    static let presenceLetter = DeveloperScenario(
      "presence-letter", "Presence · Robin's letter",
      "Robin sends a letter while you both have the app open, and the picture says so instead of a banner",
      .presence
    ) { _ in DeveloperPresenceFlow(partner: PartnerPresence(), pushNotice: DeveloperPresenceFixture.letterPush) }

    static let presenceUnread = DeveloperScenario(
      "presence-unread", "Presence · Robin writes in Mind Meld",
      "Robin's message grows out of the picture, goes back in after a few seconds, and leaves a count", .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: PartnerPresence(games: [.mindMeld]), noticeDuration: .seconds(4), partnerWrites: true)
    }

    static let presenceOpenedGame = DeveloperScenario(
      "presence-opened-game", "Presence · Robin opens Dots and Boxes",
      "Robin opens Dots and Boxes, and the picture opens with Call, Message and Join until you tap it or join",
      .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: PartnerPresence(games: [.dotsAndBoxes]), notice: .openedGame(.dotsAndBoxes),
        noticeDuration: .seconds(5))
    }

    static let presenceOpenedDrawing = DeveloperScenario(
      "presence-opened-drawing", "Presence · Robin opens the drawing",
      "Robin opens your drawing, and the picture opens with Call, Message and Join until you tap it or join", .presence
    ) { _ in
      DeveloperPresenceFlow(
        partner: PartnerPresence(isDrawing: true), notice: .openedDrawing, noticeDuration: .seconds(5))
    }

    static let presenceOpenedJustUs = DeveloperScenario(
      "presence-opened-just-us", "Presence · Robin opens Just us",
      "Robin opens Just us a few seconds after the app shows, and its edge peeks in with Robin's face", .presence
    ) { _ in DeveloperPresenceFlow(partner: PartnerPresence(), later: PartnerPresence(chat: .couple)) }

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
          partner: PartnerPresence(games: [.connectFour]),
          later: PartnerPresence(games: [.connectFour], chat: .game(subject))))
    }

    static let presenceMemoryPhoto = DeveloperScenario(
      "presence-memory-photo", "Presence · Robin on another photo",
      "You both have the same memory open, and Robin's face sits at the edge toward the photo Robin looks at",
      .presence
    ) { _ in DeveloperPresenceMemoryPhoto() }

    static let localFlowPresence = DeveloperScenario(
      "local-flow-presence", "Local flow · Robin in Mind Meld",
      "Tap Robin's picture over Us, write in Just us from Message, and join Robin's game", .localFlows
    ) { _ in DeveloperPresenceFlow(partner: PartnerPresence(games: [.mindMeld]), noticeDuration: .seconds(5)) }

    static let localFlowPresenceGameChat = DeveloperScenario(
      "local-flow-presence-game-chat", "Local flow · Message in Four in a Row",
      "Message from Robin's picture opens the game's chat over the board, and Message again opens Just us",
      .localFlows
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .connectFourPartnerTurn, launchLink: "paeonia://games/connect-four",
        avatarStories: .noStory,
        presence: DeveloperPresenceFixture.model(partner: PartnerPresence(games: [.connectFour])))
    }
  }

  nonisolated enum DeveloperPresenceFixture {
    static let message = PresenceNotice.message(
      PresenceMessageNotice(
        messageID: UUID(uuidString: "9e5e9ce0-0000-4000-8000-000000000001") ?? UUID(), chat: .couple,
        preview: "Are you coming home soon? I made too much pasta 🍝"))

    /// The push a letter sends, as it arrives while the app is open.
    static let letterPush = PaeoniaForegroundNotice(
      title: "Robin sent you a letter", message: "Open it in the Us tab.", deepLink: .mail(letterID: nil),
      showsPartnerAvatar: true, isPartnersDoing: true)

    /// A model whose partner is always `partner`. Screenshot scenarios keep a notice on screen for
    /// an hour.
    @MainActor
    static func model(
      partner: PartnerPresence, later: PartnerPresence? = nil, mode: PresencePillMode = .avatar(notice: nil),
      noticeDuration: Duration = .seconds(3_600)
    ) -> PartnerPresenceModel {
      PartnerPresenceModel(
        gateway: DeveloperPartnerPresenceGateway(feed: DeveloperPresenceFeed(partner: partner, later: later)),
        noticeDuration: noticeDuration, mode: mode)
    }
  }

  /// The paired app with the partner's avatar. `notice` arrives a moment after the app shows, as a
  /// live message does, and `pushNotice` as a push that arrives while the app is open. The partner
  /// moves to `later` a few seconds after the app shows. `launchLink`
  /// opens as the app starts. Mind Meld is on Games, so Join opens it.
  private struct DeveloperPresenceFlow: View {
    @State private var model: PartnerPresenceModel
    private let notice: PresenceNotice?
    private let pushNotice: PaeoniaForegroundNotice?
    private let launchLink: String?
    private let partnerWrites: Bool

    init(
      partner: PartnerPresence, later: PartnerPresence? = nil, mode: PresencePillMode = .avatar(notice: nil),
      notice: PresenceNotice? = nil,
      pushNotice: PaeoniaForegroundNotice? = nil, noticeDuration: Duration = .seconds(3_600),
      launchLink: String? = nil, partnerWrites: Bool = false
    ) {
      self.partnerWrites = partnerWrites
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
        presence: model, partnerWritesAfter: partnerWrites ? .seconds(1.5) : nil)
        .task {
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

  /// A memory with two photos open on the first, while Robin has the same memory open on the second.
  private struct DeveloperPresenceMemoryPhoto: View {
    @State private var model = DeveloperPresenceFixture.model(
      partner: PartnerPresence(
        memoryPhoto: MemoryPhotoPlace(
          memoryID: DeveloperMemoryGalleryFixture.memoryID, mediaAssetID: DeveloperMemoryGalleryFixture.secondPhotoID)))

    var body: some View {
      DeveloperMemoryDetailScenarioView()
        .environment(model)
        .environment(\.threadChatContext, ThreadChatContext(participants: DeveloperCallFixture.participants))
        .environment(\.profilePhotoImageProvider, DeveloperAvatarPhotoProvider())
        .task { await model.run(coupleID: DeveloperScenarioFixture.coupleID) }
    }
  }

  /// The partner in a scenario. "Show when I'm here" hides them and brings them back as the server
  /// would. A partner with somewhere to go `later` goes there a few seconds after the first reading.
  @MainActor
  final class DeveloperPresenceFeed {
    private var partner: PartnerPresence
    private var later: PartnerPresence?
    private var showsPresence = true
    private var continuations: [UUID: AsyncStream<PartnerPresenceReading?>.Continuation] = [:]

    init(partner: PartnerPresence, later: PartnerPresence? = nil) {
      self.partner = partner
      self.later = later
    }

    private var reading: PartnerPresenceReading {
      PartnerPresenceReading(showsPresence: showsPresence, partner: showsPresence ? partner : nil)
    }

    func add(_ continuation: AsyncStream<PartnerPresenceReading?>.Continuation, id: UUID) {
      continuations[id] = continuation
      continuation.yield(reading)
      guard let later else { return }
      self.later = nil
      Task {
        try? await Task.sleep(for: .seconds(4))
        partner = later
        yieldReading()
      }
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
  }
#endif
