#if DEBUG
  import SwiftUI

  /// The quiet screen. The wide button works in all of them, and Robin's phone is not real.
  nonisolated extension DeveloperScenario {
    static let callsQuiet: [DeveloperScenario] = [
      callQuiet, callQuietYouTalk, callQuietPartnerTalks, callQuietBothTalk, callQuietControls, callQuietReconnecting,
      callQuietNoSound, callQuietOffer, callQuietEnded, callQuietEvening,
    ]

    static let callQuiet = quiet(
      "call-quiet", "Quiet screen", "The call in lower light with both muted, and one wide microphone button")
    static let callQuietYouTalk = quiet(
      "call-quiet-you-talk", "Quiet screen · Robin can hear you",
      "The wide button is lit, and a touch turns the microphone off"
    ) { $0.isMuted = false }
    static let callQuietPartnerTalks = quiet(
      "call-quiet-robin-talks", "Quiet screen · Robin talks", "Robin's picture is in full light, with the ring"
    ) { $0.isPartnerMuted = false }
    static let callQuietBothTalk = quiet(
      "call-quiet-both-talk", "Quiet screen · both talk", "Robin's picture and the wide button are lit"
    ) { ($0.isMuted, $0.isPartnerMuted) = (false, false) }
    static let callQuietControls = quiet(
      "call-quiet-controls", "Quiet screen · the buttons",
      "The five buttons a touch anywhere else brings back for a few seconds, held still",
      pins: CallScreenPins(quietControlsShown: true))
    static let callQuietReconnecting = quiet(
      "call-quiet-reconnecting", "Quiet screen · Robin's phone is out of reach",
      "The microphone is on and nobody hears it, so the wide button is not lit",
      phase: .reconnecting(since: DeveloperCallFixture.startedAt)
    ) { $0.isMuted = false }
    static let callQuietNoSound = quiet(
      "call-quiet-no-sound", "Quiet screen · another call has the sound",
      "The microphone is on and nobody hears it, so the wide button is not lit"
    ) { ($0.isMuted, $0.hasAudio) = (false, false) }
    static let callQuietOffer = screen(
      "call-quiet-offer", "Quiet screen · the offer on a quiet call",
      "Both have been muted for two minutes. ✕ takes it away for the rest of the call",
      phase: DeveloperCallFixture.active
    ) {
      ($0.isMuted, $0.isPartnerMuted, $0.audioRoute) = (true, true, .speaker)
      $0.quiet.offer()
    }

    static let callQuietEnded = quiet(
      "call-quiet-ended", "Quiet screen · the call ended",
      "Robin hung up, and the screen stays dim, so it lights no dark room", phase: .ended(.hungUp))

    /// For a recording: the offer, the screen dims, you speak, Robin answers, and you mute again.
    static let callQuietEvening = DeveloperScenario(
      "call-quiet-evening", "Quiet screen · an evening in a quarter of a minute",
      "The screen dims, you speak, Robin answers, and you mute again", .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          ($0.isMuted, $0.isPartnerMuted, $0.audioRoute) = (true, true, .speaker)
          $0.quiet.offer()
        },
        timeline: [
          DeveloperCallStep(after: .seconds(2.5)) { _ = $0.quiet.set(true) },
          DeveloperCallStep(after: .seconds(5.5)) { $0.isMuted = false },
          DeveloperCallStep(after: .seconds(7.5)) { $0.isPartnerMuted = false },
          DeveloperCallStep(after: .seconds(10)) { $0.isPartnerMuted = true },
          DeveloperCallStep(after: .seconds(12.5)) { $0.isMuted = true },
        ])
    }

    private static func quiet(
      _ id: String, _ title: String, _ detail: String, phase: CallPhase = DeveloperCallFixture.active,
      pins: CallScreenPins = CallScreenPins(), configure: @escaping @Sendable (inout CallSession) -> Void = { _ in }
    ) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .calls) { _ in
        DeveloperCallScreenHost(
          session: DeveloperCallFixture.session(phase: phase) {
            ($0.isMuted, $0.isPartnerMuted, $0.audioRoute) = (true, true, .speaker)
            _ = $0.quiet.set(true)
            configure(&$0)
          },
          pins: pins)
      }
    }
  }

  extension DeveloperCallEngine {
    func setQuietScreen(_ isOn: Bool) { center?.developerQuiet(isOn) }
    func dismissQuietOffer() { center?.session?.quiet.dismissOffer() }
  }

  extension DeveloperAnsweringCallEngine {
    func setQuietScreen(_ isOn: Bool) { center?.developerQuiet(isOn) }
    func dismissQuietOffer() { center?.session?.quiet.dismissOffer() }
  }

  extension CallCenter {
    /// The quiet screen for the developer engines.
    func developerQuiet(_ isOn: Bool) {
      guard var session, !isOn || session.mayGoQuiet, session.quiet.set(isOn) else { return }
      self.session = session
    }
  }
#endif
