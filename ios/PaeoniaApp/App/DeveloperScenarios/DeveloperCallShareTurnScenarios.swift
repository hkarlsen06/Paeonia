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
#endif
