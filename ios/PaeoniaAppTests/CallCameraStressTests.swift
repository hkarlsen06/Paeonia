import Foundation
import Testing
@testable import PaeoniaApp

/// The call's cameras under a real phone's start timings (`CallFakeCapture`), with every sequence
/// played over many seeds. A failure names the seed and replays with it.
@MainActor
struct CallCameraStressTests {
    private static let seeds: [UInt64] = Array(1...150)

    /// Plays `sequence` once for each seed and fails with every seed's violations.
    private static func sweep(
        _ phone: CallFakeCapture.Phone = .init(), seeds: [UInt64] = seeds,
        _ sequence: (CallCameraRig, inout CallSeededRandom) -> Void
    ) {
        var failures: [String] = []
        for seed in seeds {
            let rig = CallCameraRig(phone: phone, seed: seed)
            var random = CallSeededRandom(seed: seed &* 7_919)
            sequence(rig, &random)
            failures += rig.violations.map { "seed \(seed) at \($0)" }
        }
        #expect(failures.isEmpty, "\(failures.count) violations:\n\(failures.prefix(12).joined(separator: "\n"))")
    }

    private static func pause(_ range: ClosedRange<Double>, _ random: inout CallSeededRandom) -> Double {
        Double.random(in: range, using: &random)
    }

    // MARK: Sequences

    @Test func cameraOffAndOnWhileHoldingBoth() {
        Self.sweep { rig, random in
            rig.turnOn()
            rig.wait(10)
            rig.expectBothSend()
            rig.turnOff()
            rig.wait(Self.pause(0.1...1.5, &random))
            rig.turnBackOn()
            rig.wait(20)
            rig.expectBothSend()
        }
    }

    @Test(arguments: [0.2...1.0, 1.0...5.0])
    func leavingTheAppAndComingBack(within away: ClosedRange<Double>) {
        Self.sweep { rig, random in
            rig.turnOn()
            rig.wait(10)
            rig.leave(pictureInPicture: false)
            rig.wait(Self.pause(away, &random))
            rig.comeBack()
            rig.wait(20)
            rig.expectBothSend()
        }
    }

    @Test(arguments: [0.2...1.0, 1.0...5.0])
    func leavingTheAppWithOneCameraAndComingBack(within away: ClosedRange<Double>) {
        Self.sweep { rig, random in
            rig.turnOn(.single(.front))
            rig.wait(10)
            rig.leave(pictureInPicture: false)
            rig.wait(Self.pause(away, &random))
            rig.comeBack()
            rig.wait(20)
            rig.expectMainAlone(.front)
        }
    }

    @Test func pictureInPictureInAndOut() {
        Self.sweep { rig, random in
            rig.turnOn()
            rig.wait(10)
            rig.leave(pictureInPicture: true)
            rig.wait(Self.pause(0.5...8, &random))
            rig.comeBack()
            rig.wait(20)
            rig.expectBothSend()
        }
    }

    @Test func fourFlipsWithinTwoSeconds() {
        Self.sweep { rig, random in
            rig.turnOn()
            rig.wait(Self.pause(0...10, &random))
            for _ in 0..<4 {
                rig.flip()
                rig.wait(Self.pause(0.1...0.5, &random))
            }
            rig.wait(20)
            rig.expectBothSend()
        }
    }

    @Test func aShareStartsAndStops() {
        Self.sweep { rig, random in
            rig.turnOn()
            rig.wait(Self.pause(0...10, &random))
            rig.share(true)
            rig.wait(Self.pause(0.5...6, &random))
            rig.share(false)
            rig.wait(20)
            rig.expectBothSend()
        }
    }

    /// Critical heat leaves only the main camera chosen, so cooling turns no camera on and toggling the front
    /// camera back on brings both. Warm (`serious`) keeps both cameras running.
    @Test func thePhoneWarmsAndCools() {
        Self.sweep { rig, random in
            rig.turnOn()
            rig.wait(Self.pause(0...10, &random))
            rig.heat(.warm)
            rig.wait(10)
            rig.expectBothSend()
            rig.heat(.hot)
            rig.wait(10)
            rig.expectMainAlone(.back)
            rig.heat(.normal)
            rig.wait(20)
            rig.expectMainAlone(.back)
            rig.toggleFrontCamera()
            rig.wait(20)
            rig.expectBothSend()
        }
    }

    /// A start iOS carries out while it has the cameras stopped waits for them to run before its
    /// deadline counts.
    @Test func iOSStopsTheCamerasBeforeThePairsFirstFrame() {
        Self.sweep { rig, random in
            rig.turnOn()
            rig.wait(Self.pause(0...2, &random))
            rig.leave(pictureInPicture: false)
            rig.wait(Self.pause(0.5...9, &random))
            rig.comeBack()
            rig.wait(20)
            rig.expectBothSend()
        }
    }

    /// The back camera runs alone and never in the pair, so after its one retry the main camera
    /// waits alone for the person.
    @Test func aPairWhoseBackCameraNeverStarts() {
        Self.sweep(CallFakeCapture.Phone(silentInPair: [.back])) { rig, _ in
            rig.turnOn()
            rig.wait(60)
            rig.expectMainAlone(.back)
        }
    }

    /// A share pauses the second camera before its first frame; once the share ends, a second camera
    /// that never sends still fails the pair in time.
    @Test func aSharePausesTheSecondCameraBeforeItsFirstFrame() {
        Self.sweep(CallFakeCapture.Phone(silentInPair: [.front])) { rig, random in
            rig.turnOn()
            rig.wait(Self.pause(0...0.3, &random))
            rig.share(true)
            rig.wait(Self.pause(5...8, &random))
            rig.share(false)
            rig.wait(60)
            rig.expectMainAlone(.back)
        }
    }

    @Test func aPhoneWithNoPairFormatIsUnsupported() {
        Self.sweep(CallFakeCapture.Phone(hasPairFormat: false), seeds: [1, 2, 3]) { rig, _ in
            rig.turnOn()
            rig.wait(10)
            rig.expectMainAlone(.back)
            #expect(rig.plan.bothBlock == .unsupported)
        }
    }

    @Test func aLoneCameraWhoseStartFailsTurnsOff() {
        Self.sweep(CallFakeCapture.Phone(startFailures: 1), seeds: [1, 2, 3]) { rig, _ in
            rig.turnOn(.single(.front))
            rig.wait(10)
            rig.expectCameraOff()
        }
    }

    /// The size follows how big a screen shows the camera, which the person never asked for, so a restart at a new
    /// size that fails keeps the camera on at its old size, and the next size change tries again.
    @Test func aLoneCameraWhoseRestartAtANewSizeFailsKeepsItsOldSize() {
        Self.sweep(CallFakeCapture.Phone(failingSmallStarts: 1), seeds: [1, 2, 3]) { rig, _ in
            rig.turnOn(.single(.front))
            rig.wait(10)
            rig.partnerShows(.small)
            rig.leave(pictureInPicture: true)
            rig.wait(20)
            rig.expectMainAlone(.front)
            #expect(rig.capture.runs.last?.capture.isSmall == false)
            rig.comeBack()
            rig.wait(10)
            rig.leave(pictureInPicture: true)
            rig.wait(20)
            rig.expectMainAlone(.front)
            #expect(rig.capture.runs.last?.capture.isSmall == true)
        }
    }

    @Test func aLoneCameraThatNeverSendsTurnsOff() {
        Self.sweep(CallFakeCapture.Phone(silentAlone: [.front])) { rig, _ in
            rig.turnOn(.single(.front))
            rig.wait(10)
            rig.expectCameraOff()
        }
    }

    @Test func startsThatFailNowAndThen() {
        Self.sweep(CallFakeCapture.Phone(startFailures: 0.2)) { rig, random in
            rig.turnOn()
            rig.wait(Self.pause(0...6, &random))
            for _ in 0..<4 {
                rig.flip()
                rig.wait(Self.pause(0.1...3, &random))
            }
            rig.wait(30)
        }
    }

    // MARK: Cases from real calls

    /// Tonight's call: the back camera's start queued behind the front camera's restart, so it had
    /// not started 4 s after the ask (CallStats, 2026-12-01).
    @Test func aPairStartQueuedBehindARestartKeepsBothCameras() {
        let phone = CallFakeCapture.Phone(start: 2...2, stop: 0.3...0.3, firstFrame: 0.2...0.2)
        Self.sweep(phone, seeds: [1]) { rig, _ in
            rig.turnOn(.single(.front))
            rig.wait(5)
            rig.flip()
            rig.wait(20)
            rig.expectBothSend()
        }
    }

    /// A pair's retry belongs to its newest failure: one from an earlier failure must not cut the
    /// wait of a later one short.
    @Test func aRetryWaitsForTheNewestFailure() {
        let phone = CallFakeCapture.Phone(
            failingBackPairStarts: 2, start: 0.5...0.5, stop: 0.1...0.1, firstFrame: 0.2...0.2)
        Self.sweep(phone, seeds: [1]) { rig, _ in
            rig.turnOn()
            rig.wait(1.5)
            rig.flip()
            rig.wait(0.5)
            rig.flip()
            rig.wait(20)
            rig.expectBothSend()
        }
    }
}
