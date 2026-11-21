import Foundation
import Testing
@testable import PaeoniaApp

struct WidgetLiveSnapshotPacingTests {
    private typealias Pacing = WidgetLiveSnapshotPacing

    /// A 2 MiB drawing in base64, the largest canvas the app sends.
    private static let fullCanvas = 2 * 1_048_576 * 4 / 3 + 256
    private static let smallCanvas = 20_000

    /// Sends an answer whenever the pacing allows one, while the partner asks every tenth of a
    /// second, and returns when each went out.
    private static func answers(of size: Int, for seconds: Double) -> [Double] {
        var pacing = Pacing(interval: 2)
        var sent: [Double] = []
        for step in 0...Int(seconds * 10) {
            let now = Double(step) / 10
            while pacing.wait(bytes: size, now: now) == 0 {
                pacing.record(bytes: size, now: now)
                sent.append(now)
            }
        }
        return sent
    }

    @Test func threeLargestCanvasesGoAtOnceAndThenOneWaitsForItsBytes() {
        let sent = Self.answers(of: Self.fullCanvas, for: 120)
        #expect(sent.prefix(3) == [0, 0, 0])
        let gaps = zip(sent.dropFirst(4), sent.dropFirst(3)).map { $0 - $1 }
        let refill = Double(Self.fullCanvas) / Double(Pacing.bytesPerSecond)
        #expect(!gaps.isEmpty)
        #expect(gaps.allSatisfy { abs($0 - refill) < 0.2 })
        #expect(refill > 20 && refill < 22)
    }

    @Test func aSmallCanvasWaitsOnlyTheInterval() {
        let sent = Self.answers(of: Self.smallCanvas, for: 20)
        #expect(sent.prefix(3) == [0, 0, 0])
        let gaps = zip(sent.dropFirst(3), sent.dropFirst(2)).map { $0 - $1 }
        #expect(gaps.allSatisfy { abs($0 - 2) < 0.05 })
        #expect(sent.count == 3 + 10)
    }

    /// A partner who asks without end for ten minutes, while this phone also draws, never makes
    /// this phone send more than the relay allows, so the relay never closes its socket.
    @Test func answersAndLiveStrokesStayInsideTheRelayBudget() {
        var pacing = Pacing(interval: 2)
        var relay = Double(Pacing.relayByteBurst)
        let strokeBytesPerTenth = 30 * 400 / 10
        var lowest = relay
        for step in 0...6_000 {
            let now = Double(step) / 10
            relay = min(Double(Pacing.relayByteBurst), relay + Double(Pacing.relayBytesPerSecond) / 10)
            relay -= Double(strokeBytesPerTenth)
            while pacing.wait(bytes: Self.fullCanvas, now: now) == 0 {
                pacing.record(bytes: Self.fullCanvas, now: now)
                relay -= Double(Self.fullCanvas)
            }
            lowest = min(lowest, relay)
        }
        #expect(lowest > Double(Self.fullCanvas))
    }

    /// The simulations pass no interval, so they never wait.
    @Test func noIntervalNeverWaits() {
        var pacing = Pacing(interval: 0)
        for _ in 0..<10 {
            #expect(pacing.wait(bytes: Self.fullCanvas, now: 0) == 0)
            pacing.record(bytes: Self.fullCanvas, now: 0)
        }
    }
}
