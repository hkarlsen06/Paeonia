#if DEBUG
  import SwiftUI
  import UIKit

  /// The call screen while a phone sends both cameras: this person's, with Robin's one camera, and
  /// Robin's, with this person's one. Every camera then sends a tall 3:4 or a wide 4:3 picture
  /// (`CallCameraCrop`), shown whole, or a square while either phone is turned.
  nonisolated extension DeveloperScenario {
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
      "The phone is held with its top to the left, so your two cameras and Robin's sit side by side, yours "
        + "first, away from the call's buttons",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera, turn: .left
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      DeveloperCallFixture.usesSquares(true, &$0)
    }
    static let callDualOwnSquares = screen(
      "call-dual-own-squares", "Call · you send both cameras and Robin holds their phone on its side",
      "Your phone is upright and Robin's is on its side, so Robin's square and your two squares are "
        + "stacked, your back camera's with the front camera small in its corner",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      DeveloperCallFixture.usesSquares(true, &$0)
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
      "The phone is held with its top to the left, so Robin's two cameras sit side by side, the back camera "
        + "first, each whole",
      phase: DeveloperCallFixture.active, turn: .left
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.usesSquares(true, &$0)
      DeveloperCallFixture.partnerSendsBothCameras(&$0)
    }
    static let callDualPartnerSquares = screen(
      "call-dual-partner-squares", "Call · Robin sends both cameras and holds their phone on its side",
      "Your phone is upright and Robin's is on its side, so Robin's two cameras are squares stacked, "
        + "with your square preview in the lower picture's corner",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.usesSquares(true, &$0)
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
  nonisolated extension DeveloperScenario {
    private static let ownMotionTimeline = [
      DeveloperCallStep(after: .seconds(3)) { $0.camera.flip() },
      DeveloperCallStep(after: .seconds(7)) { $0.camera.swapMain() },
      DeveloperCallStep(after: .seconds(11)) { $0.camera.flip() },
      DeveloperCallStep(after: .seconds(15)) { $0.camera.flip() },
    ]

    private static func callDualOwnMotion(
      _ id: String, _ title: String, _ detail: String, turn: CallTurn? = nil,
      timeline: [DeveloperCallStep] = ownMotionTimeline
    ) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .calls) { _ in
        DeveloperCallScreenHost(
          session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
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
      "Your camera spins as the flip button opens the stage into Robin's picture and yours, a tap on the small "
        + "camera swaps the two, and flip closes it and opens it again, every few seconds")
    static let callDualOwnSidewaysMotion = callDualOwnMotion(
      "call-dual-own-sideways-motion", "Call · you flip to both cameras and back on the phone's side",
      "The same as flipping to both cameras and back, with the phone held with its top to the left", turn: .left)
    static let callDualOwnFlip = callDualOwnMotion(
      "call-dual-own-flip", "Call · you flip to both cameras by hand",
      "Your front camera with Robin's one camera, waiting for a tap on flip, so a recording can time the spin "
        + "from the tap",
      timeline: [])
    static let callDualOwnQuickMotion = callDualOwnMotion(
      "call-dual-own-quick-motion", "Call · you flip to both cameras and straight back",
      "You flip back to the front camera while both are still turning on, so the stage turns back as soon as it has "
        + "landed, with no jump",
      timeline: [
        DeveloperCallStep(after: .seconds(3)) { $0.camera.flip() },
        DeveloperCallStep(after: .seconds(3.4)) { $0.camera.flip() },
      ])
    static let callDualOwnTurnMotion = DeveloperScenario(
      "call-dual-own-turn-motion", "Call · you send both cameras and Robin turns their phone",
      "Robin's phone goes on its side and back every few seconds, so the three pictures grow into squares, "
        + "stacked on your upright screen, and return to the tall and wide shapes",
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
          DeveloperCallStep(after: .seconds(3)) { DeveloperCallFixture.usesSquares(true, &$0) },
          DeveloperCallStep(after: .seconds(8)) { DeveloperCallFixture.usesSquares(false, &$0) },
          DeveloperCallStep(after: .seconds(13)) { DeveloperCallFixture.usesSquares(true, &$0) },
        ])
    }
    static let callDualPartnerTurnMotion = DeveloperScenario(
      "call-dual-partner-turn-motion", "Call · Robin sends both cameras and turns their phone",
      "Robin's phone goes on its side and back every few seconds, so their two cameras grow into squares and "
        + "return to the tall and wide shapes",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          DeveloperCallFixture.partnerSendsBothCameras(&$0)
        },
        timeline: [
          DeveloperCallStep(after: .seconds(3)) { DeveloperCallFixture.usesSquares(true, &$0) },
          DeveloperCallStep(after: .seconds(8)) { DeveloperCallFixture.usesSquares(false, &$0) },
          DeveloperCallStep(after: .seconds(13)) { DeveloperCallFixture.usesSquares(true, &$0) },
        ])
    }
    static let callDualPartnerMotion = DeveloperScenario(
      "call-dual-partner-motion", "Call · Robin turns both cameras on and off",
      "Robin's picture opens into their two cameras and closes again, every few seconds", .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
          $0.runDeveloperCameras()
        },
        timeline: [
          DeveloperCallStep(after: .seconds(3)) { DeveloperCallFixture.partnerSendsBothCameras(&$0) },
          DeveloperCallStep(after: .seconds(8)) { DeveloperCallFixture.partnerSendsOneCamera(&$0) },
          DeveloperCallStep(after: .seconds(13)) { DeveloperCallFixture.partnerSendsBothCameras(&$0) },
        ])
    }
  }

  /// A change to the call a recording makes `after` the call screen opens, as the person's own choice
  /// or Robin's cameras would.
  nonisolated struct DeveloperCallStep: Sendable {
    let after: Duration
    let change: @Sendable (inout CallSession) -> Void
  }

  nonisolated extension DeveloperCallFixture {
    /// The strip Robin's screen shows your second picture in, which differs from this screen's so a
    /// check sees which of the two your picture follows.
    static let partnerStrip: CGFloat = 1.5

    /// Robin sends both cameras, the back camera on the second lane as the main one, and this
    /// phone's lone camera answers with its wide shape.
    static func partnerSendsBothCameras(_ session: inout CallSession) {
      session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .second, isCropped: true)
      session.shownCrops.partner = CallByLane(repeating: true)
      let usesSquares = session.localCameras.plan.usesSquares
      session.partnerPictures = CallByLane {
        CallPicture(aspectRatio: CallCameraCrop.ofBothCameras(
          isMain: $0 == .second, usesSquares: usesSquares, strip: session.stripShape).aspectRatio)
      }
      session.runDeveloperCameras()
    }

    /// Either phone is held on its side, which the next `runDeveloperCameras` keeps, as the media
    /// session would with the holds it hears.
    static func usesSquares(_ usesSquares: Bool, _ session: inout CallSession) {
      session.localCameras.plan.usesSquares = usesSquares
      if session.partnerCameras.sendsBoth {
        partnerSendsBothCameras(&session)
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
      session.partnerCameras = .oneCamera(.on)
      session.shownCrops.partner = CallByLane(repeating: false)
      session.partnerPictures = CallByLane { $0 == .first ? CallPicture(aspectRatio: 9.0 / 16) : CallPicture() }
      session.runDeveloperCameras()
    }
  }

  nonisolated extension CallSession {
    /// What this phone's cameras do and send for the person's choice, under the share, sleep mode and
    /// partner's cameras the session shows on a cool phone that can run both (unless the plan says it
    /// can't, which this keeps), as the media session reports it. The front camera is on the first lane
    /// and the back camera on the second. Robin's lone camera turns wide while this phone sends both, as
    /// their phone would.
    mutating func runDeveloperCameras() {
      let plan = CallCameraPolicy.plan(camera, CallCameraConditions(
        canRunBoth: localCameras.plan.bothBlock != .unsupported, isSharingScreen: isSharingScreen,
        isSleepModeOn: sleep.isOn, heat: .normal, shownByPartner: .large, shownHere: .small,
        partnerSendsBoth: partnerCameras.sendsBoth,
        isTurned: localCameras.plan.usesSquares, partnerIsTurned: false,
        partnerStrip: DeveloperCallFixture.partnerStrip))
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
        return plan.crop(of: lens)?.aspectRatio
      }
      partnerAnswers(bothCameras: localCameras.sending.sendsBoth)
    }

    /// Robin's lone camera turns wide, or a square while either phone is turned, once Robin hears that
    /// this phone sends `bothCameras`, and back to its own shape once it hears that it doesn't.
    mutating func partnerAnswers(bothCameras: Bool) {
      let partner = partnerCameras.main
      guard partnerCameras.isOn, !partnerCameras.sendsBoth else { return }
      let strip = CallCameraCrop.strip(stripShape)
      let shape = bothCameras ? (localCameras.plan.usesSquares ? CallCameraCrop.square : strip) : nil
      partnerPictures[partner].aspectRatio = shape?.aspectRatio ?? 9.0 / 16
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
      let wideScreen = (session?.partnerScreenAspectRatio ?? 0) > 1
      let shape = session.flatMap { $0.isCrop(video) ? $0.frameAspectRatio(of: video) : nil }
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
