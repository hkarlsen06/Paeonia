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
        + "middle, also while Robin is out of Paeonia. They open again every 6 seconds, for screenshots of both. "
        + "Robin waiting in Mind Meld for your turn stays open. The middle windows show the badges for Robin's "
        + "photo and screenshot. The windows are as round as an iPhone's",
      .calls
    ) { _ in DeveloperCallPictureInPictureGrid() }
  }

  private struct DeveloperCallPictureInPictureGrid: View {
    private struct Window {
      var partner: PartnerState
      var yourTurn = false
      var capture: CallPhotoNotice?
    }

    private static let small: [Window] = [
      Window(partner: .away(since: nil)), Window(partner: .at(.call)), Window(partner: .at(.game(.mindMeld))),
    ]
    private static let middle: [Window] = [
      Window(partner: .away(since: nil), capture: .partnerCaptured(.photo)),
      Window(partner: .at(.call), capture: .partnerCaptured(.screenshot)),
    ]
    private static let turns: [Window] = [
      Window(partner: .at(.game(.mindMeld)), yourTurn: true), Window(partner: .at(.game(.ludo)), yourTurn: true),
    ]

    var body: some View {
      TimelineView(.periodic(from: .now, by: 6)) { context in
        VStack(spacing: PaeoniaSpacing.space16) {
          row(Self.small, width: 106)
          row(Self.middle, width: 160)
          row(Self.turns, width: 106)
        }
        .id(context.date)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color.black)
    }

    private func row(_ windows: [Window], width: CGFloat) -> some View {
      HStack(spacing: PaeoniaSpacing.space8) {
        ForEach(windows.indices, id: \.self) { index in
          window(windows[index])
            .frame(width: width, height: width * 16 / 9)
        }
      }
    }

    private func window(_ window: Window) -> some View {
      var overlay = CallPictureInPictureOverlay()
      overlay.follow(CallPictureInPicturePresence(
        partner: window.partner, yourTurnGames: window.yourTurn ? Set(GameKind.allCases) : []))
      overlay.showCapture(window.capture)
      // As round as the smallest window on an iPhone.
      return LinearGradient(colors: [.gray, .brown], startPoint: .top, endPoint: .bottom)
        .overlay { overlay }
        .clipShape(RoundedRectangle(cornerRadius: 28))
    }
  }
#endif
