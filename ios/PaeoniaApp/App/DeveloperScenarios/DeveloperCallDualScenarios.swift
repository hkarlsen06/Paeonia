#if DEBUG
  import SwiftUI
  import UIKit

  /// The call screen while a phone sends both cameras: this person's, with Robin's one camera, and
  /// Robin's, with this person's one. The main camera sends its 3:4 picture as its phone is held, tall or
  /// wide, and the other picture fills the strip the viewer's screen leaves (`CallTileArrangement.line`), in
  /// each of the four pairs of upright and turned phones.
  nonisolated extension DeveloperScenario {
    static let callDualOwnPartnerOff = screen(
      "call-dual-own-partner-off", "Call · you send both cameras and Robin's camera is off",
      "Your two cameras in a preview over Robin's face. A tap on it fills the screen with them, and Robin's face "
        + "takes the small tile",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      $0.partnerCameras = .off
      $0.runDeveloperCameras()
    }
    static let callDualOwn = screen(
      "call-dual-own", "Call · you send both cameras",
      "Robin's wide camera on top and your two below: the back camera big and tall, with the front camera "
        + "small and wide in its corner, flip and the zoom slider in its bottom corner and middle",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      $0.runDeveloperCameras()
    }
    static let callDualOwnSideways = screen(
      "call-dual-own-sideways", "Call · you send both cameras on the phone's side",
      "The phone is held with its top to the left, so Robin's strip and your back camera, wide, sit side by side, "
        + "yours first, away from the call's buttons",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera, turn: .left
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      $0.runDeveloperCameras()
    }
    static let callDualOwnPartnerTurned = screen(
      "call-dual-own-partner-turned", "Call · you send both cameras and Robin holds their phone on its side",
      "Your phone is upright and Robin's is on its side, so Robin's picture and your back camera stack, "
        + "Robin's the strip the room leaves",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      DeveloperCallFixture.partnerIsTurned(true, &$0)
    }
    static let callDualOwnBothTurned = screen(
      "call-dual-own-both-turned", "Call · you send both cameras and both phones are on their sides",
      "Both phones are held on their sides, so Robin's strip and your wide back camera sit side by side, filling "
        + "the screen",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera, turn: .left
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      DeveloperCallFixture.partnerIsTurned(true, &$0)
    }
    static let callDualPartner = screen(
      "call-dual-partner", "Call · Robin sends both cameras",
      "Robin's back camera big and tall on top, their face small and wide below it, each whole, with your "
        + "wide camera in the lower picture's corner",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerSendsBothCameras(&$0)
    }
    static let callDualPartnerSideways = screen(
      "call-dual-partner-sideways", "Call · Robin sends both cameras and the phone is on its side",
      "The phone is held with its top to the left and Robin's is upright, so their tall back camera and "
        + "their face, the strip the room leaves, sit side by side, centered",
      phase: DeveloperCallFixture.active, turn: .left
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerSendsBothCameras(&$0)
    }
    static let callDualPartnerSenderTurned = screen(
      "call-dual-partner-sender-turned", "Call · Robin sends both cameras and holds their phone on its side",
      "Your phone is upright and Robin's is on its side, so their wide back camera is whole at full width "
        + "and their face below it is at most a square, with your preview in its corner",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerIsTurned(true, &$0)
      DeveloperCallFixture.partnerSendsBothCameras(&$0)
    }
    static let callDualPartnerBothTurned = screen(
      "call-dual-partner-both-turned", "Call · Robin sends both cameras and both phones are on their sides",
      "Both phones are held on their sides, so Robin's wide back camera and their face sit side by side, "
        + "filling the screen, with your preview in the face's corner",
      phase: DeveloperCallFixture.active, turn: .left
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerIsTurned(true, &$0)
      DeveloperCallFixture.partnerSendsBothCameras(&$0)
    }
    static let callOwnCameraPartnerPlays = DeveloperScenario(
      "call-own-camera-partner-plays", "Call · your camera fills the ringing call while Robin plays",
      "Robin is in Four in a Row, and the pill that names the game sits above the flip button "
        + "instead of sharing its height",
      .calls
    ) { _ in
      DeveloperCallLocalFlow(
        session: DeveloperCallFixture.session(phase: .ringing) {
          $0.isVideo = true
          $0.camera.isOn = true
          $0.runDeveloperCameras()
        },
        partnerPlays: true)
    }
    static let callDualBlockedSharing = screen(
      "call-dual-blocked-sharing", "Call · flipped to both cameras while you share your screen",
      "You flipped to the back camera and then shared your screen, so the back camera sends alone, with "
        + "the flashlight, the zoom slider and the flip button above the call's buttons",
      phase: .ringing, backCamera: DeveloperCallFixture.backCamera
    ) {
      $0.isVideo = true
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      $0.screenShare = .on
      $0.runDeveloperCameras()
    }
  }

  /// For a recording: Robin sends one camera and you start with your front camera. You flip to both cameras,
  /// swap which is main, flip back to the front camera and flip to both again, each a few seconds after the last.
  /// The first flip waits until the first video has come on and the controls have hidden by themselves, so
  /// neither lands next to a flip in the recording.
  nonisolated extension DeveloperScenario {
    private static let ownMotionTimeline = [
      DeveloperCallStep(after: .seconds(7)) { $0.camera.flip() },
      DeveloperCallStep(after: .seconds(9.5)) { $0.camera.swapMain() },
      DeveloperCallStep(after: .seconds(13)) { $0.camera.flip() },
      DeveloperCallStep(after: .seconds(16.5)) { $0.camera.flip() },
    ]

    private static func callDualOwnMotion(
      _ id: String, _ title: String, _ detail: String, turn: CallTurn? = nil,
      timeline: [DeveloperCallStep] = ownMotionTimeline
    ) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .calls) { _ in
        DeveloperCallScreenHost(
          session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
            $0.isTurned = turn?.isSideways == true
            DeveloperCallFixture.bothCameras(&$0)
            $0.camera = CallCameraChoice(isOn: true, mode: .single(.front))
            $0.runDeveloperCameras()
          },
          turn: turn,
          timeline: timeline)
      }
    }

    static let callDualOwnMotion = callDualOwnMotion(
      "call-dual-own-motion", "Call · you flip to both cameras and back",
      "Your back camera slides up from the bottom as the flip button opens the stage into Robin's picture and "
        + "yours, a tap on the small camera swaps the two, and flip slides it out and in again, every few seconds")
    static let callDualOwnSidewaysMotion = callDualOwnMotion(
      "call-dual-own-sideways-motion", "Call · you flip to both cameras and back on the phone's side",
      "The same as flipping to both cameras and back, with the phone held with its top to the left", turn: .left)
    static let callDualOwnFlip = callDualOwnMotion(
      "call-dual-own-flip", "Call · you flip to both cameras by hand",
      "Your front camera with Robin's one camera, waiting for a tap on flip, so a recording can time the slide "
        + "from the tap",
      timeline: [])
    static let callDualOwnQuickMotion = callDualOwnMotion(
      "call-dual-own-quick-motion", "Call · you flip to both cameras and straight back",
      "You flip back to the front camera while both are still turning on, so the back camera slides out again "
        + "with no jump",
      timeline: [
        DeveloperCallStep(after: .seconds(3)) { $0.camera.flip() },
        DeveloperCallStep(after: .seconds(3.4)) { $0.camera.flip() },
      ])
    static let callDualOwnTurnMotion = DeveloperScenario(
      "call-dual-own-turn-motion", "Call · you send both cameras and Robin turns their phone",
      "Robin's phone goes on its side and back every few seconds, so Robin's strip and your back camera change "
        + "shape on your upright screen",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
          $0.runDeveloperCameras()
        },
        backCamera: DeveloperCallFixture.backCamera,
        timeline: [
          DeveloperCallStep(after: .seconds(3)) { DeveloperCallFixture.partnerIsTurned(true, &$0) },
          DeveloperCallStep(after: .seconds(8)) { DeveloperCallFixture.partnerIsTurned(false, &$0) },
          DeveloperCallStep(after: .seconds(13)) { DeveloperCallFixture.partnerIsTurned(true, &$0) },
        ])
    }
    static let callDualPartnerTurnMotion = DeveloperScenario(
      "call-dual-partner-turn-motion", "Call · Robin sends both cameras and turns their phone",
      "Robin's phone goes on its side and back every few seconds, so their back camera turns wide and the face "
        + "below it takes what room is left",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          DeveloperCallFixture.partnerSendsBothCameras(&$0)
        },
        timeline: [
          DeveloperCallStep(after: .seconds(3)) { DeveloperCallFixture.partnerIsTurned(true, &$0) },
          DeveloperCallStep(after: .seconds(8)) { DeveloperCallFixture.partnerIsTurned(false, &$0) },
          DeveloperCallStep(after: .seconds(13)) { DeveloperCallFixture.partnerIsTurned(true, &$0) },
        ])
    }
    static let callDualPartnerMotion = DeveloperScenario(
      "call-dual-partner-motion", "Call · Robin turns both cameras on and off",
      "Robin's back camera slides down from the top as their face moves into the strip, and back out again, "
        + "every few seconds, and their back camera shows a spinner until its first frame comes. Robin's face "
        + "comes cut to the strip just before their message, as on phones",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          $0.runDeveloperCameras()
        },
        timeline: [
          DeveloperCallStep(after: .seconds(2.85), cutAhead: [.first]),
          DeveloperCallStep(after: .seconds(3)) { DeveloperCallFixture.partnerSendsBothCameras(&$0) },
          DeveloperCallStep(after: .seconds(8), cutAhead: []),
          DeveloperCallStep(after: .seconds(8)) { DeveloperCallFixture.partnerSendsOneCamera(&$0) },
          DeveloperCallStep(after: .seconds(12.85), cutAhead: [.first]),
          DeveloperCallStep(after: .seconds(13)) { DeveloperCallFixture.partnerSendsBothCameras(&$0) },
        ])
    }
  }

  /// For a recording: Robin sends both cameras and swaps which is main, and back, a few seconds apart. Robin's
  /// phone cuts both lanes at once, so the frames of the new shapes come just before the message that says so.
  nonisolated extension DeveloperScenario {
    static let callDualPartnerSwapMotion = DeveloperScenario(
      "call-dual-partner-swap-motion", "Call · Robin swaps their two cameras",
      "Robin's face and back camera trade places in one motion, every few seconds, though their frames of the "
        + "new shapes come just before their message",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          DeveloperCallFixture.partnerSendsBothCameras(&$0)
        },
        timeline: [
          DeveloperCallStep(after: .seconds(2.85), cutAhead: [.second]),
          DeveloperCallStep(after: .seconds(2.85)) { DeveloperCallFixture.partnerFramesOfMain(.first, &$0) },
          DeveloperCallStep(after: .seconds(3)) { DeveloperCallFixture.partnerSendsBothCameras(main: .first, &$0) },
          DeveloperCallStep(after: .seconds(7.85), cutAhead: [.first]),
          DeveloperCallStep(after: .seconds(7.85)) { DeveloperCallFixture.partnerFramesOfMain(.second, &$0) },
          DeveloperCallStep(after: .seconds(8)) { DeveloperCallFixture.partnerSendsBothCameras(main: .second, &$0) },
        ])
    }
  }

  /// For a recording: you send both cameras, and Robin starts sending both after you. Robin's `both` message
  /// comes first, and your phone gives up its back camera at once (`CallTurns`). Robin's `camera` message comes
  /// 1.5 s later, after their back camera's first frame, and your pair gives way as Robin's opens, in one slide.
  /// Robin stops a few seconds later.
  nonisolated extension DeveloperScenario {
    static let callDualTakeoverMotion = DeveloperScenario(
      "call-dual-takeover-motion", "Call · Robin starts both cameras while you send both",
      "Your back camera slides out at the bottom as Robin's slides in at the top, in one motion, and Robin's "
        + "slides back out a few seconds later",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
          $0.runDeveloperCameras()
        },
        backCamera: DeveloperCallFixture.backCamera,
        timeline: [
          DeveloperCallStep(after: .seconds(4)) {
            $0.ownPairGivingWay = $0.localCameras
            $0.camera.giveUpBoth()
          },
          DeveloperCallStep(after: .seconds(5.5)) { DeveloperCallFixture.partnerSendsBothCameras(&$0) },
          DeveloperCallStep(after: .seconds(11)) { DeveloperCallFixture.partnerSendsOneCamera(&$0) },
        ])
    }
  }

  /// A change to the call a recording makes `after` the call screen opens, as the person's own choice
  /// or Robin's cameras would.
  nonisolated struct DeveloperCallStep: Sendable {
    let after: Duration
    let change: @Sendable (inout CallSession) -> Void
    /// Robin's lanes whose frames come cut to this screen's strip from now on, ahead of the message that says
    /// so, as video outruns the relay (`CallEarlyCut`). Nil leaves them.
    var cutAhead: Set<CallCameraLane>?

    init(after: Duration, change: @escaping @Sendable (inout CallSession) -> Void) {
      self.after = after
      self.change = change
    }

    /// Robin's `lanes` send frames cut to the strip, which reach this phone before Robin's message.
    init(after: Duration, cutAhead lanes: Set<CallCameraLane>) {
      self.after = after
      change = { _ in }
      cutAhead = lanes
    }
  }

  nonisolated extension DeveloperCallFixture {
    /// Robin's screen, an iPhone as upright or on its side as Robin holds it. The strip it shows your second
    /// picture in is what the stage's geometry gives it, beside the main picture of the phone that sends both.
    static func partnerStrip(_ session: CallSession) -> CGFloat {
      let phone = CGSize(width: 402, height: 874)
      let seen = session.partnerIsTurned ? CGSize(width: phone.height, height: phone.width) : phone
      return CallTileArrangement.stripShape(onScreen: seen, mainRatio: session.bothMainRatio)
    }

    /// Robin sends both cameras, the back camera on the second lane as the main one unless `main` says
    /// otherwise, and this phone's lone camera answers with their strip.
    static func partnerSendsBothCameras(main: CallCameraLane = .second, _ session: inout CallSession) {
      heard(CallCameraSending(states: CallByLane(repeating: .on), main: main, isCropped: true), &session)
      session.shownCrops.partner = CallByLane(repeating: true)
      partnerFramesOfMain(main, &session)
      session.runDeveloperCameras()
    }

    /// Robin's frames come in the shapes of a pair whose main camera is on `main`, before or with the message.
    static func partnerFramesOfMain(_ main: CallCameraLane, _ session: inout CallSession) {
      let (stripShape, partnerIsTurned) = (session.stripShape, session.partnerIsTurned)
      session.partnerPictures = CallByLane {
        CallPicture(aspectRatio: CallCameraCrop.ofBothCameras(isMain: $0 == main, strip: stripShape)
          .aspectRatio(sideways: partnerIsTurned))
      }
    }

    /// Robin's `camera` message, with a frame of each camera that sends already shown here. A recording's
    /// timing makes a camera that starts wait for its first frame (`DeveloperCameraTiming`).
    private static func heard(_ sending: CallCameraSending, _ session: inout CallSession) {
      session.hearPartnerCameras(sending)
      for lane in CallCameraLane.allCases where sending.states[lane] == .on {
        session.partnerFrameShown(on: lane)
      }
    }

    /// Robin holds their phone on its side or upright, as the media session would hear it.
    static func partnerIsTurned(_ isTurned: Bool, _ session: inout CallSession) {
      session.partnerIsTurned = isTurned
      if session.partnerCameras.sendsBoth {
        partnerSendsBothCameras(main: session.partnerCameras.main, &session)
      } else {
        session.runDeveloperCameras()
      }
    }

    /// Your back camera sends alone, as on a phone that can't send both, with Robin's one camera.
    static func backCameraAlone(_ session: inout CallSession) {
      session.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      session.partnerCameras = .oneCamera(.on)
      session.partnerPictures.first.aspectRatio = 9.0 / 16
      session.localCameras.plan.bothBlock = .unsupported
      session.runDeveloperCameras()
    }

    /// Robin's second camera stops, and the front camera on the first lane shows as it did.
    static func partnerSendsOneCamera(_ session: inout CallSession) {
      heard(.oneCamera(.on), &session)
      session.shownCrops.partner = CallByLane(repeating: false)
      session.partnerPictures = CallByLane { $0 == .first ? CallPicture(aspectRatio: 9.0 / 16) : CallPicture() }
      session.runDeveloperCameras()
    }
  }

  nonisolated extension CallSession {
    /// What this phone's cameras do and send for the person's choice, under the share, sleep mode and
    /// partner's cameras the session shows on a cool phone that can run both (unless the plan says it
    /// can't, which this keeps), as the media session reports it. The front camera is on the first lane
    /// and the back camera on the second. Robin's lone camera takes this screen's strip while this phone
    /// sends both, as their phone would.
    mutating func runDeveloperCameras() {
      let plan = CallCameraPolicy.plan(camera, CallCameraConditions(
        canRunBoth: localCameras.plan.bothBlock != .unsupported, isSharingScreen: isSharingScreen,
        isSleepModeOn: sleep.isOn, heat: .normal, shownByPartner: .large, shownHere: .small,
        partnerSendsBoth: partnerCameras.sendsBoth,
        partnerStrip: DeveloperCallFixture.partnerStrip(self)))
      let lenses = plan.mode?.lenses ?? []
      let states = CallByLane<CallCameraState> { lane in
        lenses.contains { Self.lane(of: $0) == lane } ? .on : .off
      }
      let main = plan.mode.map { Self.lane(of: $0.main) } ?? .first
      let laned = CallByLane<CallCameraLens?> { lane in lenses.first { Self.lane(of: $0) == lane } }
      localCameras = CallLocalCameras(
        plan: plan, sending: CallCameraSending(states: states, main: main), lenses: laned, planned: laned)
      shownCrops.local = CallByLane(repeating: plan.cropsPictures)
      localAspectRatios = CallByLane { lane in
        guard states[lane] != .off, let lens = localCameras.lenses[lane] else { return nil }
        return plan.crop(of: lens)?.aspectRatio(sideways: isTurned)
      }
      partnerAnswers(bothCameras: localCameras.sending.sendsBoth)
    }

    /// Robin's lone camera turns to the strip this screen asks for once Robin hears that
    /// this phone sends `bothCameras`, and back to its own shape once it hears that it doesn't.
    mutating func partnerAnswers(bothCameras: Bool) {
      let partner = partnerCameras.main
      guard partnerCameras.isOn, !partnerCameras.sendsBoth else { return }
      let strip = CallCameraCrop.strip(stripShape)
      let shape = bothCameras ? strip : nil
      partnerPictures[partner].aspectRatio = shape?.aspectRatio(sideways: false) ?? 9.0 / 16
      partnerCameras.isCropped = shape != nil
      shownCrops.partner[partner] = shape != nil
    }

    private static func lane(of lens: CallCameraLens) -> CallCameraLane {
      lens == .front ? .first : .second
    }
  }

  /// The stills Robin's and Alex's pictures are in the scenarios: each person's photo for the camera
  /// on the first lane, and a place for the one on the second, each cut to its crop's shape
  /// (`CallCameraCrop`) while it has one.
  @MainActor
  enum DeveloperCallStills {
    static func image(for video: CallStageVideo, in session: CallSession?) -> UIImage? {
      image(for: video, in: session, cut: cut(of: video, in: session))
    }

    /// The shape `video`'s still is cut to, which is `strip` for frames cut ahead of Robin's message, or nil
    /// while it is uncut.
    static func cut(of video: CallStageVideo, in session: CallSession?, ahead strip: CGFloat? = nil) -> CGFloat? {
      strip ?? session.flatMap { $0.isCrop(video) ? $0.frameAspectRatio(of: video) : nil }
    }

    static func image(for video: CallStageVideo, in session: CallSession?, cut shape: CGFloat?) -> UIImage? {
      let wideScreen = (session?.partnerScreenAspectRatio ?? 0) > 1
      let image: UIImage? = switch video {
      case let .local(lane): picture(lane, person: DeveloperAvatarFixture.ownPhoto, place: "scenario-memory-oslo-opera")
      case let .partner(lane):
        picture(lane, person: DeveloperAvatarFixture.partnerPhoto, place: "scenario-memory-oslo-frogner")
      case .partnerScreen: DeveloperSharedScreen.image(wide: wideScreen)
      }
      return shape.flatMap { shape in image.map { cut($0, to: shape) } } ?? image
    }

    private static func picture(_ lane: CallCameraLane, person: UUID, place: String) -> UIImage? {
      if lane == .first {
        return DeveloperAvatarFixture.photoData(for: person).flatMap(UIImage.init(data:))
      }
      return Bundle.main.url(forResource: place, withExtension: "jpg").flatMap { UIImage(contentsOfFile: $0.path) }
    }

    private static func cut(_ image: UIImage, to shape: CGFloat) -> UIImage {
      guard let source = image.cgImage else { return image }
      let size = CallStageLayout.fit(shape, in: CGSize(width: source.width, height: source.height))
      let rect = CGRect(
        x: (CGFloat(source.width) - size.width) / 2, y: (CGFloat(source.height) - size.height) / 2,
        width: size.width, height: size.height
      ).integral
      guard let cropped = source.cropping(to: rect) else { return image }
      return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }
  }
#endif
