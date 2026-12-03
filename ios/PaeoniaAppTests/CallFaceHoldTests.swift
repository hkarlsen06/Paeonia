import CoreGraphics
import Testing
@testable import PaeoniaApp

struct CallFaceHoldTests {
    /// A face reported at the camera's 30 a second, from `start` on.
    private static func see(
        _ face: inout CallFaceHold, roll: Double, times: Int, from start: Double = 0, gravity: CallHold? = .portrait
    ) {
        for report in 0..<times {
            face.seen(roll: roll, at: start + Double(report) / 30, gravity: gravity)
        }
    }

    @Test func aFaceTurnsTheCallOnlyOnceItHoldsSteadyForTenReports() {
        var face = CallFaceHold()
        Self.see(&face, roll: 180, times: 9)
        #expect(face.hold == nil)
        face.seen(roll: 181, at: 0.3, gravity: .portrait)
        #expect(face.hold == .left)
        #expect(face.isSure)
    }

    @Test func aFaceCountsWithin25DegreesOfAQuarterTurnSoATiltedHeadTurnsNothing() {
        #expect(CallFaceHold.hold(roll: 270) == .portrait)
        #expect(CallFaceHold.hold(roll: 295) == .portrait)
        #expect(CallFaceHold.hold(roll: 183) == .left)
        #expect(CallFaceHold.hold(roll: 358) == .right)
        #expect(CallFaceHold.hold(roll: 2) == .right)
        #expect(CallFaceHold.hold(roll: -10) == .right)
        #expect(CallFaceHold.hold(roll: 90) == .upsideDown)
        // The probe's 30° tilt read 281 to 300°.
        #expect(CallFaceHold.hold(roll: 300) == nil)
        #expect(CallFaceHold.hold(roll: 310) == nil)
        #expect(CallFaceHold.hold(roll: 225) == nil)

        var face = CallFaceHold()
        Self.see(&face, roll: 305, times: 30)
        #expect(face.hold == nil)
    }

    @Test func theLargestFaceIsTheOneThatCounts() {
        let near = (bounds: CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5), roll: 270.0)
        let behind = (bounds: CGRect(x: 0.8, y: 0.1, width: 0.1, height: 0.1), roll: 180.0)
        #expect(CallFaceHold.roll(ofLargest: [behind, near]) == 270)
        #expect(CallFaceHold.roll(ofLargest: [near, behind]) == 270)
        #expect(CallFaceHold.roll(ofLargest: []) == nil)
    }

    @Test func aLostFaceKeepsItsHoldWhileGravityStaysWhereItWas() {
        var face = CallFaceHold()
        // Lying on the left side with the phone along the face: gravity says left, the face upright.
        Self.see(&face, roll: 272, times: 10, gravity: .left)
        #expect(face.hold == .portrait)
        face.tick(at: 1, gravity: .left)
        #expect(!face.isSure)
        face.tick(at: 5, gravity: .left)
        #expect(face.hold == .portrait)
    }

    @Test func gravityTakesOverFromALostFaceOnceItHoldsAnotherWayForASecond() {
        var face = CallFaceHold()
        Self.see(&face, roll: 272, times: 10, gravity: .left)
        face.tick(at: 1, gravity: .portrait)
        face.tick(at: 1.9, gravity: .portrait)
        #expect(face.hold == .portrait)
        face.tick(at: 2, gravity: .portrait)
        #expect(face.hold == nil)
    }

    @Test func gravityThatMovesWhileTheFaceIsSureChangesNothing() {
        var face = CallFaceHold()
        for report in 0..<90 {
            let time = Double(report) / 30
            face.seen(roll: 270, at: time, gravity: .left)
            face.tick(at: time, gravity: .right)
        }
        #expect(face.hold == .portrait)
    }

    @Test func gravityThatComesBackWithinTheSecondKeepsTheFace() {
        var face = CallFaceHold()
        Self.see(&face, roll: 272, times: 10, gravity: .left)
        face.tick(at: 1, gravity: .portrait)
        face.tick(at: 1.5, gravity: .left)
        face.tick(at: 1.6, gravity: .portrait)
        face.tick(at: 2.5, gravity: .portrait)
        #expect(face.hold == .portrait)
    }

    @Test func gravityPassingThroughSeveralWaysKeepsTheFaceUntilOneHoldsASecond() {
        var face = CallFaceHold()
        Self.see(&face, roll: 272, times: 10, gravity: .portrait)
        face.tick(at: 1, gravity: .left)
        face.tick(at: 1.5, gravity: .upsideDown)
        face.tick(at: 2.1, gravity: .right)
        #expect(face.hold == .portrait)
        face.tick(at: 3.1, gravity: .right)
        #expect(face.hold == nil)
    }

    @Test func aFaceHoldsItsTurnThroughDropoutsAndBriefOtherReadings() {
        var face = CallFaceHold()
        Self.see(&face, roll: 270, times: 10)
        // One frame at another quarter turn, then a tilt out of the window.
        face.seen(roll: 180, at: 0.4, gravity: .portrait)
        Self.see(&face, roll: 310, times: 20, from: 0.5)
        Self.see(&face, roll: 180, times: 9, from: 1.2)
        #expect(face.hold == .portrait)
        face.seen(roll: 180, at: 1.5, gravity: .portrait)
        #expect(face.hold == .left)
    }

    @Test func aStoppedFrontCameraKeepsTheTurnUntilGravityHoldsAnotherWayForASecond() {
        var face = CallFaceHold()
        // Lying on the left side with the phone along the face, then the camera restarts for both cameras.
        Self.see(&face, roll: 270, times: 10, gravity: .left)
        face.lose()
        #expect(face.hold == .portrait)
        #expect(!face.isSure)
        face.tick(at: 2, gravity: .left)
        #expect(face.hold == .portrait)
        face.tick(at: 3, gravity: .portrait)
        face.tick(at: 4, gravity: .portrait)
        #expect(face.hold == nil)
    }

    @Test func theSharedScreenTurnsByItselfWhileTheSharersFaceSaysHowItLies() {
        var turn = CallSharedScreenTurn()
        turn.heard(CallShareSideways(turn: .left))
        #expect(!turn.isTurned)
        #expect(turn.choice != nil)

        turn.heard(CallShareSideways(turn: .left, isFaces: true))
        #expect(turn.isTurned)
        #expect(turn.choice == nil)

        turn.heard(CallShareSideways(turn: .none, isFaces: true))
        #expect(!turn.isTurned)
        #expect(turn.choice == nil)
    }
}
