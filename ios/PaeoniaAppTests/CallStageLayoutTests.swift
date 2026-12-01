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

    /// The own preview floats over the whole screen, not only Robin's strip.
    @Test func theOwnPreviewReachesATopCornerOverThePartnersPair() throws {
        let corner = CallPreviewCorner(vertical: .top, horizontal: .leading)
        let layout = Self.layout(CallStage(main: .partner, previews: [.local]), Self.partnerSendsBoth(), corner: corner)

        let preview = try #require(layout.videos[.local(.first)])
        #expect(preview.center.x < Self.phone.midX && preview.center.y < Self.phone.midY)
    }

    /// This person sends both, and threw the inset to the bottom trailing corner of their main picture.
    @Test func theInsetStaysInTheCornerItWasThrownTo() throws {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = .oneCamera(.on)
        session.camera = CallCameraChoice(isOn: true, mode: .both(main: .back))
        session.localCameras.sending = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        let layout = CallStageLayout(
            stage: CallStage(main: .partner, second: .local, previews: []), session: session, in: Self.phone,
            margins: EdgeInsets(top: 120, leading: 21, bottom: 220, trailing: 21),
            safeArea: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0), corner: .initial, turn: .none,
            sharedScreen: .fitted, insetCorner: CallPreviewCorner(vertical: .bottom, horizontal: .trailing))

        let main = try #require(layout.videos[.local(.second)]), inset = try #require(layout.videos[.local(.first)])
        #expect(inset.center.x > main.center.x && inset.center.y > main.center.y)
    }

    /// On a phone on its side, this person's tile is half the screen, and the inset thrown to the corner in the
    /// screen's middle stays there as the controls hide.
    @Test(arguments: [HorizontalEdge.leading, .trailing])
    func aTurnedInsetKeepsItsCornerAsTheControlsHide(edge: HorizontalEdge) throws {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = .oneCamera(.on)
        session.camera = CallCameraChoice(isOn: true, mode: .both(main: .back))
        session.localCameras.sending = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        let thrown = CallPreviewCorner(vertical: .top, horizontal: edge)
        let sides = try [nil, CallKept(capture: true, slider: true)].map { kept in
            let layout = CallStageLayout(
                stage: CallStage(main: .partner, second: .local, previews: []), session: session, in: Self.phone,
                margins: EdgeInsets(top: 21, leading: 100, bottom: 21, trailing: 120),
                safeArea: EdgeInsets(top: 0, leading: 62, bottom: 0, trailing: 34), corner: .initial, turn: .left,
                sharedScreen: .fitted, insetCorner: thrown, kept: kept)
            let main = try #require(layout.videos[.local(.second)]), inset = try #require(layout.videos[.local(.first)])
            return (inset.center.x < main.center.x, inset.center.y < main.center.y)
        }
        #expect(sides[0] == sides[1])
    }

    /// A preview of this person's two cameras shows the main one alone, as FaceTime's own preview does.
    @Test func aPreviewOfBothCamerasShowsTheMainCameraAlone() {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = .oneCamera(.on)
        session.camera = CallCameraChoice(isOn: true, mode: .both(main: .back))
        session.localCameras.sending = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        #expect(session.arrangement(of: .local).isInset)
        let layout = Self.layout(CallStage(main: .partner, previews: [.local]), session)

        #expect(layout.videos[.local(.second)] != nil)
        #expect(layout.videos[.local(.first)] == nil)
    }

    @Test func thePartnersPairShownAsAPreviewKeepsAPreviewsCorners() throws {
        let layout = Self.layout(CallStage(main: .local, previews: [.partner]), Self.partnerSendsBoth())

        for lane in CallCameraLane.allCases {
            let tile = try #require(layout.videos[.partner(lane)])
            #expect(tile.corners == RectangleCornerRadii(uniform: tile.cornerRadius))
        }
    }
}

/// A pull down the call screen shrinks the call only when it is deliberate.
struct CallMinimizeSwipeTests {
    @Test func aLongPullStraightDownShrinksTheCall() {
        #expect(CallMinimizeSwipe.minimizes(translation: CGSize(width: 10, height: 200), predicted: .zero))
    }

    @Test func aShortFlickDoesNot() {
        #expect(!CallMinimizeSwipe.minimizes(
            translation: CGSize(width: 0, height: 60), predicted: CGSize(width: 0, height: 400)))
    }

    @Test func aDragAcrossThePictureDoesNot() {
        #expect(!CallMinimizeSwipe.minimizes(
            translation: CGSize(width: 150, height: 200), predicted: CGSize(width: 300, height: 500)))
    }
}
