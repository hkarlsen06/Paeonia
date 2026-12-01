import Foundation

/// How a lane's camera is set up. Alone it runs as one camera always has. As one of a pair it
/// takes a back camera that can run beside the front one and a format that leaves room for both.
nonisolated enum CallCaptureSetup: Equatable, Sendable {
    case alone
    case pair
}

/// What one lane's capturer captures.
nonisolated struct CallLensCapture: Equatable, Sendable {
    var lens: CallCameraLens
    var setup: CallCaptureSetup
    var isSmall: Bool

    /// A camera of a pair serves as one alone too, so narrowing two cameras to one restarts
    /// nothing. While iOS has the cameras stopped, a new size waits, because a start would show
    /// the partner the camera as running for a moment. Beside a paused camera it waits too, so the
    /// pause needs no restart.
    func serves(_ wanted: Self, sizeWaits: Bool) -> Bool {
        lens == wanted.lens && (sizeWaits || isSmall == wanted.isSmall) && (setup == wanted.setup || setup == .pair)
    }
}

/// What one lane's capturer does.
nonisolated enum CallLaneCapture: Equatable, Sendable {
    case off
    case running(CallLensCapture)
    /// Its connection is off and its capturer still runs, because stopping or starting a capturer
    /// freezes the other lane's camera for about half a second (spike, 2026-11-30).
    case paused(CallLensCapture)
}

/// What the lanes should capture (`CallCameras.run`).
nonisolated struct CallCapturePlan: Equatable, Sendable {
    var lanes: CallByLane<CallCameraLens?>
    var isSmall: Bool
    /// A camera the plan stops for now pauses (`CallCameraPlan.holdsBoth`).
    var holdsBoth: Bool
    var maxFramesPerSecond: Int
    /// The shape each lane's camera sends in, which needs no new capture (`CallCameraCrop`).
    var crops: CallByLane<CallCameraCrop?>

    static let off = CallCapturePlan(
        lanes: CallByLane(repeating: nil), isSmall: false, holdsBoth: false, maxFramesPerSecond: 30,
        crops: CallByLane(repeating: nil))

    var setup: CallCaptureSetup {
        lanes.first != nil && lanes.second != nil ? .pair : .alone
    }

    var wanted: CallByLane<CallLensCapture?> {
        let setup = setup
        return lanes.map { lens in lens.map { CallLensCapture(lens: $0, setup: setup, isSmall: isSmall) } }
    }
}

nonisolated enum CallCaptureStep: Equatable, Sendable {
    case stop(CallCameraLane)
    case pause(CallCameraLane)
    case start(CallCameraLane, CallLensCapture)
    case resume(CallCameraLane)

    /// Every stop comes before any start, so a lens one lane lets go of is free for the other.
    fileprivate var order: Int {
        switch self {
        case .stop: 0
        case .pause: 1
        case .start: 2
        case .resume: 3
        }
    }
}

/// LiveKit's capturers share one multi-camera session, and the spike on 2026-11-30 found what it
/// takes. A capturer starts only once stopped: a start over a running one threw or kept the old
/// camera. A camera leaving while the other keeps running pauses rather than stops, because a stop
/// freezes the other one. A paused camera stops before the other restarts, so the session never
/// holds a device the new format can't run beside.
nonisolated enum CallCaptureSteps {
    static func steps(
        from current: CallByLane<CallLaneCapture>, to plan: CallCapturePlan, isInterrupted: Bool
    ) -> [CallCaptureStep] {
        let wanted = plan.wanted
        let holdsALane = plan.holdsBoth && plan.setup == .alone
        let keeps = CallByLane { lane in
            if case let .running(capture) = current[lane], let want = wanted[lane] {
                capture.serves(want, sizeWaits: isInterrupted || holdsALane)
            } else {
                false
            }
        }
        let steps = CallCameraLane.allCases.flatMap { lane in
            Self.steps(
                lane, from: current[lane], to: wanted[lane], keeps: keeps[lane],
                holdsPaused: plan.holdsBoth && keeps[lane.other])
        }
        return (0...3).flatMap { order in steps.filter { $0.order == order } }
    }

    private static func steps(
        _ lane: CallCameraLane, from current: CallLaneCapture, to want: CallLensCapture?, keeps: Bool, holdsPaused: Bool
    ) -> [CallCaptureStep] {
        switch (current, want) {
        case (.off, nil): []
        case let (.off, want?): [.start(lane, want)]
        case (.running, nil): [holdsPaused ? .pause(lane) : .stop(lane)]
        case let (.running, want?): keeps ? [] : [.stop(lane), .start(lane, want)]
        case (.paused, nil): holdsPaused ? [] : [.stop(lane)]
        case let (.paused(capture), want?):
            capture.serves(want, sizeWaits: false) ? [.resume(lane)] : [.stop(lane), .start(lane, want)]
        }
    }
}

/// One lane's capturer as the main thread last set it: which start or resume waits for the first
/// frame, and whether the camera's connection sends. LiveKit ends a start on its own queue, often
/// after the lane paused and resumed, so the newest start or resume decides and a start that ends
/// late only says its frames now come from its own camera.
nonisolated struct CallLaneRun: Equatable, Sendable {
    /// Goes up with every start, stop, pause and resume, so a first frame reported late is dropped.
    private(set) var generation = 0
    /// The capturer's start the lane runs on, from its start to its stop.
    private(set) var start: Int?
    /// Frames before the start ends can still come from the camera before it.
    private var hasStartEnded = false
    private var awaitsFrame = false
    /// False while the lane is paused. A start makes its connection on, also after a pause that
    /// came before the start ended.
    private(set) var isEnabled = true

    mutating func started() -> Int {
        generation += 1
        start = generation
        hasStartEnded = false
        awaitsFrame = true
        isEnabled = true
        return generation
    }

    mutating func startEnded(_ start: Int) {
        if start == self.start {
            hasStartEnded = true
        }
    }

    mutating func stopped() {
        generation += 1
        start = nil
        awaitsFrame = false
    }

    mutating func paused() {
        generation += 1
        awaitsFrame = false
        isEnabled = false
    }

    mutating func resumed() {
        generation += 1
        awaitsFrame = true
        isEnabled = true
    }

    /// The generation a frame is the first of, or nil when it is not a first frame.
    mutating func frameArrived() -> Int? {
        guard awaitsFrame, hasStartEnded else { return nil }
        awaitsFrame = false
        return generation
    }
}

nonisolated extension CallCameraLane {
    var other: Self {
        self == .first ? .second : .first
    }
}
