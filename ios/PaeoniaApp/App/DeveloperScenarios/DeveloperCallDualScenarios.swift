#if DEBUG
  import SwiftUI
  import UIKit

  /// The call screen while a phone sends both cameras: this person's, with Robin's one camera, and
  /// Robin's, with this person's one. Each picture of both cameras is a square, shown whole.
  nonisolated extension DeveloperScenario {
    static let callDualCameras: [DeveloperScenario] = [
      callDualOwn, callDualOwnSideways, callDualPartner, callDualPartnerSideways, callDualBlockedSharing,
    ]

    static let callDualOwn = screen(
      "call-dual-own", "Call · you send both cameras",
      "Robin's camera fills the top half and yours the bottom half: the back camera whole, with the front "
        + "camera small in its corner, and the both cameras button beside flip above the buttons",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      $0.runDeveloperCameras()
    }
    static let callDualOwnSideways = screen(
      "call-dual-own-sideways", "Call · you send both cameras on the phone's side",
      "The phone is held with its top to the left, so Robin's camera and your two cameras sit side by side",
      phase: DeveloperCallFixture.active, backCamera: DeveloperCallFixture.backCamera, turn: .left
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
      $0.runDeveloperCameras()
    }
    static let callDualPartner = screen(
      "call-dual-partner", "Call · Robin sends both cameras",
      "Robin's two cameras sit above each other, the back camera first, each whole, with your camera in "
        + "the top right",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerSendsBothCameras(&$0)
    }
    static let callDualPartnerSideways = screen(
      "call-dual-partner-sideways", "Call · Robin sends both cameras and the phone is on its side",
      "The phone is held with its top to the left, so Robin's two cameras sit side by side, each whole",
      phase: DeveloperCallFixture.active, turn: .left
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerSendsBothCameras(&$0)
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

  nonisolated extension DeveloperCallFixture {
    /// Robin sends both cameras, the back camera on the second lane as the main one.
    static func partnerSendsBothCameras(_ session: inout CallSession) {
      session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
      session.partnerPictures = CallByLane(repeating: CallPicture(aspectRatio: CallCameraCrop.aspectRatio))
    }
  }

  nonisolated extension CallSession {
    /// What this phone's cameras do and send for the person's choice, under the share and sleep mode
    /// the session shows on a cool phone that can run both, as the media session reports it. The front
    /// camera is on the first lane and the back camera on the second.
    mutating func runDeveloperCameras() {
      let plan = CallCameraPolicy.plan(camera, CallCameraConditions(
        canRunBoth: true, isSharingScreen: isSharingScreen, isSleepModeOn: sleep.isOn, heat: .normal))
      let lenses = plan.mode?.lenses ?? []
      let states = CallByLane<CallCameraState> { lane in
        lenses.contains { Self.lane(of: $0) == lane } ? .on : .off
      }
      let main = plan.mode.map { Self.lane(of: $0.main) } ?? .first
      localCameras = CallLocalCameras(plan: plan, sending: CallCameraSending(states: states, main: main))
      localAspectRatios = CallByLane { lane in
        states[lane] != .off && plan.mode?.isBoth == true ? CallCameraCrop.aspectRatio : nil
      }
    }

    private static func lane(of lens: CallCameraLens) -> CallCameraLane {
      lens == .front ? .first : .second
    }
  }

  /// The stills Robin's and Alex's pictures are in the scenarios: each person's photo for the camera
  /// on the first lane, and a place for the one on the second. A person with two pictures shows them as
  /// squares, as the crop leaves them.
  @MainActor
  enum DeveloperCallStills {
    static func view(for video: CallStageVideo, in session: CallSession?) -> UIView {
      let wideScreen = (session?.partnerScreenAspectRatio ?? 0) > 1
      let isSquare = session.map { !$0.arrangement(of: video.source).isWhole } ?? false
      let image: UIImage? = switch video {
      case let .local(lane): picture(lane, person: DeveloperAvatarFixture.ownPhoto, place: "scenario-memory-oslo-opera")
      case let .partner(lane):
        picture(lane, person: DeveloperAvatarFixture.partnerPhoto, place: "scenario-memory-oslo-frogner")
      case .partnerScreen: DeveloperSharedScreen.image(wide: wideScreen)
      }
      let view = UIImageView(image: isSquare ? image.map(square) : image)
      view.contentMode = .scaleAspectFill
      view.backgroundColor = .black
      return view
    }

    private static func picture(_ lane: CallCameraLane, person: UUID, place: String) -> UIImage? {
      if lane == .first {
        return DeveloperAvatarFixture.photoData(for: person).flatMap(UIImage.init(data:))
      }
      return Bundle.main.url(forResource: place, withExtension: "jpg").flatMap { UIImage(contentsOfFile: $0.path) }
    }

    private static func square(_ image: UIImage) -> UIImage {
      guard let source = image.cgImage else { return image }
      let side = min(source.width, source.height)
      let rect = CGRect(x: (source.width - side) / 2, y: (source.height - side) / 2, width: side, height: side)
      guard let cropped = source.cropping(to: rect) else { return image }
      return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }
  }
#endif
