#if DEBUG
  import SwiftUI

  /// The call screen with the pill that says where Robin is, while a phone sends both cameras. The pill
  /// then sits at the top of Robin's picture, upright and turned.
  nonisolated extension DeveloperScenario {
    static let callDualOwnAway = dualAway(
      "call-dual-own-away", "Call · you send both cameras and Robin is in another app",
      "\"Not in Paeonia\" at the top of Robin's picture, under the top bar", turn: nil, partnerSendsBoth: false)
    static let callDualOwnSidewaysAway = dualAway(
      "call-dual-own-sideways-away", "Call · you send both cameras on the phone's side and Robin is in another app",
      "\"Not in Paeonia\" at the top of Robin's picture as the person sees it", turn: .left, partnerSendsBoth: false)
    static let callDualPartnerAway = dualAway(
      "call-dual-partner-away", "Call · Robin sends both cameras and is in another app",
      "\"Not in Paeonia\" at the top of Robin's two pictures, under the top bar", turn: nil, partnerSendsBoth: true)
    static let callDualPartnerSidewaysAway = dualAway(
      "call-dual-partner-sideways-away", "Call · Robin sends both cameras, the phone is on its side, Robin is away",
      "\"Not in Paeonia\" at the top of Robin's pictures as the person sees them", turn: .left,
      partnerSendsBoth: true)

    private static func dualAway(
      _ id: String, _ title: String, _ detail: String, turn: CallTurn?, partnerSendsBoth: Bool
    ) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .calls) { _ in
        DeveloperCallLocalFlow(
          session: DeveloperCallFixture.session(phase: DeveloperCallFixture.active) {
            DeveloperCallFixture.bothCameras(&$0)
            if partnerSendsBoth {
              DeveloperCallFixture.partnerSendsBothCameras(&$0)
            } else {
              $0.camera = CallCameraChoice(isOn: true, mode: .bothCameras)
            }
            if turn != nil { DeveloperCallFixture.usesSquares(true, &$0) }
          },
          backCamera: partnerSendsBoth ? nil : DeveloperCallFixture.backCamera, partnerAway: true, turn: turn)
      }
    }
  }
#endif
