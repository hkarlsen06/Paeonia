#if DEBUG
  import SwiftUI
  import UIKit

  /// The call screen and the small call with screen sharing as it starts, runs, fails and loads, a paused
  /// or late partner video, a weak connection, the offer to turn the camera off, photos of the partner's
  /// video, and the phone held on its side.
  nonisolated extension DeveloperScenario {
    static let callVideoScreenShare = screen(
      "call-video-screen-share", "Call · Robin shares their screen",
      "Robin's screen sits beside Robin's camera and yours in the top right, and a tap makes it fill the call",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerShares(&$0)
    }
    static let callVideoScreenShareWide = screen(
      "call-video-screen-share-wide", "Call · Robin shares their screen held on its side",
      "Robin's wide screen sits under Robin's camera and yours in the top right, and a tap makes it fill the call",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerShares(&$0, wide: true)
    }
    static let callScreenSharePartnerAway = DeveloperScenario(
      "call-screen-share-partner-away", "Call · Robin shares their screen from another app",
      "Robin's screen keeps clear of the \"Not in Paeonia\" pill above the buttons, and a tap on your own "
        + "camera puts the pill beside the flip button",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          DeveloperCallFixture.partnerShares(&$0)
        },
        partnerAway: true)
    }
    static let callVoiceScreenShare = screen(
      "call-voice-screen-share", "Call · Robin shares their screen in a voice call",
      "Robin's screen sits between the top bar and the buttons of the voice call, and a tap makes it fill the call",
      phase: DeveloperCallFixture.active
    ) { DeveloperCallFixture.partnerShares(&$0) }
    static let callSharingScreen = screen(
      "call-sharing-screen", "Call · you share your screen",
      "You're sharing your screen, with Stop above the buttons and the share button white",
      phase: DeveloperCallFixture.active
    ) { $0.screenShare = .on }
    static let callSharingScreenMuted = screen(
      "call-sharing-screen-muted", "Call · you share your screen muted",
      "You're muted while you share, so the notice above the buttons says your screen's sound is still shared",
      phase: DeveloperCallFixture.active
    ) {
      $0.screenShare = .on
      $0.isMuted = true
    }
    static let callShareStarting = screen(
      "call-share-starting", "Call · your share is starting",
      "You picked in the system's picker, so the ••• menu offers to stop the share that is starting",
      phase: DeveloperCallFixture.active
    ) { $0.screenShare = .starting }
    static let callShareFailed = screen(
      "call-share-failed", "Call · your share did not start",
      "Above the buttons the call says sharing didn't start and to try again", phase: DeveloperCallFixture.active
    ) { $0.shareNotice = .didNotStart }
    static let callPartnerStoppedSharing = screen(
      "call-partner-stopped-sharing", "Call · Robin stopped sharing",
      "Robin's screen is gone, and above the buttons the call says Robin stopped sharing their screen",
      phase: DeveloperCallFixture.active
    ) { $0.shareNotice = .partnerStopped }
    static let callPartnerScreenLoading = screen(
      "call-partner-screen-loading", "Call · Robin's screen on its way",
      "Robin started sharing, and a spinner waits on a dim tile for the first picture",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.isPartnerSharingScreen = true
    }
    static let callPartnerScreenStalled = screen(
      "call-partner-screen-stalled", "Call · Robin's screen catching up",
      "No new picture of Robin's screen for a moment, so it shows blurred with a spinner",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerShares(&$0)
      $0.isPartnerScreenStalled = true
    }
    static let callVideoPaused = screen(
      "call-video-paused", "Call · Robin's camera paused",
      "Robin left the app, so their last frame shows blurred with a pause sign", phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.partnerCameras = .oneCamera(.paused)
    }
    static let callVideoStalled = screen(
      "call-video-stalled", "Call · Robin's video catching up",
      "No new frame from Robin for a moment, so it shows blurred with a spinner", phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.partnerPictures.first.isStalled = true
    }
    static let callWeakConnection = screen(
      "call-weak-connection", "Call · Robin's connection is weak",
      "A small line above the buttons says Robin's connection is weak", phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.weakConnection = .partners
    }
    static let callWeakUpload = screen(
      "call-weak-upload", "Call · your video paused on a weak connection",
      "A small line above the buttons says your connection is weak, so your video is paused",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.weakConnection = .mine
      $0.pausesVideoForWeakUpload = true
    }
    static let callCameraOffBattery = screen(
      "call-camera-off-battery", "Call · low battery",
      "The call offers to turn your camera off to save the battery", phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.cameraOffSuggestion = .lowBattery
    }
    static let callCameraOffHot = screen(
      "call-camera-off-hot", "Call · hot phone",
      "The call offers to turn your camera off while the phone is hot, and says your connection is weak",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.cameraOffSuggestion = .hot
      $0.weakConnection = .mine
    }
    static let callPhotoTaken = screen(
      "call-photo-taken", "Call · you took a photo of Robin",
      "Above the buttons a small copy of the photo says it's in a new memory, with Open",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.photoNotice = DeveloperCallFixture.takenPhoto(of: $0)
    }
    static let callPartnerTookPhoto = screen(
      "call-partner-took-photo", "Call · Robin took a photo of you",
      "A small line above the buttons says Robin took a photo", phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.photoNotice = .partnerCaptured(.photo)
    }
    static let callVideoSideways = screen(
      "call-video-sideways", "Call · phone on its side",
      "The phone is held with its top to the left, so Robin's video, your camera and the symbols turn",
      phase: DeveloperCallFixture.active, turn: .left
    ) { DeveloperCallFixture.bothCameras(&$0) }
    static let callScreenShareSideways = screen(
      "call-screen-share-sideways", "Call · Robin's screen with the phone on its side",
      "Robin's screen turns and sits beside the previews in the person's top right",
      phase: DeveloperCallFixture.active, turn: .right
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerShares(&$0)
    }

    static let callScreenShareTurnOffer = screen(
      "call-screen-share-turn-offer", "Call · offer to turn under Portrait Orientation Lock",
      "Robin shares and the locked phone is on its side, so a turn button shows above the buttons",
      phase: DeveloperCallFixture.active, pins: CallScreenPins(turnChoice: CallTurnChoice(turn: .left))
    ) { DeveloperCallFixture.partnerShares(&$0) }
    static let callVideoTurnedBack = screen(
      "call-video-turn-back", "Call · turned with the phone under Portrait Orientation Lock",
      "After a tap on the turn button the call turns, and Turn back sits above the flip button",
      phase: DeveloperCallFixture.active, turn: .left,
      pins: CallScreenPins(turnChoice: CallTurnChoice(turn: .left, turnsBack: true))
    ) { DeveloperCallFixture.bothCameras(&$0) }

    // MARK: Hearts

    static let callHeartVoice = DeveloperScenario(
      "call-heart-voice", "Call · a heart from Robin in a voice call",
      "Robin double-tapped your face, so a heart shows over Robin's face, held still for a screenshot", .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active),
        pins: CallScreenPins(heartHeld: true))
    }
    static let callHeartVideo = DeveloperScenario(
      "call-heart-video", "Call · a heart from Robin in a video call",
      "Robin double-tapped your video, so a heart shows over Robin's video, held still for a screenshot", .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(
          phase: DeveloperCallFixture.active, configure: DeveloperCallFixture.bothCameras),
        pins: CallScreenPins(heartHeld: true))
    }
    static let callHeartsVoice = DeveloperScenario(
      "call-hearts-voice", "Call · Robin sends hearts in a voice call",
      "Every 3 seconds a heart from Robin pulses once over Robin's face and the phone taps twice. "
        + "A double-tap on the face sends one back",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active), partnerHearts: true)
    }
    static let callHeartsVideo = DeveloperScenario(
      "call-hearts-video", "Call · Robin sends hearts in a video call",
      "Every 3 seconds a heart from Robin pulses once over Robin's video and the phone taps twice. "
        + "A double-tap on the video sends one back, and a double-tap on your own big camera flips it",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(
          phase: DeveloperCallFixture.active, configure: DeveloperCallFixture.bothCameras),
        partnerHearts: true)
    }

    // MARK: Sleep mode

    static let callSleep = screen(
      "call-sleep", "Call · sleep mode",
      "The dark sleep screen with your time and Robin's. A tap shows Mute, Timer, Wake up and End for 4 seconds",
      phase: DeveloperCallFixture.active
    ) { $0.sleep.set(isOn: true, endsAt: nil) }
    static let callSleepTimer = screen(
      "call-sleep-timer", "Call · sleep mode with a timer",
      "Robin turned sleep mode on and set it to end in an hour, and your microphone is off",
      phase: DeveloperCallFixture.active
    ) {
      $0.sleep.set(isOn: true, endsAt: Date.now + 3_600)
      $0.sleepNotice = .partnerTurnedOn
      $0.isMuted = true
    }
    static let callSleepControls = DeveloperScenario(
      "call-sleep-controls", "Call · sleep mode's buttons",
      "The sleep screen after a tap, with the chevron, Mute, Timer, Wake up and End held still", .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          $0.sleep.set(isOn: true, endsAt: nil)
        },
        pins: CallScreenPins(sleepControlsShown: true))
    }
    static let callSleepVideo = screen(
      "call-sleep-video", "Call · sleep mode with Robin's camera on",
      "Robin's video shows dimmed behind the clock. A tap shows the buttons, and Camera turns yours on",
      phase: DeveloperCallFixture.active
    ) {
      $0.sleep.set(isOn: true, endsAt: nil)
      $0.partnerCameras = .oneCamera(.on)
      $0.partnerPictures.first.aspectRatio = 9.0 / 16
    }
    static let callSleepVideoSideways = screen(
      "call-sleep-video-sideways", "Call · sleep mode with Robin's phone on its side",
      "Robin's video is wide, so it shows whole across the middle, and the clock sits in the black above or below it",
      phase: DeveloperCallFixture.active
    ) {
      $0.sleep.set(isOn: true, endsAt: nil)
      DeveloperCallFixture.bothCameras(&$0)
      $0.isMuted = true
      $0.partnerPictures.first.aspectRatio = 16.0 / 9
    }
    static let callSleepVideoControls = DeveloperScenario(
      "call-sleep-video-controls", "Call · sleep mode's buttons with both cameras on",
      "The sleep screen after a tap, held still: Robin's video dimmed, your camera top right with Flip, Camera on",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          $0.sleep.set(isOn: true, endsAt: nil)
          DeveloperCallFixture.bothCameras(&$0)
        },
        pins: CallScreenPins(sleepControlsShown: true))
    }
    static let callSleepVideoPaused = screen(
      "call-sleep-video-paused", "Call · sleep mode with Robin's camera paused",
      "Robin's phone locked, so the screen is black again and says Robin's camera is paused. Your camera is on",
      phase: DeveloperCallFixture.active
    ) {
      $0.sleep.set(isOn: true, endsAt: nil)
      DeveloperCallFixture.bothCameras(&$0)
      $0.partnerCameras = .oneCamera(.paused)
    }
    static let callSleepToggle = screen(
      "call-sleep-toggle", "Call · the moon that turns on sleep mode",
      "A voice call with the moon left of Share. A tap on it shows the sleep screen, and Wake up brings this back. "
        + "In `call-active-video` the same tap keeps both cameras, so Robin's video shows dimmed",
      phase: DeveloperCallFixture.active)
    static let callSleepTurnedOff = screen(
      "call-sleep-turned-off", "Call · Robin turned off sleep mode",
      "The call screen is back, and says above the buttons that Robin turned off sleep mode",
      phase: DeveloperCallFixture.active
    ) { $0.sleepNotice = .partnerTurnedOff }
    static let callBubbleSleep = DeveloperScenario(
      "call-bubble-sleep", "Call · Robin turns on sleep mode while the call is small",
      "Us with the voice bubble saying that Robin turned on sleep mode. A tap on the bubble opens the sleep screen",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          $0.sleep.set(isOn: true, endsAt: nil)
          $0.sleepNotice = .partnerTurnedOn
        },
        presentation: .small)
    }

    // MARK: Together

    static let callTogetherSheet = DeveloperScenario(
      "call-together-sheet", "Call · Together in a voice call",
      "Together is open over the voice call: today's question, a topic, drawing, a game, a memory and a heart",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active),
        pins: CallScreenPins(togetherShown: true))
    }
    static let callTogetherSheetVideo = DeveloperScenario(
      "call-together-sheet-video", "Call · Together in a video call",
      "Together is open over the video call, with Robin's video above it", .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(
          phase: DeveloperCallFixture.active, configure: DeveloperCallFixture.bothCameras),
        pins: CallScreenPins(togetherShown: true))
    }
    static let callTogetherQuestion = DeveloperScenario(
      "call-together-question", "Call · Robin opens today's question during a video call",
      "Robin opened today's question from Together, and the call says so above its buttons until you open or "
        + "close it",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(
          phase: DeveloperCallFixture.active, configure: DeveloperCallFixture.bothCameras),
        partnerOpensTogether: .question)
    }
    static let callTogetherRound = DeveloperScenario(
      "call-together-round", "Call · Robin starts a topic round during a video call",
      "Robin started a live round from Together and wrote a message, and the call shows the invite with Join "
        + "above the message",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(
          phase: DeveloperCallFixture.active, configure: DeveloperCallFixture.bothCameras),
        partnerDoes: DeveloperPresenceFixture.message,
        partnerOpensTogether: .round(DeveloperTopicRoundFixture.round(for: .fresh)))
    }
    static let callBubbleTogetherMemory = DeveloperScenario(
      "call-bubble-together-memory", "Call · Robin opens a memory during a voice call",
      "Robin opened a memory from Together while the voice bubble is over Us, and a tap opens the same memory",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active), presentation: .small,
        partnerOpensTogether: .memory(id: DeveloperCallFixture.callID))
    }

    static let callBubbleScreenShare = DeveloperScenario(
      "call-bubble-screen-share", "Call · Robin's screen beside the video bubble",
      "Four in a Row with Robin's video in the bubble and Robin's screen in a window above it", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          DeveloperCallFixture.partnerShares(&$0)
        },
        presentation: .small, game: true)
    }

    static let callBubbleVoiceScreenShare = DeveloperScenario(
      "call-bubble-voice-screen-share", "Call · Robin's screen beside the voice bubble",
      "Us with the voice bubble and Robin's screen in a window above it", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.partnerShares(&$0)
        },
        presentation: .small)
    }

    static let callBubbleSharingScreen = DeveloperScenario(
      "call-bubble-sharing-screen", "Call · you share your screen from the bubble",
      "Us with the voice bubble saying you're sharing your screen, with Stop", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) { $0.screenShare = .on },
        presentation: .small)
    }

    static let callBubblePaused = DeveloperScenario(
      "call-bubble-paused", "Call · Robin's camera paused in the bubble",
      "Four in a Row with Robin's last frame blurred in the bubble, with a pause sign", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          $0.partnerCameras = .oneCamera(.paused)
        },
        presentation: .small, game: true)
    }
  }

  /// Robin's shared screen in the scenarios, a day's plans in Notes, drawn once for each shape. With `lying`, the
  /// wide plans come sideways in an upright picture, as a phone lying on its side captures an app drawn sideways.
  @MainActor
  enum DeveloperSharedScreen {
    private static var cached: [String: UIImage] = [:]

    static func image(wide: Bool, lying: CallTurn = .none) -> UIImage? {
      let key = "\(wide) \(lying.rawValue)"
      if let image = cached[key] { return image }
      let renderer = if lying == .none {
        ImageRenderer(content: AnyView(content(size: DeveloperCallFixture.sharedScreenSize(wide: wide))))
      } else {
        ImageRenderer(content: AnyView(sideways(lying)))
      }
      renderer.scale = 2
      cached[key] = renderer.uiImage
      return cached[key]
    }

    private static func sideways(_ lying: CallTurn) -> some View {
      let size = DeveloperCallFixture.sharedScreenSize(wide: true)
      return content(size: size)
        .rotationEffect(lying.angle)
        .frame(width: size.height, height: size.width)
    }

    private static func content(size: CGSize) -> some View {
      VStack(alignment: .leading, spacing: 14) {
        Text(verbatim: "9:41").font(.system(size: 13, weight: .semibold))
        Text(verbatim: "Saturday in Oslo").font(.system(size: 26, weight: .bold))
        ForEach(["Coffee at 10", "Walk by the fjord", "Ice cream", "Cinema at 8"], id: \.self) { line in
          HStack {
            Circle().strokeBorder(.orange, lineWidth: 2).frame(width: 20, height: 20)
            Text(verbatim: line).font(.system(size: 17))
          }
        }
        Spacer()
      }
      .foregroundStyle(.black)
      .padding(20)
      .frame(width: size.width, height: size.height, alignment: .topLeading)
      .background(Color(red: 1, green: 0.98, blue: 0.92))
    }
  }
#endif
