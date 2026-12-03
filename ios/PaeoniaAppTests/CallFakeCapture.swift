import AVFoundation
import Foundation
@testable import PaeoniaApp

/// A phone's capture session in virtual time, with the timings two iPhones logged on 2026-12-01
/// (CallStats): one serial queue carries out every start and stop, a start takes 0.3 to 3.2 s, and a
/// camera's first frame comes 0.01 to 2.3 s after its start. The 4.6 s first frames in that log came
/// while iOS had stopped the cameras, which `interrupt` plays.
@MainActor
final class CallFakeCapture: CallCaptureHardware {
    struct Phone {
        var canRunBoth = true
        var hasPairFormat = true
        /// Lenses that start in a pair and never send a frame, and alone work.
        var silentInPair: Set<CallCameraLens> = []
        /// Lenses that start alone and never send a frame.
        var silentAlone: Set<CallCameraLens> = []
        /// The share of starts the capture session fails.
        var startFailures = 0.0
        /// The first this many starts of a pair's back camera fail.
        var failingBackPairStarts = 0
        /// The first this many small starts fail, such as a restart for a camera the partner shows small.
        var failingSmallStarts = 0
        var start = 0.3...3.2
        var stop = 0.1...0.6
        var firstFrame = 0.01...2.3
        /// How long a notification of iOS stopping or restarting the cameras takes to reach the main thread.
        var notice = 0.0...0.05
    }

    /// One start of a lane, from the ask to its stop.
    struct Run {
        let lane: CallCameraLane
        let start: Int
        let capture: CallLensCapture
        let askedAt: Duration
        var endedAt: Duration?
        var failed = false
        /// When the camera first sent frames the app could take.
        var sentAt: Duration?
        var stoppedAt: Duration?
    }

    private struct Lane {
        var run = CallLaneRun()
        var firstFrame: (@MainActor @Sendable (Int) -> Void)?
        /// The start the session runs, from its end to its stop.
        var sessionStart: Int?
        var sends: Duration?
        var isConnected = true
        var deliveredGeneration: Int?
        var frameRate: Int?
    }

    private struct Event {
        let at: Duration
        let order: Int
        let work: () -> Void
    }

    let phone: Phone
    var canRunBoth: Bool { phone.canRunBoth }
    let frontTakesAnyShape = false
    var onInterruption: ((Bool) -> Void)?
    /// Runs after every event, so a test can check what holds at each moment.
    var afterEvent: (() -> Void)?

    private(set) var now = Duration.zero
    private(set) var runs: [Run] = []
    private(set) var isInterrupted = false
    private(set) var interruptions: [Range<Duration>] = []
    private var interruptedSince: Duration?
    private var lanes = CallByLane(repeating: Lane())
    private var events: [Event] = []
    private var cancelled: Set<Int> = []
    private var order = 0
    private var sessionFreeAt = Duration.zero
    private var backPairStarts = 0
    private var smallStarts = 0
    private var random: CallSeededRandom

    init(phone: Phone, seed: UInt64) {
        self.phone = phone
        random = CallSeededRandom(seed: seed)
    }

    // MARK: Time

    @discardableResult
    private func schedule(at time: Duration, _ work: @escaping () -> Void) -> Int {
        order += 1
        events.append(Event(at: max(time, now), order: order, work: work))
        return order
    }

    private func seconds(_ range: ClosedRange<Double>) -> Duration {
        .milliseconds(Int((Double.random(in: range, using: &random) * 1_000).rounded()))
    }

    /// Carries out every event up to `time`.
    func advance(to time: Duration) {
        while let next = events.min(by: { ($0.at, $0.order) < ($1.at, $1.order) }), next.at <= time {
            events.removeAll { $0.order == next.order }
            guard !cancelled.contains(next.order) else { continue }
            now = next.at
            next.work()
            afterEvent?()
        }
        now = max(now, time)
    }

    func advance(by duration: Duration) {
        advance(to: now + duration)
    }

    func after(_ delay: Duration, _ work: @escaping () -> Void) -> CallCaptureTimer {
        let id = schedule(at: now + delay, work)
        return CallCaptureTimer { [weak self] in self?.cancelled.insert(id) }
    }

    /// Queues `work` on the capture session, behind everything queued before it.
    private func onSession(taking duration: Duration, _ work: @escaping () -> Void) {
        sessionFreeAt = max(now, sessionFreeAt) + duration
        schedule(at: sessionFreeAt, work)
    }

    // MARK: Interruptions

    /// iOS stops every camera for `duration`, as when the app leaves the screen without Picture in Picture.
    func interrupt(for duration: Duration) {
        beginInterruption()
        schedule(at: now + duration) { [weak self] in self?.endInterruption() }
    }

    func beginInterruption() {
        guard !isInterrupted else { return }
        isInterrupted = true
        interruptedSince = now
        schedule(at: now + seconds(phone.notice)) { [weak self] in self?.onInterruption?(true) }
    }

    func endInterruption() {
        guard isInterrupted, let since = interruptedSince else { return }
        isInterrupted = false
        interruptions.append(since..<now)
        interruptedSince = nil
        schedule(at: now + seconds(phone.notice)) { [weak self] in self?.onInterruption?(false) }
        for lane in CallCameraLane.allCases {
            schedule(at: now + seconds(0.1...0.5)) { [weak self] in self?.send(lane) }
        }
    }

    /// How long iOS let the cameras run between `start` and `end`.
    func runningTime(from start: Duration, to end: Duration) -> Duration {
        var stopped = Duration.zero
        for range in interruptions + (interruptedSince.map { [$0..<now] } ?? []) {
            let overlap = min(range.upperBound, end) - max(range.lowerBound, start)
            if overlap > .zero { stopped += overlap }
        }
        return end - start - stopped
    }

    // MARK: Capture

    func start(
        _ lane: CallCameraLane, _ capture: CallLensCapture, fps: Int,
        firstFrame: @escaping @MainActor @Sendable (Int) -> Void,
        ended: @escaping @MainActor @Sendable (_ start: Int, _ failed: Bool) -> Void
    ) -> (start: Int, device: AVCaptureDevice?)? {
        guard capture.setup == .alone || (phone.canRunBoth && phone.hasPairFormat) else { return nil }
        let start = lanes[lane].run.started()
        lanes[lane].firstFrame = firstFrame
        lanes[lane].deliveredGeneration = nil
        runs.append(Run(lane: lane, start: start, capture: capture, askedAt: now))
        var fails = Double.random(in: 0..<1, using: &random) < phone.startFailures
        if capture.setup == .pair, capture.lens == .back {
            backPairStarts += 1
            fails = fails || backPairStarts <= phone.failingBackPairStarts
        }
        if capture.isSmall {
            smallStarts += 1
            fails = fails || smallStarts <= phone.failingSmallStarts
        }
        let isSilent = (capture.setup == .pair ? phone.silentInPair : phone.silentAlone).contains(capture.lens)
        let sendsAfter = seconds(phone.firstFrame)
        onSession(taking: seconds(phone.start)) { [weak self] in
            guard let self else { return }
            lanes[lane].run.startEnded(start)
            update(lane, start) {
                $0.endedAt = now
                $0.failed = fails
            }
            if !fails {
                lanes[lane].sessionStart = start
                lanes[lane].frameRate = fps
                lanes[lane].isConnected = lanes[lane].run.isEnabled
                lanes[lane].sends = isSilent ? nil : now + sendsAfter
                if !isSilent {
                    schedule(at: now + sendsAfter) { [weak self] in self?.send(lane) }
                }
            }
            schedule(at: now) { ended(start, fails) }
        }
        return (start, nil)
    }

    func stop(_ lane: CallCameraLane) {
        guard let start = lanes[lane].run.start else { return }
        lanes[lane].run.stopped()
        update(lane, start) { $0.stoppedAt = now }
        onSession(taking: seconds(phone.stop)) { [weak self] in
            guard let self, lanes[lane].sessionStart == start else { return }
            lanes[lane].sessionStart = nil
            lanes[lane].sends = nil
            lanes[lane].frameRate = nil
        }
    }

    func pause(_ lane: CallCameraLane) {
        lanes[lane].run.paused()
        updateConnection(lane)
    }

    func resume(_ lane: CallCameraLane) {
        lanes[lane].run.resumed()
        updateConnection(lane)
    }

    /// As `CallCameraFrames.updateConnection`, on the session's queue and with the run as it is then.
    private func updateConnection(_ lane: CallCameraLane) {
        onSession(taking: .zero) { [weak self] in
            guard let self else { return }
            lanes[lane].isConnected = lanes[lane].run.isEnabled
            schedule(at: now + .milliseconds(33)) { [weak self] in self?.send(lane) }
        }
    }

    func run(of lane: CallCameraLane) -> CallLaneRun? {
        lanes[lane].run
    }

    /// Locking the camera waits up to 150 ms on the session (CallStats, 2026-12-01).
    func setFrameRate(_ rate: Int, of lane: CallCameraLane) {
        onSession(taking: seconds(0...0.15)) { [weak self] in
            guard let self, lanes[lane].sessionStart != nil else { return }
            lanes[lane].frameRate = rate
        }
    }

    /// A frame of the lane's camera, if it sends now.
    private func send(_ lane: CallCameraLane) {
        guard let start = lanes[lane].sessionStart, start == lanes[lane].run.start,
              let sends = lanes[lane].sends, now >= sends, lanes[lane].isConnected, !isInterrupted
        else { return }
        update(lane, start) { run in
            if run.sentAt == nil { run.sentAt = now }
        }
        guard let generation = lanes[lane].run.frameArrived() else { return }
        lanes[lane].deliveredGeneration = generation
        lanes[lane].firstFrame?(generation)
    }

    private func update(_ lane: CallCameraLane, _ start: Int, _ change: (inout Run) -> Void) {
        guard let index = runs.lastIndex(where: { $0.lane == lane && $0.start == start }) else { return }
        change(&runs[index])
    }

    // MARK: What a test reads

    /// The lane's current start, while it runs.
    func current(_ lane: CallCameraLane) -> Run? {
        guard let start = lanes[lane].run.start else { return nil }
        return runs.last { $0.lane == lane && $0.start == start }
    }

    /// The lane's camera delivered the first frame of its newest start or resume.
    func hasDelivered(_ lane: CallCameraLane) -> Bool {
        lanes[lane].run.start != nil && lanes[lane].deliveredGeneration == lanes[lane].run.generation
    }

    /// Both lanes run a pair start whose camera sent frames.
    var pairSends: Bool {
        CallCameraLane.allCases.allSatisfy { lane in
            guard let run = current(lane) else { return false }
            return run.capture.setup == .pair && run.sentAt != nil
        }
    }

    /// The frame rate the lane's camera runs at, while it runs.
    func frameRate(of lane: CallCameraLane) -> Int? {
        lanes[lane].frameRate
    }

    /// Starts so far.
    var startCount: CallByLane<Int> {
        CallByLane { lane in runs.count { $0.lane == lane } }
    }
}

/// SplitMix64, so a failing seed plays the same again.
struct CallSeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
