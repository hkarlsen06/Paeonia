#if DEBUG
  import SwiftUI

  /// Robin shares an app drawn sideways while lying on their side, so Robin's screen offers its own turn button
  /// (`CallSharedScreenTurn`).
  nonisolated extension DeveloperScenario {
    static let callScreenShareLying = screen(
      "call-screen-share-lying", "Call · Robin shares an app drawn sideways, lying on their side",
      "Robin's phone lies on its side, so Robin's screen offers a turn button in its corner, and a tap turns the "
        + "screen wide",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerShares(&$0, lying: .left)
    }
    static let callScreenShareLyingBoth = screen(
      "call-screen-share-lying-both", "Call · both lie on their sides while Robin shares",
      "Robin's screen offers its turn button in its corner, and the call's own turn button shows above the buttons",
      phase: DeveloperCallFixture.active, pins: CallScreenPins(turnChoice: CallTurnChoice(turn: .left))
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      DeveloperCallFixture.partnerShares(&$0, lying: .left)
    }
  }

  /// For a recording: Robin starts sharing an app drawn sideways, lying on their side, and stops a few seconds later,
  /// as from the system's pop-up, so their screen leaves the big spot.
  nonisolated extension DeveloperScenario {
    static let callScreenShareStops = DeveloperScenario(
      "call-screen-share-stops", "Call · Robin stops sharing their screen",
      "Robin's screen takes the big spot, and a few seconds later Robin stops and their camera comes back",
      .calls
    ) { _ in
      DeveloperCallScreenHost(
        session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
          DeveloperCallFixture.bothCameras(&$0)
        },
        timeline: [
          DeveloperCallStep(after: .seconds(2)) { DeveloperCallFixture.partnerShares(&$0, lying: .left) },
          DeveloperCallStep(after: .seconds(6)) {
            $0.partnerScreenTurn.heard(CallShareSideways())
            $0.isPartnerSharingScreen = false
            $0.partnerScreenAspectRatio = nil
          },
        ])
    }
  }
#endif
