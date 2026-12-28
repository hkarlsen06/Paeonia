#if DEBUG
  import SwiftUI
  import UIKit

  /// Every state of the call screen, the bubble, the ring pill, the call buttons and the call rows,
  /// for screenshots. Each scenario brings its own `CallCenter` with a fixed session and an engine
  /// that does nothing, so no call rings and no microphone or camera turns on.
  nonisolated extension DeveloperScenario {
    static let calls: [DeveloperScenario] = [
      callReady, callReadyVideo,
      callOutgoing, callOutgoingVideo, callIncoming, callIncomingVideo, callIncomingPill, callConnecting,
      callActiveVoice, callActiveVoiceMutedSpeaker,
      callActiveVoiceAirPods, callActiveVideo, callVideoOwnCamera, callVideoBackCamera, callMicrophoneWaiting,
      callReconnecting, callReconnectingVideo,
      callEnded, callEndedNoAnswer, callEndedCouldNotRing, callNoAnswerReply, callNoAnswerRecording,
      callFailedOffline, callRejoin,
      callBubbleVoiceGame, callBubbleVideoGame,
      callBubblePartnerOpenedGame, callBubblePartnerLeftGame, callScreenPartnerOpenedGame,
      callScreenVoicePartnerPlays,
      callScreenVideoPartnerPlays, callScreenGameYourTurn, callScreenGameYourTurnZoom,
      callScreenPartnerMessage,
      callBubbleJustUs, callNightCheck, callNightMenu, callGameToolbar, callUsTab, callJustUsRows,
      callJustUsReplies, callCard,
      callJustUsTalk, justUsLocationAsk,
      callVideoScreenShare, callVideoScreenShareWide, callScreenSharePartnerAway, callVoiceScreenShare,
      callSharingScreen, callSharingScreenMuted, callShareStarting, callShareFailed, callPartnerStoppedSharing,
      callPhotoTaken, callPartnerTookPhoto,
      callPartnerTookScreenshot,
      callPartnerScreenLoading, callPartnerScreenStalled, callVideoPaused, callVideoStalled,
      callWeakConnection, callWeakUpload, callCameraOffBattery, callCameraOffHot, callVideoSideways,
      callScreenShareSideways,
      callScreenShareLying, callScreenShareLyingBoth, callScreenShareTurnOffer, callScreenShareStops,
      callVideoTurnedBack,
      callBubbleScreenShare, callBubbleVoiceScreenShare, callBubbleSharingScreen, callBubblePaused,
      callPictureInPicture,
      callHeartVoice, callHeartVideo, callHeartsVoice, callHeartsVideo,
      callTogetherSheet, callTogetherSheetVideo, callTogetherQuestion, callTogetherRound, callBubbleTogetherMemory,
      callSleep, callSleepTimer, callSleepControls, callSleepToggle, callSleepTurnedOff, callBubbleSleep,
      callSleepVideo, callSleepVideoSideways, callSleepVideoControls, callSleepVideoPaused,
      callDualOwn, callDualOwnSideways, callDualOwnPartnerTurned, callDualOwnBothTurned,
      callDualPartner, callDualPartnerSideways, callDualPartnerSenderTurned, callDualPartnerBothTurned,
      callDualBlockedSharing,
      callDualOwnTurnMotion, callDualPartnerTurnMotion, callDualOwnMotion, callDualOwnSidewaysMotion,
      callDualOwnQuickMotion, callDualOwnFlip, callDualPartnerMotion, callDualTakeoverMotion,
      callOwnCameraPartnerPlays,
      callDualOwnAway, callDualOwnSidewaysAway, callDualPartnerAway, callDualPartnerSidewaysAway,
      callDualPartnerSwapMotion, callDualOwnPartnerOff, callSweep,
    ] + callsQuiet

    // MARK: The call screen

    static let callReady = DeveloperScenario(
      "call-ready", "Call · ready to call",
      "The screen paeonia://call opens before calling Robin, without dialing", .calls
    ) { _ in
      DeveloperCallScreenHost(readyToCall: CallReadyPrompt(video: false))
    }
    static let callReadyVideo = DeveloperScenario(
      "call-ready-video", "Call · ready to video call",
      "The screen paeonia://call?video=1 opens before video calling Robin, camera off", .calls
    ) { _ in
      DeveloperCallScreenHost(readyToCall: CallReadyPrompt(video: true))
    }
    static let callOutgoing = screen("call-outgoing", "Call · calling", "Robin's phone rings", phase: .ringing)
    static let callIncoming = screen(
      "call-incoming", "Call · incoming",
      "Robin calls while the app is open, with Decline, Answer with video and Answer",
      phase: .ringing, direction: .incoming
    ) { $0.ringsInApp = true }
    static let callOutgoingVideo = screen(
      "call-outgoing-video", "Call · calling with video",
      "Robin's phone rings for a video call, and your own camera fills the screen", phase: .ringing
    ) {
      $0.isVideo = true
      $0.camera.isOn = true
    }
    static let callIncomingVideo = screen(
      "call-incoming-video", "Call · incoming video call",
      "Robin's video call rings while the app is open, with Decline, Answer with video and Answer",
      phase: .ringing, direction: .incoming
    ) {
      $0.ringsInApp = true
      $0.isVideo = true
    }
    static let callConnecting = screen(
      "call-connecting", "Call · connecting", "Robin answered and the phones connect", phase: .connecting)
    static let callActiveVoice = screen(
      "call-active-voice", "Call · voice", "A voice call four minutes in", phase: DeveloperCallFixture.active)
    static let callActiveVoiceMutedSpeaker = screen(
      "call-active-voice-muted-speaker", "Call · muted on speaker", "Muted, with the sound on the speaker",
      phase: DeveloperCallFixture.active
    ) {
      $0.isMuted = true
      $0.audioRoute = .speaker
    }
    static let callActiveVoiceAirPods = screen(
      "call-active-voice-airpods", "Call · AirPods", "The system's sound picker in place of Speaker",
      phase: DeveloperCallFixture.active
    ) { $0.audioRoute = .external(name: "AirPods Pro") }
    static let callMicrophoneWaiting = screen(
      "call-microphone-waiting", "Call · microphone not allowed yet",
      "Answered from the Lock Screen before allowing the microphone", phase: DeveloperCallFixture.active
    ) { $0.isWaitingForMicrophone = true }
    static let callActiveVideo = screen(
      "call-active-video", "Call · video", "Both cameras on", phase: DeveloperCallFixture.active
    ) {
      $0.camera.isOn = true
      $0.partnerCameras = .oneCamera(.on)
      $0.partnerPictures.first.aspectRatio = 9.0 / 16
      $0.viewfinderFraming = CallCameraFraming(lane: .first, size: CGSize(width: 402, height: 874))
    }
    static let callVideoOwnCamera = screen(
      "call-video-own-camera", "Call · your camera only", "Your camera on, Robin's off",
      phase: DeveloperCallFixture.active
    ) { $0.camera.isOn = true }
    static let callVideoBackCamera = screen(
      "call-video-back-camera", "Call · back camera",
      "Your back camera alone, on a phone that can't send both, with the flashlight, the zoom slider and flip",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera
    ) {
      DeveloperCallFixture.backCameraAlone(&$0)
    }
    static let callReconnecting = screen(
      "call-reconnecting", "Call · reconnecting", "The connection dropped and the phones try again",
      phase: .reconnecting(since: DeveloperCallFixture.startedAt))
    static let callReconnectingVideo = screen(
      "call-reconnecting-video", "Call · video reconnecting",
      "A video call's connection dropped, with the status and Robin's place in the top bar",
      phase: .reconnecting(since: DeveloperCallFixture.startedAt)
    ) {
      $0.camera.isOn = true
      $0.partnerCameras = .oneCamera(.on)
      $0.partnerPictures.first.aspectRatio = 9.0 / 16
    }
    static let callEnded = screen("call-ended", "Call · ended", "Call ended", phase: .ended(.hungUp))
    static let callEndedNoAnswer = screen(
      "call-ended-no-answer", "Call · no answer", "Robin did not answer, with Voice message and Call again",
      phase: .ended(.noAnswer))
    static let callEndedCouldNotRing = screen(
      "call-ended-could-not-ring", "Call · could not ring",
      "Robin's phone could not ring, with Voice message and Call again",
      phase: .ended(.couldNotRing))
    static let callNoAnswerReply = screen(
      "call-no-answer-reply", "Call · no answer with a reply",
      "Robin declined with a message, which shows above Voice message and Call again",
      phase: .ended(.noAnswer), followUp: CallFollowUpPreview(reply: "I'll call you in 10 min"))
    static let callNoAnswerRecording = screen(
      "call-no-answer-recording", "Call · voice message after no answer",
      "A voice message recording on the no-answer screen, seven seconds in",
      phase: .ended(.noAnswer), followUp: CallFollowUpPreview(recordingElapsed: 7))
    static let callFailedOffline = screen(
      "call-failed-offline", "Call · offline", "The phone has no connection", phase: .ended(.failed(.offline)))

    // MARK: Over the app

    static let callRejoin = DeveloperScenario(
      "call-rejoin", "Call · rejoin pill",
      "Paeonia closed during a call with Robin, whose phone still waits, and the pill at the top rejoins it",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(callToRejoin: CallToRejoin(wasOnThisDevice: true))
    }

    static let callIncomingPill = DeveloperScenario(
      "call-incoming-pill", "Call · incoming pill", "Robin's call ringing in its pill at the top of Us", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: .ringing, direction: .incoming) { $0.ringsInApp = true },
        presentation: .small)
    }

    static let callBubbleVoiceGame = DeveloperScenario(
      "call-bubble-voice-game", "Call · voice bubble over a game",
      "Four in a Row with the call shrunk to its bubble. Robin is in the game too", .calls
    ) { _ in
      DeveloperCallLocalFlow(session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active),
        presentation: .small, game: true, partnerPlays: true)
    }

    static let callBubbleVideoGame = DeveloperScenario(
      "call-bubble-video-game", "Call · video bubble over a game",
      "Four in a Row with Robin's video in the bubble. Robin is in the game too", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          $0.camera.isOn = true
          $0.partnerCameras = .oneCamera(.on)
          $0.partnerPictures.first.aspectRatio = 9.0 / 16
        },
        presentation: .small, game: true, partnerPlays: true)
    }

    static let callBubblePartnerOpenedGame = DeveloperScenario(
      "call-bubble-partner-opened-game", "Call · Robin opens a game during a video call",
      "Robin opens Mind Meld while the video bubble is over Us, and the pill under the bubble names it",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          $0.camera.isOn = true
          $0.partnerCameras = .oneCamera(.on)
          $0.partnerPictures.first.aspectRatio = 9.0 / 16
        },
        presentation: .small, partnerOpensGame: true)
    }

    static let callBubblePartnerLeftGame = DeveloperScenario(
      "call-bubble-partner-left-game", "Call · Robin leaves a game during a video call",
      "Robin closes Mind Meld while the video bubble is over Us, and the pill under the bubble goes", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          $0.camera.isOn = true
          $0.partnerCameras = .oneCamera(.on)
          $0.partnerPictures.first.aspectRatio = 9.0 / 16
        },
        presentation: .small, partnerLeavesGame: true)
    }

    static let callScreenPartnerOpenedGame = DeveloperScenario(
      "call-screen-partner-opened-game", "Call · Robin opens a game during a full-screen video call",
      "Robin opens Mind Meld while the video call fills the screen, and the pill above the controls says so",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          $0.camera.isOn = true
          $0.partnerCameras = .oneCamera(.on)
          $0.partnerPictures.first.aspectRatio = 9.0 / 16
        },
        partnerOpensGame: true)
    }

    static let callScreenVoicePartnerPlays = DeveloperScenario(
      "call-screen-voice-partner-plays", "Call · full-screen voice call while Robin plays",
      "Robin is in Four in a Row during a full-screen voice call, so the pill under the name says so", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active), partnerPlays: true)
    }

    static let callScreenVideoPartnerPlays = DeveloperScenario(
      "call-screen-video-partner-plays", "Call · full-screen video call while Robin plays",
      "Robin is in Four in a Row during a full-screen video call, so the pill above the controls names the game", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          $0.camera.isOn = true
          $0.partnerCameras = .oneCamera(.on)
          $0.partnerPictures.first.aspectRatio = 9.0 / 16
        },
        partnerPlays: true)
    }

    static let callScreenGameYourTurn = DeveloperScenario(
      "call-screen-game-your-turn", "Call · your turn during a full-screen video call",
      "Robin plays in Four in a Row while the video call covers it, and the call says it is your turn", .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          $0.camera.isOn = true
          $0.partnerCameras = .oneCamera(.on)
          $0.partnerPictures.first.aspectRatio = 9.0 / 16
        },
        game: true, partnerMoves: true)
    }

    static let callScreenGameYourTurnZoom = DeveloperScenario(
      "call-screen-game-your-turn-zoom", "Call · your turn with the back camera's zoom slider",
      "Robin plays in Four in a Row while your back camera is on. The call keeps saying so, and a tap brings the "
        + "zoom slider up under it",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.backCameraAlone(&$0)
        },
        backCamera: DeveloperCallFixture.backCamera, game: true, partnerMoves: true,
        partnerPlays: true)
    }

    static let callScreenPartnerMessage = DeveloperScenario(
      "call-screen-partner-message", "Call · Robin writes during a full-screen voice call",
      "Robin writes in Just us while the voice call fills the screen, and the message shows above the buttons",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active),
        partnerDoes: DeveloperPresenceFixture.message)
    }

    static let callBubbleJustUs = DeveloperScenario(
      "call-bubble-just-us", "Call · bubble over Just us", "The voice bubble over the chat, where nothing records",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active), presentation: .small,
        coupleCalls: .rows)
    }

    static let callNightCheck = DeveloperScenario(
      "call-night-check", "Call · night check", "It's 02:14 for Robin. Call anyway?", .calls
    ) { _ in
      DeveloperCallLocalFlow(game: true, nightPrompt: DeveloperCallFixture.nightPrompt)
    }

    static let callNightMenu = DeveloperScenario(
      "call-night-menu", "Call · night menu", "The phone menu with Robin's time, 02:14 for Robin, in its header",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        game: true, partnerTimeZone: DeveloperCallFixture.zoneWhereItIsNight, partnerAnswers: true)
    }

    static let callGameToolbar = DeveloperScenario(
      "call-game-toolbar", "Call · game toolbar", "Score, call, chat and the menu in Four in a Row", .calls
    ) { _ in DeveloperCallLocalFlow(game: true) }

    static let callUsTab = DeveloperScenario(
      "call-us-tab", "Call · Us", "The call button in the header on Us", .calls
    ) { _ in DeveloperCallLocalFlow() }

    static let callJustUsRows = DeveloperScenario(
      "call-just-us-rows", "Call · rows in Just us",
      "A finished call, your unanswered call, one you declined and a missed one", .calls
    ) { _ in DeveloperCallLocalFlow(coupleCalls: .rows) }

    static let callJustUsReplies = DeveloperScenario(
      "call-just-us-replies", "Call · replies to calls in Just us",
      "Your reply to Robin's call you declined, Robin's reply to yours, and your voice message after no answer",
      .calls
    ) { _ in DeveloperCallLocalFlow(coupleCalls: .replies) }

    static let callCard = DeveloperScenario(
      "call-card", "Call · card in Just us",
      "A finished call with three photos, a game and a daily question, beside a plain call row", .calls
    ) { _ in DeveloperCallLocalFlow(coupleCalls: .card) }

    static let callJustUsTalk = DeveloperScenario(
      "call-just-us-talk", "Call · asks to talk in Just us",
      "Your ask Robin answered with a time, one that ran out, one a call answered, and Robin's open ask", .calls
    ) { _ in DeveloperCallLocalFlow(coupleCalls: .talk) }

    static let justUsLocationAsk = DeveloperScenario(
      "just-us-location-ask", "Just us · asks for location",
      "Your ask, one Robin accepted, one you said Not now to, and Robin's open ask", .calls
    ) { _ in DeveloperCallLocalFlow(coupleCalls: .locationAsk) }

    static func screen(
      _ id: String, _ title: String, _ detail: String, phase: CallPhase, direction: CallDirection = .outgoing,
      backCamera: CallBackCamera? = nil, turn: CallTurn? = nil, followUp: CallFollowUpPreview? = nil,
      pins: CallScreenPins = CallScreenPins(),
      configure: @escaping @Sendable (inout CallSession) -> Void = { _ in }
    ) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .calls) { _ in
        DeveloperCallScreenHost(
          session: DeveloperCallFixture.session(phase: phase, direction: direction) {
            $0.isTurned = turn?.isSideways == true
            configure(&$0)
          },
          backCamera: backCamera, turn: turn, pins: pins, followUp: followUp)
      }
    }
  }

  /// The couple and the call the scenarios show.
  nonisolated enum DeveloperCallFixture {
    static let startedAt = Date.now.addingTimeInterval(-252)
    static let active = CallPhase.active(since: startedAt)
    static let callID = UUID(uuidString: "ca11ca11-0000-4000-8000-000000000001") ?? UUID()
    /// The back camera as `CallCameras` starts it: at 1×, with the flashlight off.
    static let backCamera = CallBackCamera(
      zoom: CameraZoom(range: 0.5...10, stops: [1, 2, 5], factor: 1),
      isTorchOn: false
    )

    static let participants = DailyChallengeParticipants(
      currentUserID: DeveloperScenarioFixture.currentUserID,
      currentDisplayName: "Alex",
      currentProfilePhotoAssetID: DeveloperAvatarFixture.ownPhoto,
      partnerUserID: DeveloperScenarioFixture.partnerUserID,
      partnerDisplayName: "Robin",
      partnerProfilePhotoAssetID: DeveloperAvatarFixture.partnerPhoto
    )

    /// The question as it reads at 02:14 on Robin's clock.
    static var nightPrompt: CallStarter.NightPrompt {
      let utc = TimeZone(identifier: "UTC") ?? .gmt
      var components = DateComponents(year: 2_026, month: 11, day: 14, hour: 2, minute: 14)
      components.timeZone = utc
      let date = Calendar(identifier: .gregorian).date(from: components) ?? .now
      return CallStarter.NightPrompt(partnerName: "Robin", localTime: CallNightCheck.localTime(at: date, in: utc))
    }

    /// A time zone where it is 02:14 right now, so the call menu always shows the night header.
    static var zoneWhereItIsNight: TimeZone? {
      let target = 2 * 3_600 + 14 * 60
      let utcSeconds = Int(Date.now.timeIntervalSince1970) % 86_400
      var offset = (target - utcSeconds) % 86_400
      if offset > 12 * 3_600 { offset -= 86_400 }
      if offset < -12 * 3_600 { offset += 86_400 }
      return TimeZone(secondsFromGMT: offset)
    }

    /// Both cameras on, Robin's held upright.
    static func bothCameras(_ session: inout CallSession) {
      session.camera.isOn = true
      session.partnerCameras = .oneCamera(.on)
      session.partnerPictures.first.aspectRatio = 9.0 / 16
    }

    /// Robin shares their phone's screen, held upright or, with `wide`, on its side. With `lying`, Robin lies on
    /// their side with an app drawn sideways, so the picture comes upright and its app sideways in it.
    static func partnerShares(_ session: inout CallSession, wide: Bool = false, lying: CallTurn = .none) {
      let size = sharedScreenSize(wide: wide)
      session.isPartnerSharingScreen = true
      session.partnerScreenAspectRatio = size.width / size.height
      session.partnerScreenTurn.heard(CallShareSideways(turn: lying))
    }

    static func sharedScreenSize(wide: Bool) -> CGSize {
      wide ? CGSize(width: 650, height: 300) : CGSize(width: 300, height: 650)
    }

    static func session(
      phase: CallPhase, direction: CallDirection = .outgoing, configure: (inout CallSession) -> Void = { _ in }
    ) -> CallSession {
      var session = CallSession(id: callID, direction: direction, phase: phase)
      configure(&session)
      return session
    }

    nonisolated enum CoupleChatKind: Sendable {
      case rows
      /// Messages that reply to calls: yours to Robin's call you declined, Robin's to your call
      /// that reads "No answer", and your voice message after no answer.
      case replies
      case card
      /// Your ask Robin answered with a time last night and the call after it, Robin's ask that ran
      /// out, your ask a call answered, and Robin's open ask, which is the newest.
      case talk
      /// Asks for location in every state, with Robin's open ask the newest.
      case locationAsk
    }

    static let cardPhotos: [(UUID, String)] = [
      (UUID(uuidString: "ca11ca11-0000-4000-8000-0000000000a1") ?? UUID(), "scenario-memory-oslo-opera"),
      (UUID(uuidString: "ca11ca11-0000-4000-8000-0000000000a2") ?? UUID(), "scenario-memory-oslo-cafe"),
      (UUID(uuidString: "ca11ca11-0000-4000-8000-0000000000a3") ?? UUID(), "scenario-memory-oslo-frogner"),
    ]

    /// "Just us" with its plain call rows (`rows`), a 42-minute call card with three photos, Four
    /// in a Row, and today's question beside a plain call row (`card`), or asks to talk (`talk`).
    static func coupleChat(
      kind: CoupleChatKind = .rows
    ) -> (summary: ThreadChatSummary, messages: [ThreadChatMessage]) {
      let threadID = UUID(uuidString: "ca11ca11-0000-4000-8000-0000000000c0") ?? UUID()
      let messages = switch kind {
      case .rows: coupleChatRows(threadID: threadID)
      case .replies: coupleChatReplies(threadID: threadID)
      case .card: coupleChatCard(threadID: threadID)
      case .talk: coupleChatTalk(threadID: threadID)
      case .locationAsk: coupleChatLocationAsks(threadID: threadID)
      }
      let newest = messages[messages.count - 1]
      let summary = ThreadChatSummary(
        threadID: threadID, coupleID: DeveloperScenarioFixture.coupleID, subject: .couple,
        createdAt: messages[0].createdAt, updatedAt: newest.createdAt, lastMessageID: newest.id,
        lastMessageAt: newest.createdAt, lastMessageSenderUserID: newest.senderUserID, lastMessageBody: newest.body,
        lastMessageCall: newest.call, lastMessageTalk: newest.talk,
        lastMessageLocationAsk: newest.locationAsk)
      return (summary, messages)
    }

    private static func coupleChatMessage(
      _ index: Int, threadID: UUID, from sender: UUID, minutesAgo: Double, body: String = "",
      call: ThreadChatCall? = nil, talk: ThreadChatTalk? = nil, voice: ThreadChatVoice? = nil,
      locationAsk: ThreadChatLocationAsk.State? = nil, replyTo: ThreadChatItemID? = nil
    ) -> ThreadChatMessage {
      ThreadChatMessage(
        id: coupleChatMessageID(index), threadID: threadID, subjectID: ThreadChatSubject.couple.id,
        senderUserID: sender, body: body, createdAt: Date.now.addingTimeInterval(-minutesAgo * 60),
        clientOperationID: nil, delivery: .sent, voice: voice, replyTo: replyTo, call: call, talk: talk,
        locationAsk: locationAsk.map { ThreadChatLocationAsk(state: $0, expiresAt: .now.addingTimeInterval(3_600)) })
    }

    private static func coupleChatMessageID(_ index: Int) -> UUID {
      UUID(uuidString: String(format: "ca11ca11-0000-4000-8000-%012d", index)) ?? UUID()
    }

    /// A decline's reply is written a millisecond after the call's row (`calls:decline_call`).
    private static let declineReplyGap = 0.001 / 60

    private static func coupleChatReplies(threadID: UUID) -> [ThreadChatMessage] {
      let alex = DeveloperScenarioFixture.currentUserID
      let robin = DeveloperScenarioFixture.partnerUserID
      let missed = ThreadChatCall(outcome: .missed, durationSeconds: nil)
      return [
        coupleChatMessage(1, threadID: threadID, from: robin, minutesAgo: 4 * 60, body: "Free tonight?"),
        coupleChatMessage(
          2, threadID: threadID, from: robin, minutesAgo: 70,
          call: ThreadChatCall(outcome: .missed, durationSeconds: nil, end: .declined)),
        coupleChatMessage(
          3, threadID: threadID, from: alex, minutesAgo: 70 - declineReplyGap,
          body: String(localized: .callsReplyCallLater), replyTo: .message(coupleChatMessageID(2))),
        // Robin declined this one, which Alex's copy of the row does not say.
        coupleChatMessage(4, threadID: threadID, from: alex, minutesAgo: 40, call: missed),
        coupleChatMessage(
          5, threadID: threadID, from: robin, minutesAgo: 40 - declineReplyGap,
          body: String(localized: .callsReplyTextMe), replyTo: .message(coupleChatMessageID(4))),
        coupleChatMessage(6, threadID: threadID, from: alex, minutesAgo: 12, call: missed),
        coupleChatMessage(
          7, threadID: threadID, from: alex, minutesAgo: 11,
          voice: ThreadChatVoice(data: silentRecording(seconds: 7), durationMs: 7_000),
          replyTo: .message(coupleChatMessageID(6))),
      ]
    }

    /// A quiet WAV recording, so the voice message's player loads as a sent one does.
    private static func silentRecording(seconds: Int) -> Data {
      let sampleRate: UInt32 = 8_000
      let samples = Data(count: Int(sampleRate) * seconds * 2)
      func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
      var wav = Data("RIFF".utf8)
      wav += bytes(UInt32(36 + samples.count))
      wav += Data("WAVEfmt ".utf8)
      wav += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(sampleRate)
      wav += bytes(sampleRate * 2) + bytes(UInt16(2)) + bytes(UInt16(16))
      wav += Data("data".utf8) + bytes(UInt32(samples.count)) + samples
      return wav
    }

    private static func coupleChatRows(threadID: UUID) -> [ThreadChatMessage] {
      let alex = DeveloperScenarioFixture.currentUserID
      let robin = DeveloperScenarioFixture.partnerUserID
      return [
        coupleChatMessage(1, threadID: threadID, from: robin, minutesAgo: 26 * 60, body: "Call me when you're home?"),
        coupleChatMessage(
          2, threadID: threadID, from: alex, minutesAgo: 25 * 60,
          call: ThreadChatCall(outcome: .completed, durationSeconds: 745, isVideo: true)),
        coupleChatMessage(3, threadID: threadID, from: alex, minutesAgo: 25 * 60 - 2, body: "That was nice ❤️"),
        coupleChatMessage(
          4, threadID: threadID, from: alex, minutesAgo: 95,
          call: ThreadChatCall(outcome: .missed, durationSeconds: nil)),
        coupleChatMessage(
          5, threadID: threadID, from: robin, minutesAgo: 40,
          call: ThreadChatCall(outcome: .missed, durationSeconds: nil, end: .declined)),
        coupleChatMessage(
          6, threadID: threadID, from: robin, minutesAgo: 30,
          call: ThreadChatCall(outcome: .missed, durationSeconds: nil, isVideo: true)),
        coupleChatMessage(
          7, threadID: threadID, from: robin, minutesAgo: 12,
          call: ThreadChatCall(outcome: .missed, durationSeconds: nil)),
        coupleChatMessage(
          8, threadID: threadID, from: alex, minutesAgo: 5,
          call: ThreadChatCall(outcome: .completed, durationSeconds: 25_920, asleep: true)),
      ]
    }

    private static func coupleChatCard(threadID: UUID) -> [ThreadChatMessage] {
      let alex = DeveloperScenarioFixture.currentUserID
      let robin = DeveloperScenarioFixture.partnerUserID
      let memoryID = UUID(uuidString: "aaaaaaa1-aaaa-aaaa-aaaa-aaaaaaaaaaaa") ?? UUID()
      let cardCall = ThreadChatCall(
        outcome: .completed,
        durationSeconds: 42 * 60,
        isVideo: false,
        memoryID: memoryID,
        photoMediaAssetIDs: cardPhotos.map(\.0),
        games: [.connectFour],
        dailyQuestion: ThreadChatCall.DailyQuestion(
          instanceID: DeveloperScenarioDailyFixture.questionID,
          questionID: DeveloperScenarioDailyFixture.questionID,
          shortPromptEN: "A small moment today",
          shortPromptNB: "Et lite øyeblikk i dag",
          bothAnswered: true
        )
      )
      return [
        coupleChatMessage(1, threadID: threadID, from: robin, minutesAgo: 3 * 60, body: "Quick check-in before lunch?"),
        coupleChatMessage(
          2, threadID: threadID, from: alex, minutesAgo: 2 * 60 + 50,
          call: ThreadChatCall(outcome: .completed, durationSeconds: 245)),
        coupleChatMessage(3, threadID: threadID, from: robin, minutesAgo: 55, body: "Free for a proper catch-up?"),
        coupleChatMessage(4, threadID: threadID, from: alex, minutesAgo: 12, call: cardCall),
        coupleChatMessage(5, threadID: threadID, from: robin, minutesAgo: 10, body: "Best hour of the week ❤️"),
      ]
    }

    private static func coupleChatLocationAsks(threadID: UUID) -> [ThreadChatMessage] {
      let alex = DeveloperScenarioFixture.currentUserID
      let robin = DeveloperScenarioFixture.partnerUserID
      let asks: [(UUID, ThreadChatLocationAsk.State)] = [
        (alex, .expired), (alex, .accepted), (robin, .expired), (robin, .accepted), (robin, .declined), (robin, .asked),
      ]
      return asks.enumerated().map { index, ask in
        coupleChatMessage(
          index + 1, threadID: threadID, from: ask.0, minutesAgo: Double(asks.count - index) * 9, locationAsk: ask.1)
      }
    }

    private static func coupleChatTalk(threadID: UUID) -> [ThreadChatMessage] {
      let alex = DeveloperScenarioFixture.currentUserID
      let robin = DeveloperScenarioFixture.partnerUserID
      let now = Date.now
      // An ask made `minutesAgo`, which runs out two hours after it.
      func talk(
        _ state: ThreadChatTalk.State, minutesAgo: Double, answer: ThreadChatTalk.Answer? = nil,
        plannedFor: Date? = nil
      ) -> ThreadChatTalk {
        ThreadChatTalk(
          state: state, expiresAt: now.addingTimeInterval((120 - minutesAgo) * 60), answer: answer,
          plannedFor: plannedFor)
      }
      return [
        coupleChatMessage(
          1, threadID: threadID, from: alex, minutesAgo: 26 * 60,
          talk: talk(
            .answered, minutesAgo: 26 * 60, answer: .tonight, plannedFor: now.addingTimeInterval(-22 * 3_600))),
        coupleChatMessage(
          2, threadID: threadID, from: alex, minutesAgo: 22 * 60,
          call: ThreadChatCall(outcome: .completed, durationSeconds: 2_520)),
        coupleChatMessage(
          3, threadID: threadID, from: robin, minutesAgo: 6 * 60, talk: talk(.expired, minutesAgo: 6 * 60)),
        coupleChatMessage(
          4, threadID: threadID, from: alex, minutesAgo: 3 * 60,
          talk: talk(.answered, minutesAgo: 3 * 60, answer: .call)),
        coupleChatMessage(
          5, threadID: threadID, from: alex, minutesAgo: 3 * 60 - 1,
          call: ThreadChatCall(outcome: .completed, durationSeconds: 640)),
        coupleChatMessage(6, threadID: threadID, from: robin, minutesAgo: 4, talk: talk(.asked, minutesAgo: 4)),
      ]
    }
  }

  /// A call engine that does nothing but zoom, turn the flashlight and your camera on and off, and
  /// change sleep mode. Its video is a still photo of each person, so the tiles look like a call,
  /// and Robin is in Oslo.
  @MainActor
  final class DeveloperCallEngine: CallEngineActions {
    weak var center: CallCenter?
    let timing = DeveloperCameraTiming()

    func startCall(
      video _: Bool, callBackPartnerID _: UUID?, coupleID _: UUID?,
      isStillWanted _: @escaping @MainActor () -> Bool
    ) {}
    func answer(withVideo _: Bool) {}
    func decline() {}
    func end() {}
    func setMuted(_ isMuted: Bool) { center?.session?.isMuted = isMuted }
    func toggleSpeaker() {}
    func setCameraOn(_ isOn: Bool) { center?.developerCameras { $0.camera.isOn = isOn } }
    func flipCamera() { center?.developerCameras { $0.camera.flip($0.localCameras.plan.bothBlock) } }
    func toggleFrontCamera() {
      center?.developerCameras { $0.camera.toggleFrontCamera($0.localCameras.plan.bothBlock) }
    }
    func swapCameras() { center?.developerCameras { $0.camera.swapMain() } }
    func setScreenShapes(_ shapes: CallScreenShapes) {
      guard center?.session?.stripShape != shapes.strip else { return }
      center?.developerCameras {
        $0.stripShape = shapes.strip
        // Robin's main camera stays the one they chose, as their phone sends the new shape without a flip.
        if $0.partnerCameras.sendsBoth {
          DeveloperCallFixture.partnerSendsBothCameras(main: $0.partnerCameras.main, &$0)
        }
      }
    }
    // swiftlint:disable:next async_without_await
    func followCallContext() async {}
    func holdEnded() {}

    func dismissEnded() {
      if center?.session?.isEnded == true { center?.session = nil }
    }

    func endCallToRejoin() {
      center?.callToRejoin = nil
    }

    // swiftlint:disable:next async_without_await
    func releaseAudio(of _: UUID) async -> Bool { true }

    func sendHeart() -> Bool {
      center?.session?.heartPulses += 1
      return true
    }

    func shareTogether(_: CallTogether) {}

    /// Robin talks without a pause while not muted, in syllables about four times a second, so any screenshot shows
    /// the ring.
    func readPartnerVoice() -> CallVoiceSample? {
      guard center?.session?.isPartnerMuted != true else { return nil }
      let now = Date.now.timeIntervalSinceReferenceDate
      let syllable = 0.2 + 0.8 * abs(sin(2 * .pi * 2 * now))
      return CallVoiceSample(
        level: 0.1 * syllable, rtpTimestamp: UInt32(truncatingIfNeeded: Int(now * 48_000)))
    }

    func setBackCameraZoom(_ factor: Double) { center?.developerZoom(factor) }
    func focusCamera(at _: CGPoint, in _: CGSize) -> Bool { true }
    func setBackCameraTorch(_ isOn: Bool) { center?.developerTorch(isOn) }
    func setSleepMode(_ isOn: Bool) { center?.developerSleepMode(isOn) }
    func wakeUpHere() { center?.developerWakeUpHere() }
    func setSleepTimer(_ timer: CallSleepTimer) { center?.developerSleepTimer(timer) }

    // swiftlint:disable:next async_without_await
    func partnerTimeZone() async -> TimeZone? {
      Self.partnerTimeZone
    }

    static let partnerTimeZone = TimeZone(identifier: "Europe/Oslo")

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

    func makeVideoView(_ source: CallVideoSource) -> UIView {
      let session = center?.session
      return makeVideoView(session?.arrangement(of: source).main ?? .local(.first))
    }

    func makeVideoView(_ video: CallStageVideo) -> UIView {
      DeveloperLaneView(video, center: center)
    }

    func makeBackdropView(_ video: CallStageVideo) -> UIView {
      DeveloperLaneView(video, center: center)
    }

    func makePictureInPictureAnchor(partnerPhoto _: UUID?, partnerName _: String) -> UIView {
      UIView()
    }

    func setPictureInPicturePresence(_: CallPictureInPicturePresence) {}

    func setCamerasShown(_: CallCamerasShown) {}
    func setPartnerFraming(_: CallCameraFraming?, from _: CallVideoSurface, in _: UUID) {}
  }

  /// Reads the session in its own body, so it follows the call from the call's window.
  struct DeveloperCallStripsMarker: View {
    let center: CallCenter

    var body: some View {
      Color.clear.frame(width: 1, height: 1)
        .accessibilityElement()
        .accessibilityIdentifier("calls.strips")
        .accessibilityLabel(Text(verbatim: String(
          format: "signalled %.2f heard %.2f main %@", center.session?.stripShape ?? 0,
          center.session.map(DeveloperCallFixture.partnerStrip) ?? 0,
          center.session?.camera.mode.main == .back ? "back" : "front")))
    }
  }

  /// The full call screen over a plain background. A ringing call plays the ringback, or the ring
  /// for Robin's call, so it can be heard on the simulator.
  struct DeveloperCallScreenHost: View {
    @State private var center: CallCenter
    @State private var sounds = CallSoundPlayer()
    @State private var ring: Task<Void, Never>?
    @State private var presence = PartnerPresenceModel(gateway: UnavailablePartnerPresenceGateway())
    @State private var deepLink: CallDeepLink?

    private let turn: CallTurn?
    private let pins: CallScreenPins
    private let partnerHearts: Bool
    private let followUp: CallFollowUpPreview?
    private let timeline: [DeveloperCallStep]

    /// `pins` holds the heart over Robin or the Together sheet still, for a screenshot.
    /// `partnerHearts` has Robin send a heart every 3 seconds, and `timeline` changes the call at the
    /// moments it names, for a recording.
    init(
      session: CallSession? = nil, readyToCall: CallReadyPrompt? = nil, backCamera: CallBackCamera? = nil,
      turn: CallTurn? = nil, pins: CallScreenPins = CallScreenPins(), partnerHearts: Bool = false,
      followUp: CallFollowUpPreview? = nil, timeline: [DeveloperCallStep] = [],
      partnerTimeZone: TimeZone? = DeveloperCallEngine.partnerTimeZone
    ) {
      self.turn = turn
      self.pins = pins
      self.partnerHearts = partnerHearts
      self.followUp = followUp
      self.timeline = timeline
      let engine = DeveloperCallEngine()
      let center = CallCenter(engine: engine, session: session)
      center.backCamera = backCamera
      center.partnerTimeZone = partnerTimeZone
      engine.center = center
      _center = State(initialValue: center)
      _deepLink = State(initialValue: readyToCall.map { CallDeepLink(video: $0.video) })
    }

    /// `-paeonia-scenario-call-hud shown|hidden` starts the controls that way, whatever reads the screen, and
    /// `-paeonia-scenario-call-place here|away` says where Robin is.
    private var launchedPins: CallScreenPins {
      var pins = pins
      let defaults = UserDefaults.standard
      pins.hud = defaults.string(forKey: "paeonia-scenario-call-hud").flatMap(CallHUDPin.init) ?? pins.hud
      pins.place = switch defaults.string(forKey: "paeonia-scenario-call-place") {
      case "here": .withYou
      case "away": .notInApp
      default: pins.place
      }
      return pins
    }

    var body: some View {
      Color.paeoniaBackgroundPrimary
        .ignoresSafeArea()
        // With a couple, so the screens show what sends to "Just us". Nothing here sends.
        .callOverlay(
          participants: DeveloperCallFixture.participants, presence: presence,
          coupleID: DeveloperScenarioFixture.coupleID, deepLink: $deepLink)
        .environment(center)
        .environment(\.callTurnOverride, turn)
        .environment(\.callScreenPins, launchedPins)
        .task {
          guard partnerHearts else { return }
          while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            center.session?.heartPulses += 1
            center.session?.partnerHearts += 1
            CallHaptics.heart()
          }
        }
        .task {
          var elapsed = Duration.zero
          for step in timeline {
            try? await Task.sleep(for: step.after - elapsed)
            elapsed = step.after
            center.developerCameras(step.change)
          }
        }
        // What this screen told Robin and what Robin told this one, for scripts/call-frames, and which of this
        // person's cameras is main, for scripts/call-sweep. In the call's window, because the app's hides under
        // the full call screen.
        .environment(\.callOverlayDeveloperMarker, AnyView(DeveloperCallStripsMarker(center: center)))
        .environment(\.callFollowUpPreview, followUp)
        .environment(\.profilePhotoImageProvider, DeveloperAvatarPhotoProvider())
        .onAppear {
          guard let session = center.session, session.phase == .ringing else { return }
          if session.direction == .incoming {
            ring = CallRinger.ring()
          } else {
            sounds.setRingback(true)
          }
        }
        .onDisappear {
          sounds.stopAll()
          ring?.cancel()
        }
    }
  }
#endif
