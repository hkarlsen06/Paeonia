import CoreGraphics
import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct CallStageShapeTests {
    private static func session(_ ratio: CGFloat?) -> CallSession {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        session.partnerPictures = CallByLane(repeating: CallPicture(aspectRatio: ratio))
        return session
    }

    @Test func aPictureThatChangesShapeFadesOnlyUnderReduceMotion() {
        let old = CallStageCameras(Self.session(3.0 / 4)), new = CallStageCameras(Self.session(1))

        #expect(old.changesShape(to: new, reducesMotion: true))
        #expect(!old.changesShape(to: new, reducesMotion: false))
        #expect(!old.changesShape(to: old, reducesMotion: true))
    }

    @Test func aFirstFrameIsNotAChangeOfShape() {
        let waiting = CallStageCameras(Self.session(nil)), arrived = CallStageCameras(Self.session(1))

        #expect(!waiting.changesShape(to: arrived, reducesMotion: true))
    }

    @Test func theStageKeepsTheOldShapesUntilTheFadeHasRun() {
        let spin = CallStageSpin()
        spin.follow(Self.session(3.0 / 4), reducesMotion: true) { _ in }

        let shown = spin.shown(Self.session(1), reducesMotion: true)

        #expect(shown.partnerPictures.first.aspectRatio == 3.0 / 4)
    }
}
