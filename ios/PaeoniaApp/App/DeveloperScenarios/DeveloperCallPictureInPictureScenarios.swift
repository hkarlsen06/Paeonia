#if DEBUG
  import SwiftUI

  /// What Picture in Picture draws over Robin's video, which no simulator shows during a call.
  nonisolated extension DeveloperScenario {
    static let callPictureInPicture = DeveloperScenario(
      "call-picture-in-picture", "Call · Picture in Picture over Robin's video",
      "Windows of the smallest and a middle size say where Robin is, then close to a picture of it in the "
        + "corner, also while Robin is out of Paeonia. They open again every 6 seconds, for screenshots of both",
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
          row(Array(Self.partners.prefix(2)), width: 160)
        }
        .id(context.date)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.black)
    }

    private func row(_ partners: [PartnerState], width: CGFloat) -> some View {
      HStack(spacing: PaeoniaSpacing.space8) {
        ForEach(partners.indices, id: \.self) { index in
          window(partners[index])
            .frame(width: width, height: width * 16 / 9)
        }
      }
    }

    private func window(_ partner: PartnerState) -> some View {
      var overlay = CallPictureInPictureOverlay()
      overlay.follow(CallPictureInPicturePresence(partner: partner))
      return LinearGradient(colors: [.gray, .brown], startPoint: .top, endPoint: .bottom)
        .overlay { overlay }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
  }
#endif
