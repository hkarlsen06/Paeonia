#if DEBUG
  import SwiftUI
  import UIKit

  /// What the partner does in a local flow's calls.
  nonisolated enum DeveloperCallPartner: Sendable {
    /// Answers your calls.
    case answers
    /// Answers your calls, and calls you two seconds after the flow starts.
    case callsIn
  }

  /// A call engine for the local flows that plays a partner who answers: the call rings for a
  /// second, connects for a second, then runs until you end it. The partner's own call rings inside
  /// the app as the pill, as `CallEngine` rings while the app is open, and connects when you answer.
  /// Ending a call adds its row to "Just us" through `recordCall`, the way the server does. It plays
  /// the ringback, the ring, the connected sound and haptic, and the ended sound as `CallEngine` does.
  @MainActor
  final class DeveloperAnsweringCallEngine: CallEngineActions {
    private(set) weak var center: CallCenter?
    private let recordCall: @MainActor (ThreadChatCall) async -> Void
    private let stills = DeveloperCallEngine()
    private let sounds = CallSoundPlayer()
    private var script: Task<Void, Never>?
    private var ring: Task<Void, Never>?

    /// A call center whose calls this engine plays.
    static func center(
      partner: DeveloperCallPartner, recordCall: @escaping @MainActor (ThreadChatCall) async -> Void
    ) -> CallCenter {
      let engine = DeveloperAnsweringCallEngine(recordCall: recordCall)
      let center = CallCenter(engine: engine)
      engine.center = center
      if partner == .callsIn {
        engine.ringIn(after: .seconds(2))
      }
      return center
    }

    private init(recordCall: @escaping @MainActor (ThreadChatCall) async -> Void) {
      self.recordCall = recordCall
    }

    // swiftlint:disable:next line_length
    func startCall(video: Bool, callBackPartnerID _: UUID?, coupleID _: UUID?, isStillWanted _: @escaping @MainActor () -> Bool) {
      guard let center, !center.isInCall else { return }
      // Every call starts on the speaker, as `CallEngine` starts it without AirPods. A video call
      // starts with your own camera on.
      center.session = CallSession(
        id: UUID(), direction: .outgoing, phase: .ringing, isVideo: video, audioRoute: .speaker,
        camera: CallCameraChoice(isOn: video))
      sounds.setRingback(true)
      script?.cancel()
      script = Task { [weak self] in
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        self?.sounds.setRingback(false)
        self?.connect(haptic: true)
      }
    }

    func holdEnded() {}

    func dismissEnded() {
      if center?.session?.isEnded == true { center?.session = nil }
    }

    func endCallToRejoin() {
      center?.callToRejoin = nil
    }

    // swiftlint:disable:next async_without_await
    func releaseAudio(of _: UUID) async -> Bool { true }

    func answer(withVideo: Bool) {
      guard let center, let session = center.session, session.direction == .incoming, session.phase == .ringing
      else { return }
      ring?.cancel()
      center.session?.ringsInApp = false
      center.session?.camera.isOn = withVideo
      connect(haptic: false)
    }

    private func ringIn(after delay: Duration) {
      script = Task { [weak self] in
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled, let self, let center, !center.isInCall else { return }
        center.session = CallSession(
          id: UUID(), direction: .incoming, phase: .ringing, audioRoute: .speaker, ringsInApp: true)
        ring = CallRinger.ring()
      }
    }

    /// Connects for a second, then runs until you end it. Only the caller's phone taps.
    private func connect(haptic: Bool) {
      center?.session?.phase = .connecting
      script?.cancel()
      script = Task { [weak self] in
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled, let self else { return }
        center?.session?.phase = .active(since: .now)
        sounds.play(.connected)
        if haptic {
          CallHaptics.connected()
        }
      }
    }

    func decline() {
      end()
    }

    func end() {
      guard let center, let session = center.session else { return }
      let call: ThreadChatCall
      switch session.phase {
      case .active(let since), .reconnecting(let since):
        call = ThreadChatCall(
          outcome: .completed, durationSeconds: Int(Date.now.timeIntervalSince(since)), isVideo: session.isVideo)
      case .ringing, .connecting:
        call = ThreadChatCall(outcome: .missed, durationSeconds: nil, isVideo: session.isVideo)
      case .ended:
        return
      }
      center.session?.phase = .ended(.hungUp)
      center.backCamera = nil
      ring?.cancel()
      sounds.stopAll()
      // A call in sleep mode ends without a sound, as `CallMachine` ends it.
      if case .completed = call.outcome, !session.sleep.isOn {
        sounds.play(.ended)
      }
      script?.cancel()
      script = Task { [weak self] in
        await self?.recordCall(call)
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled else { return }
        self?.center?.session = nil
      }
    }

    func setMuted(_ isMuted: Bool) {
      center?.session?.isMuted = isMuted
    }

    func toggleSpeaker() {
      guard let route = center?.session?.audioRoute else { return }
      center?.session?.audioRoute = route == .speaker ? .receiver : .speaker
    }

    /// The partner turns their camera on and off with yours, so the call shows their video and the
    /// shutter.
    func setCameraOn(_ isOn: Bool) {
      center?.developerCameras {
        $0.camera.isOn = isOn
        $0.partnerCameras = .oneCamera(isOn ? .on : .off)
        $0.partnerPictures.first.aspectRatio = isOn ? 9.0 / 16 : nil
      }
      updateBackCamera()
    }

    func flipCamera() {
      center?.developerCameras { $0.camera.flip($0.localCameras.plan.bothBlock) }
      updateBackCamera()
    }

    func toggleFrontCamera() {
      center?.developerCameras { $0.camera.toggleFrontCamera($0.localCameras.plan.bothBlock) }
      updateBackCamera()
    }

    func setScreenShapes(_: CallScreenShapes) {}

    func swapCameras() {
      center?.developerCameras { $0.camera.swapMain() }
      updateBackCamera()
    }

    func setBackCameraZoom(_ factor: Double) { center?.developerZoom(factor) }
    func focusCamera(at _: CGPoint, in _: CGSize) -> Bool { true }
    func setBackCameraTorch(_ isOn: Bool) { center?.developerTorch(isOn) }
    func setSleepMode(_ isOn: Bool) { center?.developerSleepMode(isOn) }
    func wakeUpHere() { center?.developerWakeUpHere() }
    func setSleepTimer(_ timer: CallSleepTimer) { center?.developerSleepTimer(timer) }
    func readPartnerVoice() -> CallVoiceSample? { stills.readPartnerVoice() }

    /// A heart pulses on this phone, as `CallEngine` shows the one it sends. Robin's phone is not real.
    func sendHeart() -> Bool {
      guard case .active = center?.session?.phase else { return false }
      center?.session?.heartPulses += 1
      return true
    }

    func shareTogether(_: CallTogether) {}

    /// Starts at 1× with the flashlight off each time the back camera starts, as `CallCameras` does.
    private func updateBackCamera() {
      guard let center else { return }
      let isBackCameraOn = center.session.map { $0.camera.isOn && $0.camera.mode.lenses.contains(.back) } ?? false
      center.backCamera = isBackCameraOn ? DeveloperCallFixture.backCamera : nil
    }

    // Unknown, so the call never waits on the night question and the call screen shows no time.
    // swiftlint:disable:next async_without_await
    func partnerTimeZone() async -> TimeZone? {
      nil
    }

    // swiftlint:disable:next async_without_await
    func followCallContext() async {}

    func startScreenShare() {
      center?.session?.screenShare = .on
    }

    func stopScreenShare() {
      center?.session?.screenShare = .off
    }

    func turnSharedScreen() { center?.developerTurnSharedScreen() }

    func dismissCameraOffSuggestion() {
      center?.session?.cameraOffSuggestion = nil
    }

    func dismissCameraNotice() {
      center?.session?.cameraNotice = nil
    }

    func dismissAddressNotice() {
      center?.session?.stillShowsAddress = false
    }

    /// Saves the call's photo through the app's own `keepPhoto`, so the flow's memories get it as a
    /// real call's would. Robin's photo stands for their camera, Alex's for Alex's, and a day's plans for
    /// Robin's screen (`DeveloperCallStills`). Its moving part slowly zooms in on the big video, written
    /// by `CallMotion`.
    func takePhoto(_ layout: CallPhotoLayout, scale: CGFloat) {
      guard let center, let session = center.session, let keep = center.keepPhoto?(session.id) else { return }
      let pictures = layout.tiles.compactMap { tile in
        DeveloperCallStills.image(for: tile.video, in: session)?.cgImage.map { (tile.video, $0) }
      }
      let images = Dictionary(uniqueKeysWithValues: pictures)
      guard !images.isEmpty else {
        center.session?.photoNotice = .failed
        return
      }
      center.session?.photoFlashes += 1
      Task {
        async let motion = DeveloperLivePhotoFixture.motion(layout: layout, images: images)
        guard let photo = await CallPhoto.make(layout: layout, images: images, scale: scale),
              let memoryID = await keep(photo.jpeg, await motion) else {
          center.session?.photoNotice = .failed
          return
        }
        center.session?.photoNotice = .taken(id: UUID(), thumbnail: photo.thumbnail, memoryID: memoryID)
      }
    }

    func makeVideoView(_ source: CallVideoSource) -> UIView {
      stills.makeVideoView(source)
    }

    func makeVideoView(_ video: CallStageVideo) -> UIView {
      stills.makeVideoView(video)
    }

    func makeBackdropView(_ video: CallStageVideo) -> UIView {
      stills.makeVideoView(video)
    }

    func makePictureInPictureAnchor(partnerPhoto _: UUID?, partnerName _: String) -> UIView {
      UIView()
    }

    func setPictureInPicturePresence(_: CallPictureInPicturePresence) {}

    func setCamerasShown(_: CallCamerasShown) {}
    func setPartnerFraming(_: CallCameraFraming?, from _: CallVideoSurface, in _: UUID) {}
  }

  /// Puts a local flow's call center in the environment. Without one, a call center from outside
  /// the flow, such as a call scenario's, stays in place.
  struct DeveloperLocalFlowCalls: ViewModifier {
    let center: CallCenter?

    func body(content: Content) -> some View {
      if let center {
        content.environment(center)
      } else {
        content
      }
    }
  }

  /// Robin is here in both call flows, so the call screen and the ring pill grow out of Robin's
  /// avatar, and it comes back when the call ends.
  nonisolated extension DeveloperScenario {
    static let localFlowCall = DeveloperScenario(
      "local-flow-call", "Local flow · a call Robin answers",
      "Call Robin from Four in a Row, shrink the call to its bubble, and end it over Just us", .localFlows
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .connectFourPartnerTurn, callPartner: .answers,
        launchLink: "paeonia://games/connect-four", avatarStories: .noStory,
        presence: DeveloperPresenceFixture.model(partner: .at(.tab(.us))))
    }

    static let localFlowIncomingCall = DeveloperScenario(
      "local-flow-incoming-call", "Local flow · Robin calls you",
      "Robin's call rings in its pill over Us, opens to the call screen, and connects when you answer",
      .localFlows
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, callPartner: .callsIn, avatarStories: .noStory,
        presence: DeveloperPresenceFixture.model(partner: .at(.tab(.us))))
    }
  }

  /// The real paired app from a local flow, with a call center of its own. `game` opens Four in a
  /// Row on Robin's turn, and with `partnerMoves` Robin plays a disc a moment after the app shows.
  /// `backCamera` puts the back camera's flashlight and zoom slider above the call's buttons. With
  /// `partnerPlays` Robin is in Four in a Row, so the pill under the bubble names it, and what the call says
  /// stays until the scenario closes (`DeveloperPresenceFixture`).
  /// `plans` are the couple's planned calls on Us, `planEditor` has the plan editor up, and
  /// `busyPrompt` the question before calling a busy partner.
  /// `coupleCalls` opens "Just us" with its call rows, a call card or asks to talk, and
  /// `nightPrompt` has the night question up. `partnerAnswers` has Robin answer a call the toolbar starts.
  /// With `partnerDoes`, Robin is in the app, playing Mind Meld, and does it a moment after the app
  /// shows. With `partnerLeavesGame`, Robin is in Mind Meld and closes it a few seconds after the
  /// app shows, and with `partnerOpensGame` Robin opens Mind Meld then. With `partnerOpensTogether`,
  /// Robin opens it from Together a moment after the app shows.
  /// With `topicRound`, the topics are `DeveloperTopicRoundFixture`'s, and the live round's topic
  /// picker opens a moment after the app shows, as Together opens it.
  struct DeveloperCallLocalFlow: View {
    @State private var center: CallCenter
    @State private var starter: CallStarter
    @State private var presence: PartnerPresenceModel?
    private let game: Bool
    private let partnerMoves: Bool
    private let partnerPlays: Bool
    private let partnerOpensGame: Bool
    private let coupleCalls: DeveloperCallFixture.CoupleChatKind?
    private let presentation: CallPresentation
    private let partnerDoes: PresenceNotice?
    private let partnerOpensTogether: CallTogether?
    private let plansGateway: DeveloperCallPlansGateway
    private let turn: CallTurn?
    @State private var topics: TopicsViewModel?

    init(
      session: CallSession? = nil, presentation: CallPresentation = .full,
      backCamera: CallBackCamera? = nil, game: Bool = false,
      partnerMoves: Bool = false, partnerPlays: Bool = false, partnerAway: Bool = false,
      coupleCalls: DeveloperCallFixture.CoupleChatKind? = nil,
      nightPrompt: CallStarter.NightPrompt? = nil, partnerDoes: PresenceNotice? = nil,
      partnerLeavesGame: Bool = false, partnerOpensGame: Bool = false, callToRejoin: CallToRejoin? = nil,
      partnerOpensTogether: CallTogether? = nil,
      plans: CallPlansReading? = nil, planEditor: CallPlanEditorTarget? = nil,
      busyPrompt: CallStarter.BusyPrompt? = nil, topicRound: DeveloperTopicRoundFixture.Stage? = nil,
      turn: CallTurn? = nil, partnerTimeZone: TimeZone? = DeveloperCallEngine.partnerTimeZone,
      partnerAnswers: Bool = false
    ) {
      self.turn = turn
      _topics = State(initialValue: topicRound.map(DeveloperTopicRoundFixture.topics))
      self.presentation = presentation
      self.partnerDoes = partnerDoes
      self.partnerOpensTogether = partnerOpensTogether
      _presence = State(initialValue: partnerDoes == nil
        ? Self.presence(
          partnerPlays: partnerPlays, partnerAway: partnerAway, partnerLeavesGame: partnerLeavesGame,
          partnerOpensGame: partnerOpensGame)
        : DeveloperPresenceFixture.model(partner: .at(.game(.mindMeld))))
      let center = partnerAnswers
        ? DeveloperAnsweringCallEngine.center(partner: .answers) { _ in }
        : CallCenter(engine: DeveloperCallEngine(), session: session)
      center.backCamera = backCamera
      center.partnerTimeZone = partnerTimeZone
      center.callToRejoin = callToRejoin
      _center = State(initialValue: center)
      let starter = CallStarter(center: center, nightPrompt: nightPrompt, busyPrompt: busyPrompt)
      starter.planEditor = planEditor
      _starter = State(initialValue: starter)
      plansGateway = DeveloperCallPlansGateway(reading: plans)
      self.game = game
      self.partnerMoves = partnerMoves
      self.partnerPlays = partnerPlays
      self.partnerOpensGame = partnerOpensGame
      self.coupleCalls = coupleCalls
    }

    private static func presence(
      partnerPlays: Bool, partnerAway: Bool, partnerLeavesGame: Bool, partnerOpensGame: Bool
    ) -> PartnerPresenceModel? {
      if partnerAway {
        return DeveloperPresenceFixture.model(partner: .away(since: nil))
      }
      if partnerLeavesGame {
        return DeveloperPresenceFixture.model(partner: .at(.game(.mindMeld)), later: .at(.tab(.us)))
      }
      if partnerOpensGame {
        return DeveloperPresenceFixture.model(partner: .at(.tab(.us)), later: .at(.game(.mindMeld)))
      }
      return partnerPlays ? DeveloperPresenceFixture.model(partner: .at(.game(.connectFour))) : nil
    }

    /// The game Robin is in, so opening it from the call finds it.
    private var conversation: DeveloperScenario? {
      if partnerDoes != nil || partnerOpensGame { return .mindMeldWrite }
      return partnerPlays ? .connectFourPartnerTurn : nil
    }

    var body: some View {
      Group {
        if game {
          DeveloperLocalFlowHost(
            seed: .paired, gameConversation: .connectFourPartnerTurn, launchLink: "paeonia://games/connect-four",
            avatarStories: .noStory, presence: presence, partnerMovesAfter: partnerMoves ? .seconds(5) : nil)
        } else if let coupleCalls {
          DeveloperLocalFlowHost(
            seed: .paired, gameConversation: coupleCalls == .card ? .connectFourPartnerTurn : .mindMeldWrite,
            coupleCalls: coupleCalls, launchLink: "paeonia://chat", avatarStories: .noStory)
        } else {
          DeveloperLocalFlowHost(
            seed: .paired, gameConversation: conversation, avatarStories: .noStory, presence: presence,
            topics: topics)
        }
      }
      .environment(center)
      .environment(starter)
      .environment(\.callPlansGateway, plansGateway)
      .environment(\.callInitialPresentation, presentation)
      .environment(\.callTurnOverride, turn)
      .environment(
        \.callScreenPins,
        CallScreenPins(hud: UserDefaults.standard.string(forKey: "paeonia-scenario-call-hud").flatMap(CallHUDPin.init)))
      .task {
        guard let presence, let partnerDoes else { return }
        while !presence.isShown, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(1.5))
        guard !Task.isCancelled else { return }
        presence.receive(partnerDoes)
      }
      .task {
        guard let partnerOpensTogether else { return }
        try? await Task.sleep(for: .seconds(2.5))
        guard !Task.isCancelled else { return }
        center.session?.partnerTogether = CallTogetherNews(id: UUID(), together: partnerOpensTogether)
      }
      .task {
        guard topics != nil else { return }
        try? await Task.sleep(for: .seconds(2.5))
        guard !Task.isCancelled else { return }
        PaeoniaNotificationRouter.shared.route(.topicRoundPicker)
      }
    }
  }

  extension CallCenter {
    /// A change to the person's camera choice, and what the phone then sends, as the developer engines
    /// have no cameras to run.
    func developerCameras(_ change: (inout CallSession) -> Void) {
      guard var session else { return }
      let before = session
      change(&session)
      session.runDeveloperCameras()
      (engine as? DeveloperCallEngine)?.timing.hold(&session, before: before) { [weak self] in
        self?.developerCameras { _ in }
      }
      self.session = session
      let sendsBack = session.localCameras.lenses.firstLane { $0 == .back } != nil
      backCamera = sendsBack ? backCamera ?? DeveloperCallFixture.backCamera : nil
    }

    /// The zoom slider for the developer engines, which have no camera.
    func developerZoom(_ factor: Double) {
      guard let range = backCamera?.zoom?.range else { return }
      backCamera?.zoom?.factor = min(max(factor, range.lowerBound), range.upperBound)
    }

    /// The flashlight button for the developer engines, which have no camera.
    func developerTorch(_ isOn: Bool) {
      guard backCamera?.isTorchOn != nil else { return }
      backCamera?.isTorchOn = isOn
    }

    /// Sleep mode for the developer engines, on this phone alone. It stops your share and leaves the
    /// cameras as they are, as both phones do in a real call.
    func developerSleepMode(_ isOn: Bool) {
      guard var sleep = session?.sleep else { return }
      let changed = sleep.choose(isOn: isOn)
      session?.sleep = sleep
      if changed, isOn { session?.screenShare = .off }
    }

    /// Turns Robin's screen for the developer engines, which have no feed to turn its frames, so its shape
    /// turns here (`DeveloperSharedScreen`).
    func developerTurnSharedScreen() {
      guard var session, session.partnerScreenTurn.choice != nil else { return }
      session.partnerScreenTurn.toggle()
      session.partnerScreenAspectRatio = session.partnerScreenAspectRatio.map { 1 / $0 }
      self.session = session
    }

    func developerWakeUpHere() { session?.sleep.wakeUpHere() }

    func developerSleepTimer(_ timer: CallSleepTimer) {
      guard var sleep = session?.sleep, sleep.isOn else { return }
      sleep.set(isOn: true, endsAt: timer.length.map { Date.now + $0 })
      session?.sleep = sleep
    }
  }
#endif
