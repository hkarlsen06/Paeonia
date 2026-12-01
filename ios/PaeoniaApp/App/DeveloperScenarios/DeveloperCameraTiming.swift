#if DEBUG
  import SwiftUI
  import UIKit

  /// The time a phone's cameras take, for the call recordings, which the developer engine otherwise
  /// changes in one step. A camera that starts sends its first frame a moment after the person asks
  /// (`cameraStart`), and Robin's phone answers what this one sends with its new crop a moment after
  /// that (`partnerReply`). A camera of Robin's that starts shows its first frame here a moment after
  /// Robin's message says it sends (`partnerFirstFrame`). Each picture shows what the app's video view
  /// shows (`DeveloperLaneView`).
  @MainActor
  @Observable
  final class DeveloperCameraTiming {
    /// Inside the 0.5 to 2.3 s that a phone's second camera takes to its first frame.
    static let cameraStart = Duration.milliseconds(1_200)
    /// A trip to Robin's phone and back with the first frame of Robin's new crop.
    static let partnerReply = Duration.milliseconds(300)
    /// Robin's lanes whose frames come cut to the strip ahead of Robin's message (`DeveloperCallStep.cutAhead`).
    var cutAhead: Set<CallCameraLane> = []
    /// Inside the 0.5 to 2.3 s from Robin's `camera` message to the first frame of the camera it starts.
    static let partnerFirstFrame = Duration.milliseconds(1_000)

    /// The lens on each lane that has sent a frame, nil until the first change.
    @ObservationIgnored
    private var sent: CallByLane<CallCameraLens?>?
    /// Whether Robin's phone has heard that this one sends both cameras.
    @ObservationIgnored
    private var partnerHeardBoth: Bool?
    @ObservationIgnored
    private var replyWanted: Bool?
    /// Robin's lanes that started and show no frame yet, each with its start.
    @ObservationIgnored
    private var partnerStarts: [CallCameraLane: UUID] = [:]

    /// `session` as the phone has it right after a change, from `before` and what `runDeveloperCameras`
    /// planned: a lens that has sent no frame yet still starts, so its lane sends the lens it had or
    /// nothing, and Robin's crop stays as it was until Robin hears. `again` runs once a camera's first
    /// frame or Robin's answer comes.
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
        session.localAspectRatios[lane] = sent[lane] == nil ? nil : before.localAspectRatios[lane]
        Task { [weak self] in
          try? await Task.sleep(for: Self.cameraStart)
          guard let self, self.sent?[lane] != lens else { return }
          self.sent?[lane] = lens
          again()
        }
      }
      self.sent = sent
      let carried = cameras.plan.carriedOut(by: cameras.lenses)
      cameras.sending = CallCameraSending(
        lanes: CallByLane { CallOwnLane(planned: cameras.planned[$0], sending: cameras.lenses[$0]) },
        main: cameras.plan.mode?.main, isPaused: false, isCropped: carried.cropsPictures)
      session.localCameras = cameras
      session.shownCrops.local = CallByLane(repeating: carried.cropsPictures)
      for lane in CallCameraLane.allCases {
        guard let lens = cameras.lenses[lane] else { continue }
        session.localAspectRatios[lane] = carried.crop(of: lens)?.aspectRatio(sideways: session.isTurned)
      }
      answer(&session, before: before, again: again)
      startPartnerLanes(&session, before: before, again: again)
    }

    /// A lane of Robin's that turns on shows its first frame `partnerFirstFrame` later.
    private func startPartnerLanes(_ session: inout CallSession, before: CallSession, again: @escaping () -> Void) {
      for lane in CallCameraLane.allCases {
        let isOn = session.partnerCameras.states[lane] == .on
        if !isOn {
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

    /// Robin keeps the crop of what it heard last, and hears what this phone sends a reply later.
    private func answer(_ session: inout CallSession, before: CallSession, again: @escaping () -> Void) {
      let sendsBoth = session.localCameras.sending.sendsBoth
      let heard = partnerHeardBoth ?? before.localCameras.sending.sendsBoth
      partnerHeardBoth = heard
      session.partnerAnswers(bothCameras: heard)
      guard heard != sendsBoth, replyWanted != sendsBoth else { return }
      replyWanted = sendsBoth
      Task { [weak self] in
        try? await Task.sleep(for: Self.partnerReply)
        guard let self, replyWanted == sendsBoth else { return }
        replyWanted = nil
        partnerHeardBoth = sendsBoth
        again()
      }
    }
  }

  /// One picture as the app's video view shows it (`CallVideoLayerView`): nothing before its lane's
  /// first frame, which leaves the view black, or clear for a cut picture, and then the lane's latest
  /// frame. This person's own lanes keep their last frame when they stop, and the partner's forget
  /// theirs once the stage has closed their picture (`CallEngine.forgetPartnerLanesOff`).

  @MainActor
  final class DeveloperLaneView: UIImageView {
    private let video: CallStageVideo
    private weak var calls: CallCenter?
    private var forgets: Task<Void, Never>?
    /// Robin's frames cut ahead of their message wait for it, as the app's feeds do (`CallEarlyCut`).
    private var earlyCut = CallEarlyCut()
    private var earlyCutDeadline: Task<Void, Never>?

    init(_ video: CallStageVideo, center: CallCenter?) {
      self.video = video
      calls = center
      super.init(frame: .zero)
      contentMode = .scaleAspectFill
      clipsToBounds = true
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
        backgroundColor = session.isCrop(video) ? .clear : .black
        if session.localCameras.sending.states[lane] != .off {
          image = DeveloperCallStills.image(for: video, in: session)
        }
      case let .partner(lane):
        showPartner(lane, in: session)
      case .partnerScreen:
        backgroundColor = .black
        image = DeveloperCallStills.image(for: video, in: session)
      }
    }

    private func showPartner(_ lane: CallCameraLane, in session: CallSession) {
      backgroundColor = session.partnerCameras.isCropped ? .clear : .black
      if session.partnerCameras.states[lane] != .off {
        forgets?.cancel()
        forgets = nil
        let timing = (calls?.engine as? DeveloperCallEngine)?.timing
        let inStrip = session.laysOutInStrip(lane)
        let ahead = timing?.cutAhead.contains(lane) == true && !inStrip
        let now = ProcessInfo.processInfo.systemUptime
        earlyCut.layOut(inStrip: inStrip, at: now)
        guard earlyCut.frame(isCut: ahead || (inStrip && session.isCrop(video)), at: now) else {
          earlyCutDeadline?.cancel()
          let wait = (earlyCut.release ?? now) - now
          earlyCutDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            show(calls?.session)
          }
          return
        }
        earlyCutDeadline?.cancel()
        earlyCutDeadline = nil
        image = DeveloperCallStills.image(for: video, in: session, cutTo: ahead ? session.stripShape : nil)
      } else if image != nil, forgets == nil {
        forgets = Task { [weak self] in
          try? await Task.sleep(for: PaeoniaMotion.callSlideDuration)
          guard !Task.isCancelled else { return }
          self?.image = nil
        }
      }
    }
  }
#endif
