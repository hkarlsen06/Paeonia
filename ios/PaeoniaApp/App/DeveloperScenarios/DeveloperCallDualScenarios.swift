#if DEBUG
  import SwiftUI
  import UIKit

  /// The call screen while a phone sends both cameras: this person's, with Robin's one camera, and
  /// Robin's, with this person's one. Every camera then sends a tall 3:4 or a wide 4:3 picture
  /// (`CallCameraCrop`), shown whole.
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
      $0.runDeveloperCameras()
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
      DeveloperCallFixture.partnerSendsBothCameras(&$0)
    }
    static let callOwnCameraPartnerPlays = DeveloperScenario(
      "call-own-camera-partner-plays", "Call · your camera fills the ringing call while Robin plays",
      "Robin is in Four in a Row, and the pill that names the game sits above the both cameras and flip "
        + "buttons instead of sharing their height",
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
      "call-dual-blocked-sharing", "Call · both cameras while you share your screen",
      "You asked for both cameras and then shared your screen, so the back camera sends alone and the "
        + "both cameras button above the call's buttons is lit and dimmed",
      phase: .ringing, backCamera: DeveloperCallFixture.backCamera
    ) {
      $0.isVideo = true
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      $0.screenShare = .on
      $0.runDeveloperCameras()
    }
  }

  /// For a recording: Robin sends one camera and you start with your front camera. You turn both cameras on,
  /// swap which is main, turn them off and turn them on again, each a few seconds after the last.
  nonisolated extension DeveloperScenario {
    private static let ownMotionTimeline = [
      DeveloperCallStep(after: .seconds(3)) { $0.camera.setBoth(true) },
      DeveloperCallStep(after: .seconds(7)) { $0.camera.mode = $0.camera.mode.flipped },
      DeveloperCallStep(after: .seconds(11)) { $0.camera.setBoth(false) },
      DeveloperCallStep(after: .seconds(15)) { $0.camera.setBoth(true) },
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
      "call-dual-own-motion", "Call · you turn both cameras on and off",
      "Your camera spins as the stage opens into Robin's picture and yours, a tap on the small camera swaps the "
        + "two, and both close and open again, every few seconds")
    static let callDualOwnSidewaysMotion = callDualOwnMotion(
      "call-dual-own-sideways-motion", "Call · you turn both cameras on and off on the phone's side",
      "The same as turning both cameras on and off, with the phone held with its top to the left", turn: .left)
    static let callDualOwnQuickMotion = callDualOwnMotion(
      "call-dual-own-quick-motion", "Call · you turn both cameras on and straight off again",
      "You turn both cameras off while they are still turning on, so the stage turns back as soon as it has "
        + "landed, with no jump",
      timeline: [
        DeveloperCallStep(after: .seconds(3)) { $0.camera.setBoth(true) },
        DeveloperCallStep(after: .seconds(3.4)) { $0.camera.setBoth(false) },
      ])
    static let callDualPartnerMotion = DeveloperScenario(
      "call-dual-partner-motion", "Call · Robin turns both cameras on and off",
      "Robin's picture opens into their two cameras and closes again, every few seconds", .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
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
    /// Robin sends both cameras, the back camera on the second lane as the main one, and this
    /// phone's lone camera answers with its wide shape.
    static func partnerSendsBothCameras(_ session: inout CallSession) {
      session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
      session.partnerPictures = CallByLane {
        CallPicture(aspectRatio: ($0 == .second ? CallCameraCrop.main : .other).aspectRatio)
      }
      session.runDeveloperCameras()
    }

    /// Robin's second camera stops, and the front camera on the first lane shows as it did.
    static func partnerSendsOneCamera(_ session: inout CallSession) {
      session.partnerCameras = .oneCamera(.on)
      session.partnerPictures = CallByLane { $0 == .first ? CallPicture(aspectRatio: 9.0 / 16) : CallPicture() }
      session.runDeveloperCameras()
    }
  }

  nonisolated extension CallSession {
    /// What this phone's cameras do and send for the person's choice, under the share, sleep mode and
    /// partner's cameras the session shows on a cool phone that can run both, as the media session
    /// reports it. The front camera is on the first lane and the back camera on the second. Robin's
    /// lone camera turns wide while this phone sends both, as their phone would.
    mutating func runDeveloperCameras() {
      let plan = CallCameraPolicy.plan(camera, CallCameraConditions(
        canRunBoth: true, isSharingScreen: isSharingScreen, isSleepModeOn: sleep.isOn, heat: .normal,
        partnerSendsBoth: partnerCameras.sendsBoth))
      let lenses = plan.mode?.lenses ?? []
      let states = CallByLane<CallCameraState> { lane in
        lenses.contains { Self.lane(of: $0) == lane } ? .on : .off
      }
      let main = plan.mode.map { Self.lane(of: $0.main) } ?? .first
      localCameras = CallLocalCameras(
        plan: plan, sending: CallCameraSending(states: states, main: main),
        lenses: CallByLane { lane in lenses.first { Self.lane(of: $0) == lane } })
      localAspectRatios = CallByLane { lane in
        guard states[lane] != .off, let lens = localCameras.lenses[lane] else { return nil }
        return plan.crop(of: lens)?.aspectRatio
      }
      let partner = partnerCameras.main
      if partnerCameras.isOn, !partnerCameras.sendsBoth {
        let isWide = partnerPictures[partner].aspectRatio.map(CallCameraCrop.isCropped) == true
        let sendsBoth = localCameras.sending.sendsBoth
        if sendsBoth != isWide {
          partnerPictures[partner].aspectRatio = sendsBoth ? CallCameraCrop.other.aspectRatio : 9.0 / 16
        }
      }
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
    static func view(for video: CallStageVideo, in session: CallSession?) -> UIView {
      let view = UIImageView(image: image(for: video, in: session))
      view.contentMode = .scaleAspectFill
      view.backgroundColor = .black
      return view
    }

    static func image(for video: CallStageVideo, in session: CallSession?) -> UIImage? {
      let wideScreen = (session?.partnerScreenAspectRatio ?? 0) > 1
      let shape = session?.frameAspectRatio(of: video).flatMap { CallCameraCrop.isCropped($0) ? $0 : nil }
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
