#if DEBUG
  import SwiftUI

  /// One call screen for every combination of the cameras, the hold, the controls and the place, for
  /// scripts/call-sweep. `-paeonia-scenario-call-case <id>` opens a case, and a case id written to
  /// tmp/paeonia-call-sweep-case switches to it live, so one launch serves the whole sweep. The app writes
  /// the id to tmp/paeonia-call-sweep-shown once the case is on screen.
  nonisolated extension DeveloperScenario {
    static let callSweep = DeveloperScenario(
      "call-sweep", "Call · every combination, for scripts/call-sweep",
      "Your camera, Robin's, how the phone is held, the controls and the place, as the case id names them",
      .calls
    ) { _ in DeveloperCallSweepHost() }
  }

  /// A case is `<own>.<partner>.<hold>.<controls>.<extra>`, such as `both-back.off.left.hidden.place`. The extra is
  /// the partner's place, nothing, or the rotate-screen button with the place too, as the most crowded screen. The
  /// button applies while the phone's hold differs from the call's: the offer to turn when the call is upright,
  /// "turn back" when it follows the phone. The rest add the place too: `share` has this person share their screen,
  /// so its notice shows, `screen` has Robin share theirs, `screen-turn` has Robin's lie on its side, which offers
  /// its own turn button beside the phone's, and `tucked` starts with the previews tucked away at the trailing edge.
  nonisolated struct DeveloperCallSweepCase: Hashable, Sendable {
    enum Camera: String, CaseIterable, Sendable {
      case off, front, back
      case bothBack = "both-back"
      case bothFront = "both-front"
    }

    enum Hold: String, CaseIterable, Sendable {
      case upright, left, right

      var turn: CallTurn? {
        switch self {
        case .upright: nil
        case .left: .left
        case .right: .right
        }
      }
    }

    enum Extra: String, CaseIterable, Sendable {
      case place, none, turn, share, screen
      case screenTurn = "screen-turn"
      case tucked

      func share(_ session: inout CallSession) {
        switch self {
        case .share: session.screenShare = .on
        case .screen: DeveloperCallFixture.partnerShares(&session)
        case .screenTurn: DeveloperCallFixture.partnerShares(&session, lying: .left)
        case .place, .none, .turn, .tucked: break
        }
      }
    }

    var own = Camera.front
    var partner = Camera.front
    var hold = Hold.upright
    var controls = CallHUDPin.shown
    var extra = Extra.place

    init() {}

    init?(id: String) {
      let parts = id.split(separator: ".").map(String.init)
      guard parts.count == 5, let own = Camera(rawValue: parts[0]), let partner = Camera(rawValue: parts[1]),
            let hold = Hold(rawValue: parts[2]), let controls = CallHUDPin(rawValue: parts[3]),
            let extra = Extra(rawValue: parts[4])
      else { return nil }
      (self.own, self.partner, self.hold, self.controls, self.extra) = (own, partner, hold, controls, extra)
    }

    var id: String {
      [own.rawValue, partner.rawValue, hold.rawValue, controls.rawValue, extra.rawValue]
        .joined(separator: ".")
    }

    var hasPlace: Bool { extra != .none }

    var pins: CallScreenPins {
      let turns = extra == .turn || extra == .screenTurn
      return CallScreenPins(
        turnChoice: turns ? CallTurnChoice(turn: hold.turn ?? .left, turnsBack: hold.turn != nil) : nil,
        hud: controls, place: hasPlace ? .withYou : nil, previewsTucked: extra == .tucked ? .trailing : nil)
    }

    var session: CallSession {
      DeveloperCallFixture.session(phase: DeveloperCallFixture.active) { session in
        session.isTurned = hold.turn != nil
        switch partner {
        case .off: session.partnerCameras = .off
        case .front:
          session.partnerCameras = .oneCamera(.on)
          session.partnerPictures.first.aspectRatio = 9.0 / 16
        case .back:
          session.partnerCameras = CallCameraSending(states: CallByLane(first: .off, second: .on), main: .second)
          session.partnerPictures.second.aspectRatio = 9.0 / 16
        case .bothBack, .bothFront: break
        }
        switch own {
        case .off: session.camera = CallCameraChoice(isOn: false)
        case .front: session.camera = CallCameraChoice(isOn: true)
        case .back:
          session.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
          session.localCameras.plan.bothBlock = .unsupported
        case .bothBack: session.camera = CallCameraChoice(isOn: true, mode: .both(main: .back))
        case .bothFront: session.camera = CallCameraChoice(isOn: true, mode: .both(main: .front))
        }
        switch partner {
        case .bothBack: DeveloperCallFixture.partnerSendsBothCameras(main: .second, &session)
        case .bothFront: DeveloperCallFixture.partnerSendsBothCameras(main: .first, &session)
        case .off, .front, .back: session.runDeveloperCameras()
        }
        if own == .front, partner == .front, hold == .upright {
          session.viewfinderFraming = CallCameraFraming(lane: .first, size: CGSize(width: 402, height: 874))
        }
        extra.share(&session)
      }
    }
  }

  /// Rebuilds the call screen for each case it is asked for, so nothing of one case carries into the next.
  struct DeveloperCallSweepHost: View {
    @State private var sweepCase = UserDefaults.standard.string(forKey: "paeonia-scenario-call-case")
      .flatMap(DeveloperCallSweepCase.init(id:)) ?? DeveloperCallSweepCase()

    private static let asked = URL.temporaryDirectory.appending(path: "paeonia-call-sweep-case")
    private static let shown = URL.temporaryDirectory.appending(path: "paeonia-call-sweep-shown")

    var body: some View {
      DeveloperCallScreenHost(
        session: sweepCase.session,
        backCamera: sweepCase.own == .off ? nil : DeveloperCallFixture.backCamera,
        turn: sweepCase.hold.turn, pins: sweepCase.pins,
        partnerTimeZone: sweepCase.hasPlace ? DeveloperCallEngine.partnerTimeZone : nil)
        .id(sweepCase)
        .task {
          while !Task.isCancelled {
            let id = (try? String(contentsOf: Self.asked, encoding: .utf8))?
              .trimmingCharacters(in: .whitespacesAndNewlines)
            if let next = id.flatMap(DeveloperCallSweepCase.init(id:)), next != sweepCase {
              sweepCase = next
            }
            try? await Task.sleep(for: .milliseconds(50))
          }
        }
        .onChange(of: sweepCase, initial: true) { _, shownCase in
          try? Data(shownCase.id.utf8).write(to: Self.shown, options: .atomic)
        }
    }
  }
#endif
