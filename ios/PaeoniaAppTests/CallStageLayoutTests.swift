import CoreGraphics
import Foundation
@preconcurrency import LiveKitWebRTC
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
        session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        session.camera = CallCameraChoice(isOn: true, mode: .single(.front))
        session.localCameras.sending = CallCameraSending(states: CallByLane { $0 == .first ? .on : .off }, main: .first)
        return session
    }

    private static func layout(
        _ stage: CallStage, _ session: CallSession, corner: CallPreviewCorner = .initial
    ) -> CallStageLayout {
        CallStageLayout(
            stage: stage, session: session, in: phone, chrome: .shown(on: phone.size), corner: corner, turn: .none,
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
            chrome: .shown(on: Self.phone.size), corner: .initial, turn: .none,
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
        let sides = try [false, true].map { fallen in
            let chrome = CallOverlayChrome(.init(
                display: Self.phone.size, safeArea: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0),
                turn: .left, turnedBar: true, fallen: fallen, title: CGSize(width: 120, height: 44),
                topButtons: CGSize(width: 96, height: 44), callButtons: 82,
                cameraRow: .init(torch: true, zoom: true), photo: true, keepsCameraGroup: true))
            let layout = CallStageLayout(
                stage: CallStage(main: .partner, second: .local, previews: []), session: session, in: Self.phone,
                chrome: chrome, corner: .initial, turn: .left, sharedScreen: .fitted, insetCorner: thrown)
            let main = try #require(layout.videos[.local(.second)]), inset = try #require(layout.videos[.local(.first)])
            return (inset.center.x < main.center.x, inset.center.y < main.center.y)
        }
        #expect(sides[0] == sides[1])
    }

    /// Hidden on a phone turned left, the rotate-screen button takes the place beside the photo button, so the
    /// front-camera button keeps a button's gap from it instead of landing on it.
    @Test func theFrontCameraButtonKeepsClearOfTheHiddenRotateButton() throws {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = .oneCamera(.on)
        session.camera = CallCameraChoice(isOn: true, mode: .both(main: .front))
        session.localCameras.sending = CallCameraSending(states: CallByLane(repeating: .on), main: .first)
        let chrome = CallOverlayChrome(.init(
            display: Self.phone.size, safeArea: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0),
            turn: .left, turnedBar: true, fallen: true, title: CGSize(width: 120, height: 44),
            topButtons: CGSize(width: 96, height: 44), callButtons: 82, cameraRow: .init(torch: true, zoom: true),
            photo: true, keepsCameraGroup: true, turnButton: true))
        let layout = CallStageLayout(
            stage: CallStage(main: .partner, second: .local, previews: []), session: session, in: Self.phone,
            chrome: chrome, corner: .initial, turn: .left, sharedScreen: .fitted)

        let button = try #require(layout.frontCameraButton)
        let drawn = CGRect(
            x: button.center.x - button.size / 2, y: button.center.y - button.size / 2, width: button.size,
            height: button.size)
        let turnButton = chrome.turn.onScreen(try #require(chrome.rect(.turnButton)), in: Self.phone.size)
        #expect(CallOverlayChrome.distance(drawn, turnButton) >= CallOverlayChrome.buttonGap - 0.01,
                "front camera \(drawn), rotate \(turnButton)")
    }

    /// Frames as the person sees them on a turned phone.
    private struct SeenPair {
        let main: CGRect
        let inset: CGRect
        let pill: CGRect
    }

    /// This person sends both, back camera main, beside Robin's one camera, on a phone turned left with the
    /// controls hidden, the camera group and the pill on the bottom edge.
    private static func turnedHiddenPair(insetCorner: CallPreviewCorner) throws -> SeenPair {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = .oneCamera(.on)
        session.camera = CallCameraChoice(isOn: true, mode: .both(main: .back))
        session.localCameras.sending = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        let stage = CallStage(main: .partner, second: .local, previews: [])
        let turn = CallTurn.left
        let seen = turn.asSeen(phone.size)
        let chrome = CallOverlayChrome(.init(
            display: phone.size, safeArea: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0), turn: turn,
            turnedBar: true, fallen: true, callButtons: 82,
            cameraRow: .init(torch: true, zoom: true), photo: true, keepsCameraGroup: true,
            pill: CGSize(width: 120, height: 28),
            seam: CallStageLayout.seam(stage, session: session, seen: seen, held: turn)))
        let layout = CallStageLayout(
            stage: stage, session: session, in: phone, chrome: chrome, corner: .initial, turn: turn,
            sharedScreen: .fitted, insetCorner: insetCorner)
        func asSeen(_ tile: CallStageLayout.VideoTile) -> CGRect {
            let center = turn.asSeen(CGPoint(x: tile.center.x - phone.midX, y: tile.center.y - phone.midY))
            let middle = CGPoint(x: center.x + seen.width / 2, y: center.y + seen.height / 2)
            return CGRect(
                x: middle.x - tile.size.width / 2, y: middle.y - tile.size.height / 2,
                width: tile.size.width, height: tile.size.height)
        }
        let main = try #require(layout.videos[.local(.second)]), inset = try #require(layout.videos[.local(.first)])
        let pill = try #require(chrome.rect(.pill))
        return SeenPair(main: asSeen(main), inset: asSeen(inset), pill: pill)
    }

    /// The group and the pill center on the gap between the two pictures, so the inset thrown to the bottom
    /// corner away from them sits in that corner, and only the one over the pill rises above it.
    @Test func aTurnedInsetRisesOnlyOverThePill() throws {
        let away = try Self.turnedHiddenPair(insetCorner: CallPreviewCorner(vertical: .bottom, horizontal: .leading))
        let over = try Self.turnedHiddenPair(insetCorner: CallPreviewCorner(vertical: .bottom, horizontal: .trailing))

        #expect(abs(away.main.maxY - away.inset.maxY - CallSides.inset) < 0.5)
        #expect(abs(over.inset.maxY - (over.pill.minY - CallOverlayChrome.clearance)) < 0.5)
    }

    /// Turned, Robin's two cameras side by side leave a gap between them for the pill, as two videos do.
    @Test func turnedTheGapBetweenRobinsTwoCamerasIsTheSeam() throws {
        let session = Self.partnerSendsBoth()
        let stage = CallStage(main: .partner, previews: [.local])
        let turn = CallTurn.left
        let seen = turn.asSeen(Self.phone.size)
        let seam = try #require(CallStageLayout.seam(stage, session: session, seen: seen, held: turn))
        let layout = CallStageLayout(
            stage: stage, session: session, in: Self.phone, chrome: .shown(on: Self.phone.size), corner: .initial,
            turn: turn, sharedScreen: .fitted)
        let spans = try [CallStageVideo.partner(.first), .partner(.second)].map { video in
            let tile = try #require(layout.videos[video])
            let x = turn.asSeen(CGPoint(x: tile.center.x - Self.phone.midX, y: tile.center.y - Self.phone.midY)).x
                + seen.width / 2
            return (x - tile.size.width / 2)...(x + tile.size.width / 2)
        }.sorted { $0.lowerBound < $1.lowerBound }

        #expect(abs(seam - (spans[0].upperBound + spans[1].lowerBound) / 2) < 0.5)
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

/// Every view of a camera lane shows the same crop of its whole frames on both phones: this person's own
/// pictures on their screen, and the same lanes on the partner's, which is another size.
@MainActor
struct CallSharedCropTests {
    private static let alexScreen = CGSize(width: 402, height: 874)
    private static let robinScreen = CGSize(width: 440, height: 956)
    /// A camera's whole frame on an upright phone, as the views get it.
    private static let frame = CGSize(width: 1_080, height: 1_920)

    private static func conditions(partnerSendsBoth: Bool, partnerStrip: CGFloat) -> CallCameraConditions {
        CallCameraConditions(
            canRunBoth: true, isSharingScreen: false, isSleepModeOn: false, heat: .normal, shownByPartner: .large,
            shownHere: .large, partnerSendsBoth: partnerSendsBoth, partnerStrip: partnerStrip)
    }

    /// Alex sends both cameras, the back one main on the second lane, and Robin sends their front camera. Each
    /// screen's strip is what its own layout gives it, which it tells the other phone.
    private static func phones() -> (alex: CallSession, robin: CallSession) {
        let alexStrip = CallTileArrangement.stripShape(onScreen: alexScreen, mainRatio: 3.0 / 4, anyShape: false)
        let robinStrip = CallTileArrangement.stripShape(onScreen: robinScreen, mainRatio: 3.0 / 4, anyShape: false)
        let alexChoice = CallCameraChoice(isOn: true, mode: .bothCameras)
        let alexLenses = CallByLane<CallCameraLens?>(first: .front, second: .back)
        var alex = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        alex.camera = alexChoice
        alex.stripShape = alexStrip
        alex.localCameras = CallLocalCameras(
            plan: CallCameraPolicy.plan(alexChoice, conditions(partnerSendsBoth: false, partnerStrip: robinStrip)),
            sending: CallCameraSending(states: CallByLane(repeating: .on), main: .second),
            lenses: alexLenses, planned: alexLenses)
        alex.localAspectRatios = CallByLane(repeating: frame.width / frame.height)
        alex.partnerCameras = .oneCamera(.on)
        alex.partnerPictures.first.aspectRatio = frame.width / frame.height

        let robinChoice = CallCameraChoice(isOn: true)
        let robinLenses = CallByLane<CallCameraLens?>(first: .front, second: nil)
        var robin = CallSession(id: UUID(), direction: .incoming, phase: .active(since: .now))
        robin.camera = robinChoice
        robin.stripShape = robinStrip
        robin.localCameras = CallLocalCameras(
            plan: CallCameraPolicy.plan(robinChoice, conditions(partnerSendsBoth: true, partnerStrip: alexStrip)),
            sending: .oneCamera(.on), lenses: robinLenses, planned: robinLenses)
        robin.localAspectRatios.first = frame.width / frame.height
        robin.hearPartnerCameras(alex.localCameras.staged)
        robin.partnerPictures = CallByLane(repeating: CallPicture(aspectRatio: frame.width / frame.height))
        return (alex, robin)
    }

    private static func layout(_ session: CallSession, on screen: CGSize) -> CallStageLayout {
        CallStageLayout(
            stage: CallStageOrder().stage(for: session), session: session, in: CGRect(origin: .zero, size: screen),
            chrome: .shown(on: screen), corner: .initial, turn: .none, sharedScreen: .fitted)
    }

    /// The part of the whole frame a view of `video` fills its tile with, from (0, 0) at its top left to (1, 1),
    /// mapped as a tap to focus maps it (`CallVideoFeed.framePoint`).
    private static func shown(_ video: CallStageVideo, in layout: CallStageLayout) throws -> CGRect {
        let size = try #require(layout.videos[video]).size
        let corners = try [CGPoint.zero, CGPoint(x: size.width, y: size.height)].map { point in
            try #require(CallVideoFeed.framePoint(
                at: point, in: size, upright: frame, rotation: ._0, isMirrored: false))
        }
        return CGRect(x: corners[0].x, y: corners[0].y, width: corners[1].x - corners[0].x,
                      height: corners[1].y - corners[0].y)
    }

    private static func isSame(_ one: CGRect, _ other: CGRect) -> Bool {
        [one.minX - other.minX, one.minY - other.minY, one.maxX - other.maxX, one.maxY - other.maxY]
            .allSatisfy { abs($0) < 0.01 }
    }

    @Test func eachLaneShowsTheSameCropOnBothPhones() throws {
        let (alex, robin) = Self.phones()
        let alexLayout = Self.layout(alex, on: Self.alexScreen)
        let robinLayout = Self.layout(robin, on: Self.robinScreen)

        for lane in CallCameraLane.allCases {
            let own = try Self.shown(.local(lane), in: alexLayout)
            let seen = try Self.shown(.partner(lane), in: robinLayout)
            #expect(Self.isSame(own, seen), "Alex's \(lane) lane: \(own) on Alex's phone, \(seen) on Robin's")
            #expect(own.height < 1, "a lane of a pair shows a crop of its whole frame")
        }
        let robinOwn = try Self.shown(.local(.first), in: robinLayout)
        let robinSeen = try Self.shown(.partner(.first), in: alexLayout)
        #expect(Self.isSame(robinOwn, robinSeen), "Robin's lone camera: \(robinOwn) on Robin's, \(robinSeen) on Alex's")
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

private extension CallOverlayChrome {
    /// The call screen's overlay on an upright phone with its controls shown.
    static func shown(on screen: CGSize) -> CallOverlayChrome {
        CallOverlayChrome(.init(
            display: screen, safeArea: EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0),
            title: CGSize(width: 120, height: 44), topButtons: CGSize(width: 96, height: 44),
            callButtons: 82, cameraRow: .init()))
    }
}
