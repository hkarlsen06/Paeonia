#if DEBUG
  import SwiftUI
  import UIKit

  /// The time a phone's cameras take, for the call recordings, which the developer engine otherwise
  /// changes in one step. A camera that starts sends its first frame a moment after the person asks
  /// (`cameraStart`). A camera of Robin's that starts shows its first frame here a moment after Robin's
  /// message says it starts (`partnerFirstFrame`). Each picture shows what the app's video view shows
  /// (`DeveloperLaneView`).
  @MainActor
  @Observable
  final class DeveloperCameraTiming {
    /// Inside the 0.5 to 2.3 s that a phone's second camera takes to its first frame.
    static let cameraStart = Duration.milliseconds(1_200)
    /// Inside the 0.5 to 2.3 s from Robin's `camera` message to the first frame of the camera it starts.
    static let partnerFirstFrame = Duration.milliseconds(1_000)

    /// The lens on each lane that has sent a frame, nil until the first change.
    @ObservationIgnored
    private var sent: CallByLane<CallCameraLens?>?
    /// Robin's lanes that started and show no frame yet, each with its start.
    @ObservationIgnored
    private var partnerStarts: [CallCameraLane: UUID] = [:]

    /// `session` as the phone has it right after a change, from `before` and what `runDeveloperCameras`
    /// planned: a lens that has sent no frame yet still starts, so its lane sends the lens it had or
    /// nothing. `again` runs once a camera's first frame comes.
    func hold(_ session: inout CallSession, before: CallSession, again: @escaping () -> Void) {
      var sent = sent ?? before.localCameras.lenses
      var cameras = session.localCameras
      for lane in CallCameraLane.allCases {
        guard let lens = cameras.planned[lane] else {
          sent[lane] = nil
          continue
        }
        guard sent[lane] != lens else { continue }
        cameras.lenses[lane] = sent[lane]
        Task { [weak self] in
          try? await Task.sleep(for: Self.cameraStart)
          guard let self, self.sent?[lane] != lens else { return }
          self.sent?[lane] = lens
          again()
        }
      }
      self.sent = sent
      cameras.sending = CallCameraSending(
        lanes: CallByLane { CallOwnLane(planned: cameras.planned[$0], sending: cameras.lenses[$0]) },
        main: cameras.plan.mode?.main, isPaused: false)
      session.localCameras = cameras
      session.localAspectRatios = CallByLane { lane in
        cameras.lenses[lane] == nil ? nil : DeveloperCallFixture.wholeFrame(turned: session.isTurned)
      }
      startPartnerLanes(&session, before: before, again: again)
    }

    /// A lane of Robin's that starts, or turns on from off, shows its first frame `partnerFirstFrame` later.
    private func startPartnerLanes(_ session: inout CallSession, before: CallSession, again: @escaping () -> Void) {
      for lane in CallCameraLane.allCases {
        let state = session.partnerCameras.states[lane]
        if state != .starting, state != .on {
          partnerStarts[lane] = nil
        } else if before.partnerCameras.states[lane] == .off, partnerStarts[lane] == nil {
          let start = UUID()
          partnerStarts[lane] = start
          Task { [weak self] in
            try? await Task.sleep(for: Self.partnerFirstFrame)
            guard let self, partnerStarts[lane] == start else { return }
            partnerStarts[lane] = nil
            again()
          }
        }
        session.partnerPictures[lane].isStarting = partnerStarts[lane] != nil
      }
    }
  }

  /// One picture as the app's video view shows it (`CallVideoLayerView`): nothing before its lane's
  /// first frame, which leaves the view black, and then the lane's latest frame, a still of the camera's
  /// whole frame filling the view. This person's own lanes keep their last frame when they stop, and the
  /// partner's forget theirs once the stage has closed their picture (`CallEngine.forgetPartnerLanesOff`).
  @MainActor
  final class DeveloperLaneView: UIView {
    private let video: CallStageVideo
    private weak var calls: CallCenter?
    private let picture = UIImageView()
    private var forgets: Task<Void, Never>?

    init(_ video: CallStageVideo, center: CallCenter?) {
      self.video = video
      calls = center
      super.init(frame: .zero)
      clipsToBounds = true
      backgroundColor = .black
      picture.contentMode = .scaleAspectFill
      picture.frame = bounds
      picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      addSubview(picture)
      follow()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) is not supported")
    }

    private func follow() {
      withObservationTracking { show(calls?.session) } onChange: { [weak self] in
        Task { @MainActor in self?.follow() }
      }
    }

    private func show(_ session: CallSession?) {
      guard let session else { return }
      switch video {
      case let .local(lane):
        if session.localCameras.sending.states[lane] != .off {
          picture.image = DeveloperCallStills.image(for: video, in: session)
        }
      case let .partner(lane):
        showPartner(lane, in: session)
      case .partnerScreen:
        picture.image = DeveloperCallStills.image(for: video, in: session)
      }
    }

    private func showPartner(_ lane: CallCameraLane, in session: CallSession) {
      if session.partnerCameras.states[lane] != .off {
        forgets?.cancel()
        forgets = nil
        guard !session.partnerPictures[lane].isStarting else { return }
        picture.image = DeveloperCallStills.image(for: video, in: session)
      } else if picture.image != nil, forgets == nil {
        forgets = Task { [weak self] in
          try? await Task.sleep(for: PaeoniaMotion.callSlideDuration)
          guard !Task.isCancelled else { return }
          self?.picture.image = nil
        }
      }
    }
  }
#endif
