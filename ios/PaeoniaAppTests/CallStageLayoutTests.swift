import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

/// Where the call screen puts each picture while the partner sends both cameras.
@MainActor
struct CallStageLayoutTests {
    private static let phone = CGRect(x: 0, y: 0, width: 402, height: 874)

    /// Robin sends both cameras, the back camera main on the second lane, and this person sends the front one.
    private static func partnerSendsBoth() -> CallSession {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .second, isCropped: true)
        session.camera = CallCameraChoice(isOn: true, mode: .single(.front))
        session.localCameras.sending = CallCameraSending(states: CallByLane { $0 == .first ? .on : .off }, main: .first)
        return session
    }

    private static func layout(
        _ stage: CallStage, _ session: CallSession, corner: CallPreviewCorner = .initial
    ) -> CallStageLayout {
        CallStageLayout(
            stage: stage, session: session, in: phone,
            margins: EdgeInsets(top: 120, leading: 21, bottom: 220, trailing: 21),
            safeArea: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0), corner: corner, turn: .none,
            sharedScreen: .fitted)
    }

    /// Robin's phone cuts both lanes at once on a swap, and their frames come before the message that says so.
    @Test func thePartnersPairTakesThePlansShapesNotTheFrames() {
        var session = Self.partnerSendsBoth()
        session.stripShape = 1.22
        session.partnerPictures.second.aspectRatio = 1.22
        session.partnerPictures.first.aspectRatio = 3.0 / 4

        #expect(session.layoutAspectRatio(of: .partner(.second), sideways: false) == 3.0 / 4)
        #expect(session.layoutAspectRatio(of: .partner(.first), sideways: false) == 1.22)
    }

    @Test func thePartnersPairShownAsAPreviewKeepsAPreviewsCorners() throws {
        let layout = Self.layout(CallStage(main: .local, previews: [.partner]), Self.partnerSendsBoth())

        for lane in CallCameraLane.allCases {
            let tile = try #require(layout.videos[.partner(lane)])
            #expect(tile.corners == RectangleCornerRadii(uniform: tile.cornerRadius))
        }
    }
}
