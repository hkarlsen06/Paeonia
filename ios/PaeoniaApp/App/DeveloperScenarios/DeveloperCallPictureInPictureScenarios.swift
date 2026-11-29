#if DEBUG
  import SwiftUI

  /// What Picture in Picture draws over Robin's video, which no simulator shows during a call, and what
  /// the call says when Robin takes a screenshot of your shared screen.
  nonisolated extension DeveloperScenario {
    static let callPartnerTookScreenshot = screen(
      "call-partner-took-screenshot", "Call · Robin took a screenshot of your screen",
      "You share your screen, and a small line above the buttons says Robin took a screenshot",
      phase: DeveloperCallFixture.active
    ) {
      DeveloperCallFixture.bothCameras(&$0)
      $0.screenShare = .on
      $0.photoNotice = .partnerCaptured(.screenshot)
    }
    static let callPictureInPicture = DeveloperScenario(
      "call-picture-in-picture", "Call · Picture in Picture over Robin's video",
      "Windows of the smallest and a middle size say where Robin is, then close to a picture of it in the "
        + "corner, also while Robin is out of Paeonia. They open again every 6 seconds, for screenshots of both. "
        + "The middle windows show the badges for Robin's photo and screenshot",
      .calls
    ) { _ in DeveloperCallPictureInPictureGrid() }
  }

  private struct DeveloperCallPictureInPictureGrid: View {
    private static let partners: [PartnerState] = [
      .away(since: nil), .at(.call), .at(.game(.mindMeld)),
    ]

    var body: some View {
      TimelineView(.periodic(from: .now, by: 6)) { context in
        VStack(spacing: PaeoniaSpacing.space16) {
          row(Self.partners, width: 106)
          row(
            Array(Self.partners.prefix(2)), width: 160,
            captures: [.partnerCaptured(.photo), .partnerCaptured(.screenshot)])
        }
        .id(context.date)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.black)
    }

    private func row(
      _ partners: [PartnerState], width: CGFloat, captures: [CallPhotoNotice] = []
    ) -> some View {
      HStack(spacing: PaeoniaSpacing.space8) {
        ForEach(partners.indices, id: \.self) { index in
          window(partners[index], capture: captures.indices.contains(index) ? captures[index] : nil)
            .frame(width: width, height: width * 16 / 9)
        }
      }
    }

    private func window(_ partner: PartnerState, capture: CallPhotoNotice?) -> some View {
      var overlay = CallPictureInPictureOverlay()
      overlay.follow(CallPictureInPicturePresence(partner: partner))
      overlay.showCapture(capture)
      return LinearGradient(colors: [.gray, .brown], startPoint: .top, endPoint: .bottom)
        .overlay { overlay }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
  }
#endif
