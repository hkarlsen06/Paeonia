import CoreMotion
@preconcurrency import LiveKitWebRTC
import Synchronization
import UIKit

/// Which way up the person holds the phone, so the partner sees this phone's camera and shared
/// screen upright. Left is the top of the phone to the left, as in `UIDeviceOrientation`.
nonisolated enum CallHold: UInt8, Sendable {
    case portrait
    case left
    case right
    case upsideDown

    /// The turn a camera frame needs, from WebRTC's own table for the front and back cameras.
    /// WebRTC reads the app's interface orientation, and Paeonia stays upright on an iPhone, so
    /// without this every camera frame says portrait.
    func cameraRotation(front: Bool) -> LKRTCVideoRotation {
        switch self {
        case .portrait: ._90
        case .upsideDown: ._270
        case .left: front ? ._180 : ._0
        case .right: front ? ._0 : ._180
        }
    }

    /// The turn a picture of the whole screen needs. The picture keeps the phone's upright shape,
    /// and the app on screen turns inside it. iPhone apps don't turn upside down.
    var screenRotation: LKRTCVideoRotation {
        switch self {
        case .portrait, .upsideDown: ._0
        case .left: ._270
        case .right: ._90
        }
    }

    init?(_ orientation: UIDeviceOrientation) {
        switch orientation {
        case .portrait: self = .portrait
        case .landscapeLeft: self = .left
        case .landscapeRight: self = .right
        case .portraitUpsideDown: self = .upsideDown
        default: return nil
        }
    }

    /// The hold that gravity shows, with `x` and `y` in the phone's own axes. A phone near flat keeps
    /// `last`, and so does one less than 15 degrees past the halfway point to another hold, so
    /// the hold doesn't flicker there.
    static func from(gravityX x: Double, y: Double, last: Self) -> Self {
        guard (x * x + y * y).squareRoot() > 0.5 else { return last }
        let degrees = atan2(x, -y) * 180 / .pi
        func distance(to hold: Self) -> Double {
            let difference = abs(degrees - hold.degrees).truncatingRemainder(dividingBy: 360)
            return min(difference, 360 - difference)
        }
        guard distance(to: last) > 60 else { return last }
        return [Self.portrait, .left, .right, .upsideDown].min { distance(to: $0) < distance(to: $1) } ?? last
    }

    /// Where gravity points in this hold, in degrees from the phone's bottom toward its right side.
    private var degrees: Double {
        switch self {
        case .portrait: 0
        case .right: 90
        case .upsideDown: 180
        case .left: -90
        }
    }
}

/// Follows how the phone is held while the camera or a share runs. On screen it follows iOS's own
/// orientation, so Portrait Orientation Lock keeps the phone upright, as on the call screen
/// (`CallDeviceTurn`). iOS stops reporting that in the background, where the accelerometer takes
/// over. Core Motion keeps delivering there while the call keeps the app awake.
final class CallHoldSensor {
    static let shared = CallHoldSensor()

    enum User {
        case camera
        case screen
    }

    /// For the camera. Read on the capture threads.
    nonisolated static var hold: CallHold {
        state.hold
    }

    /// For a picture of the whole screen. Paeonia itself stays upright on an iPhone, so only
    /// another app on screen turns. Read on the capture threads.
    nonisolated static var screenHold: CallHold {
        state.isInBackground.load(ordering: .relaxed) ? state.hold : .portrait
    }

    private nonisolated static let state = State()
    private var users: Set<User> = []
    private var observers: [any NSObjectProtocol] = []
    private let motion = CMMotionManager()
    private let motionQueue = OperationQueue()

    private init() {
        motion.accelerometerUpdateInterval = 0.1
        motionQueue.maxConcurrentOperationCount = 1
    }

    func setUsed(_ isUsed: Bool, by user: User) {
        let wasUsed = !users.isEmpty
        if isUsed { users.insert(user) } else { users.remove(user) }
        guard users.isEmpty == wasUsed else { return }
        if isUsed { start() } else { stop() }
    }

    private func start() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { CallHoldSensor.shared.followDevice() }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { CallHoldSensor.shared.followGravity() }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { CallHoldSensor.shared.leaveGravity() }
            },
        ]
        if UIApplication.shared.applicationState == .background {
            followGravity()
        } else {
            followDevice()
        }
    }

    private func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        motion.stopAccelerometerUpdates()
        Self.state.isInBackground.store(false, ordering: .relaxed)
    }

    /// Face up, face down and unknown keep the last hold.
    private func followDevice() {
        guard !Self.state.isInBackground.load(ordering: .relaxed),
              let hold = CallHold(UIDevice.current.orientation)
        else { return }
        Self.state.setHold(hold)
    }

    private func followGravity() {
        Self.state.isInBackground.store(true, ordering: .relaxed)
        guard motion.isAccelerometerAvailable, !motion.isAccelerometerActive else { return }
        motion.startAccelerometerUpdates(to: motionQueue, withHandler: Self.state.gravityHandler())
    }

    private func leaveGravity() {
        motion.stopAccelerometerUpdates()
        Self.state.isInBackground.store(false, ordering: .relaxed)
        followDevice()
    }

    private nonisolated final class State: Sendable {
        let isInBackground = Atomic(false)
        private let storedHold = Atomic(CallHold.portrait.rawValue)

        var hold: CallHold {
            CallHold(rawValue: storedHold.load(ordering: .relaxed)) ?? .portrait
        }

        func setHold(_ hold: CallHold) {
            storedHold.store(hold.rawValue, ordering: .relaxed)
        }

        /// Smooths the accelerometer into gravity, on the sensor's serial queue.
        func gravityHandler() -> CMAccelerometerHandler {
            let gravity = Gravity()
            return { [self] data, _ in
                // A reading queued before the app came back must not undo iOS's hold.
                guard let acceleration = data?.acceleration, isInBackground.load(ordering: .relaxed) else { return }
                // The first reading starts the average, so a phone on its side doesn't pass
                // through portrait first.
                let share = gravity.isStarted ? 0.3 : 1
                gravity.isStarted = true
                gravity.x += (acceleration.x - gravity.x) * share
                gravity.y += (acceleration.y - gravity.y) * share
                setHold(CallHold.from(gravityX: gravity.x, y: gravity.y, last: hold))
            }
        }
    }

    /// Touched only on the sensor's serial queue.
    private nonisolated final class Gravity: @unchecked Sendable {
        var isStarted = false
        var x = 0.0
        var y = 0.0
    }
}
