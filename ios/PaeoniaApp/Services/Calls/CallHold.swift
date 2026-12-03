import CoreMotion
import QuartzCore
@preconcurrency import LiveKitWebRTC
import Synchronization
import UIKit

/// Which way up the person holds the phone, so the partner sees this phone's camera upright and can turn
/// its shared screen. Left is the top of the phone to the left, as in `UIDeviceOrientation`.
nonisolated enum CallHold: UInt8, Sendable {
    case portrait
    case left
    case right
    case upsideDown

    /// The turn a camera frame needs, from WebRTC's own table for the front and back cameras.
    /// WebRTC reads the app's interface orientation, and Paeonia stays upright on an iPhone, so
    /// without this every camera frame says portrait.
    func cameraRotation(_ lens: CallCameraLens) -> LKRTCVideoRotation {
        switch self {
        case .portrait: ._90
        case .upsideDown: ._270
        case .left: lens == .front ? ._180 : ._0
        case .right: lens == .front ? ._0 : ._180
        }
    }

    /// The phone is on its side, which makes its main picture of both cameras wide (`CallCameraCrop.main`).
    /// Upside down counts as upright, as it does for the screen.
    var isSideways: Bool {
        self == .left || self == .right
    }

    /// How far the phone is turned from an upright screen. iPhone apps don't turn upside down.
    var turn: CallTurn {
        switch self {
        case .portrait, .upsideDown: .none
        case .left: .left
        case .right: .right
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
        guard let degrees = degrees(gravityX: x, y: y), distance(degrees, to: last) > 60 else { return last }
        return allCases.min { distance(degrees, to: $0) < distance(degrees, to: $1) } ?? last
    }

    /// The hold within `limit` degrees of gravity, or nil when there is none or the phone is near flat.
    static func from(gravityX x: Double, y: Double, within limit: Double) -> Self? {
        guard let degrees = degrees(gravityX: x, y: y) else { return nil }
        return allCases.first { distance(degrees, to: $0) <= limit }
    }

    private static let allCases: [Self] = [.portrait, .left, .right, .upsideDown]

    /// Nil while the phone lies within 30 degrees of flat.
    private static func degrees(gravityX x: Double, y: Double) -> Double? {
        guard (x * x + y * y).squareRoot() > 0.5 else { return nil }
        return atan2(x, -y) * 180 / .pi
    }

    private static func distance(_ degrees: Double, to hold: Self) -> Double {
        let difference = abs(degrees - hold.degrees).truncatingRemainder(dividingBy: 360)
        return min(difference, 360 - difference)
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

/// Which way the phone is held on its side: as the person looks at it, which turns the call and the front camera,
/// and as gravity hangs it, which turns the back camera, because that one films the world. They differ while the
/// person lies on their side or the phone lies flat.
nonisolated struct CallHeldSideways: Equatable, Sendable {
    var person = false
    var world = false

    /// The way `lens` films is held on its side.
    func of(_ lens: CallCameraLens) -> Bool {
        lens == .front ? person : world
    }
}

/// Follows how the phone is held while a call's media session, the camera, a share or the call screen runs. While
/// the front camera sees the person's face and is sure which way it stands (`CallFaceHold`), the call turns by it
/// without asking, because the face is how the person looks at the screen. Otherwise, on screen
/// it follows iOS's own orientation, so Portrait Orientation Lock keeps the call upright. When
/// gravity holds the phone another way for a second, the call screen offers to turn (`choice`).
/// After a tap the call follows gravity until the phone is back the way iOS has it, and the same
/// button turns it back, which offers the turn again. In the
/// background, where iOS stops reporting its orientation, gravity decides. Core Motion keeps
/// delivering there while the call keeps the app awake.
@Observable
final class CallHoldSensor {
    static let shared = CallHoldSensor()

    enum User {
        /// The call's media session, for as long as it lives, so the partner is told the real hold even
        /// with no camera, share or call screen running, such as in a receive-only call or a minimized one.
        case session
        case camera
        case screen
        case callScreen
    }

    /// How the person looks at the screen, for the call and the front camera. Read on the capture threads.
    nonisolated static var hold: CallHold {
        state.hold
    }

    /// How gravity and iOS hold the phone, for the back camera, which films the world. Read on the capture threads.
    nonisolated static var worldHold: CallHold {
        state.worldHold
    }

    /// The hold that turns `lens`'s frames upright (`CallHold.cameraRotation`).
    nonisolated static func hold(for lens: CallCameraLens) -> CallHold {
        lens == .front ? hold : worldHold
    }

    /// How gravity holds the phone, whatever iOS says, nil before its first reading. For `CallFaceCamera`'s log.
    /// Read on the capture threads.
    nonisolated static var gravityHold: CallHold? {
        state.gravityHold
    }

    /// For the turn a share offers the partner (`CallScreenCapture`), and whether the face set it, so the partner's
    /// screen turns the share without asking. Paeonia itself stays upright on an iPhone, so only another app on
    /// screen can be drawn sideways. Read on the capture threads, in one piece.
    nonisolated static var screenHold: (hold: CallHold, isFaces: Bool) {
        let (hold, isFaces) = state.holdAndFaces
        return state.isInBackground.load(ordering: .relaxed) ? (hold, isFaces) : (.portrait, false)
    }

    /// How far the full call screen turns its videos and symbols from the way the screen is drawn.
    /// An iPad turns its own screen, so only the difference to it counts there.
    private(set) var turn = CallTurn.none
    /// The call screen's turn button, while it shows.
    private(set) var choice: CallTurnChoice?
    /// Whether the phone is held on its side while anything uses the sensor, as the person looks at it and as
    /// gravity hangs it. It follows the holds, which the face, iOS and gravity settle with margins, so a brief
    /// tilt never changes it.
    private(set) var heldSideways = CallHeldSideways()
    /// The call's media session hears each change to `heldSideways`, to tell the partner and to
    /// reshape its cameras.
    @ObservationIgnored var onSidewaysChange: ((CallHeldSideways) -> Void)?
    /// Each change to `screenHold`, which a shared screen that stays still must tell the partner itself.
    @ObservationIgnored var onScreenHoldChange: (() -> Void)?
    @ObservationIgnored private var toldScreenHold = (hold: CallHold.portrait, isFaces: false)

    private nonisolated static let state = State()
    @ObservationIgnored private var users: Set<User> = []
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var gravity = Gravity()
    @ObservationIgnored private var face = CallFaceHold()
    /// iOS's own orientation, which stops changing under Portrait Orientation Lock.
    @ObservationIgnored private var systemHold = CallHold.portrait
    @ObservationIgnored private var isFollowingGravity = false
    @ObservationIgnored private var offered: CallHold?
    @ObservationIgnored private var offerTask: Task<Void, Never>?
    @ObservationIgnored private var faceRestartTask: Task<Void, Never>?

    private init() {
        motion.accelerometerUpdateInterval = 0.1
    }

    func setUsed(_ isUsed: Bool, by user: User) {
        let wasUsed = !users.isEmpty
        if isUsed { users.insert(user) } else { users.remove(user) }
        if users.isEmpty != wasUsed {
            if isUsed { start() } else { stop() }
        }
        update()
    }

    /// Tells `onChange` each change to `heldSideways` and keeps the sensor running until `stopFollowing`.
    func follow(_ onChange: @escaping (CallHeldSideways) -> Void) {
        onSidewaysChange = onChange
        setUsed(true, by: .session)
    }

    func stopFollowing() {
        onSidewaysChange = nil
        onScreenHoldChange = nil
        setUsed(false, by: .session)
    }

    /// One report of the front camera's largest face, its roll in degrees in the sensor's frame (`CallFaceHold`).
    func faceSeen(roll: Double) {
        let before = face.hold
        face.seen(roll: roll, at: CACurrentMediaTime(), gravity: gravity.hold)
        if face.hold != before { faceHoldChanged(from: before) }
    }

    /// The front camera stopped, which loses the face as looking away does: the face's turn stays until gravity holds
    /// the phone another way for a second (`CallFaceHold.tick`). A restart, such as a flip to both cameras, takes
    /// about a second, and dropping the turn meanwhile turned a person lying down to gravity and back. A camera that
    /// stays off can't see the face again, and with no button a person who then sat up stayed turned, so the turn
    /// goes to gravity once the camera has stayed off for `faceRestartWait`. `isOn` says whether it runs again.
    func faceCameraStopped(isOn: @escaping @MainActor () -> Bool = { CallFaceCamera.shared.isLive }) {
        face.lose()
        faceRestartTask?.cancel()
        faceRestartTask = Task { [weak self] in
            try? await Task.sleep(for: Self.faceRestartWait)
            guard !Task.isCancelled, let self, !isOn() else { return }
            let before = face.hold
            face.reset()
            if face.hold != before { faceHoldChanged(from: before) }
        }
    }

    private static let faceRestartWait = Duration.seconds(3)

    private func faceHoldChanged(from before: CallHold?) {
        CallStatsLog.note(
            "face hold \(before.map { "\($0)" } ?? "none") to \(face.hold.map { "\($0)" } ?? "none"), gravity "
                + "\(gravity.hold.map { "\($0)" } ?? "unknown"), iOS \(systemHold)")
        update()
    }

    /// The call follows gravity until the phone is back the way iOS has it, or follows iOS again.
    /// Either way the button stays for a new while, to undo the tap.
    func toggleTurn() {
        guard choice != nil else { return }
        isFollowingGravity.toggle()
        update()
        showChoice(after: .zero)
    }

    private func start() {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        let center = NotificationCenter.default
        observers = [
            UIDevice.orientationDidChangeNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willEnterForegroundNotification,
        ].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { notification in
                let name = notification.name
                MainActor.assumeIsolated { CallHoldSensor.shared.handle(name) }
            }
        }
        Self.state.isInBackground.store(UIApplication.shared.applicationState == .background, ordering: .relaxed)
        readSystemHold()
        gravity = Gravity()
        if motion.isAccelerometerAvailable {
            motion.startAccelerometerUpdates(to: .main) { data, _ in
                guard let acceleration = data?.acceleration else { return }
                MainActor.assumeIsolated { CallHoldSensor.shared.measured(acceleration) }
            }
        }
    }

    private func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
        motion.stopAccelerometerUpdates()
        Self.state.isInBackground.store(false, ordering: .relaxed)
        isFollowingGravity = false
        face.reset()
    }

    private func handle(_ name: Notification.Name) {
        switch name {
        case UIApplication.didEnterBackgroundNotification:
            Self.state.isInBackground.store(true, ordering: .relaxed)
        case UIApplication.willEnterForegroundNotification:
            Self.state.isInBackground.store(false, ordering: .relaxed)
            readSystemHold()
        default:
            readSystemHold()
        }
        update()
    }

    /// Face up, face down and unknown keep the last hold. iOS reports nothing new in the background.
    private func readSystemHold() {
        guard !Self.state.isInBackground.load(ordering: .relaxed),
              let hold = CallHold(UIDevice.current.orientation)
        else { return }
        systemHold = hold
    }

    private func measured(_ acceleration: CMAcceleration) {
        let before = (gravity.hold, gravity.clearHold)
        gravity.add(x: acceleration.x, y: acceleration.y)
        Self.state.setGravityHold(gravity.hold)
        let faceBefore = face.hold
        face.tick(at: CACurrentMediaTime(), gravity: gravity.hold)
        if face.hold != faceBefore {
            return faceHoldChanged(from: faceBefore)
        }
        guard (gravity.hold, gravity.clearHold) != before else { return }
        update()
    }

    private func update() {
        let isInBackground = Self.state.isInBackground.load(ordering: .relaxed)
        // A face's turn answers the question a tap did, so once the face is gone the button asks again.
        if isFollowingGravity, gravity.clearHold == systemHold || users.isEmpty || face.hold != nil {
            isFollowingGravity = false
        }
        // While the face decides there is no turn button, so the back camera follows gravity by itself.
        let followsGravity = isInBackground || isFollowingGravity || face.hold != nil
        let worldHold = followsGravity ? gravity.hold ?? systemHold : systemHold
        let hold = face.hold ?? worldHold
        Self.state.setHold(hold, world: worldHold, isFaces: face.hold != nil)
        let screenHold = Self.screenHold
        if screenHold != toldScreenHold {
            toldScreenHold = screenHold
            onScreenHoldChange?()
        }
        let sideways = users.isEmpty
            ? CallHeldSideways() : CallHeldSideways(person: hold.isSideways, world: worldHold.isSideways)
        if sideways != heldSideways {
            heldSideways = sideways
            onSidewaysChange?(sideways)
        }
        if users.contains(.callScreen) {
            // Upside down keeps the last turn.
            if hold != .upsideDown { turn = Self.turn(for: hold) }
        } else {
            turn = .none
        }
        updateOffer(isInBackground: isInBackground)
    }

    /// Offers the turn once gravity has held the phone clearly on its side, or clearly upright,
    /// another way than iOS for a second, and keeps offering it while the phone stays that way, controls shown
    /// or hidden, or the button would be gone just when the person looks for it.
    private func updateOffer(isInBackground: Bool) {
        // Once offered, the offer stays while gravity's steadier hold agrees, so a tilt doesn't end it.
        let held = offered != nil && gravity.hold == offered ? offered : gravity.clearHold
        var wanted: CallHold?
        // The face settles the turn, so there is nothing to ask.
        if face.hold == nil, users.contains(.callScreen), !isInBackground,
           let held, held != systemHold, held != .upsideDown, systemHold != .upsideDown {
            wanted = held
        }
        guard wanted != offered else { return }
        offered = wanted
        if wanted == nil {
            offerTask?.cancel()
            choice = nil
        } else {
            showChoice(after: .seconds(1))
        }
    }

    private func showChoice(after delay: Duration) {
        offerTask?.cancel()
        if delay > .zero { choice = nil }
        offerTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, let offered else { return }
            choice = CallTurnChoice(turn: Self.turn(for: offered), turnsBack: isFollowingGravity)
        }
    }

    private static func turn(for hold: CallHold) -> CallTurn {
        let device = hold.turn
        let screen: CallTurn = switch interfaceOrientation {
        case .landscapeLeft: .right
        case .landscapeRight: .left
        default: .none
        }
        return CallTurn(rawValue: max(-1, min(1, device.rawValue - screen.rawValue))) ?? .none
    }

    private static var interfaceOrientation: UIInterfaceOrientation {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?
            .effectiveGeometry.interfaceOrientation ?? .portrait
    }

    private nonisolated final class State: Sendable {
        let isInBackground = Atomic(false)
        /// The hold and whether the face set it, stored together so no reader sees one without the other.
        private let storedHold = Atomic(UInt16(CallHold.portrait.rawValue))
        private let storedWorldHold = Atomic(CallHold.portrait.rawValue)
        private let storedGravityHold = Atomic(UInt8.max)

        var hold: CallHold {
            holdAndFaces.hold
        }

        var holdAndFaces: (hold: CallHold, isFaces: Bool) {
            let stored = storedHold.load(ordering: .relaxed)
            return (CallHold(rawValue: UInt8(truncatingIfNeeded: stored)) ?? .portrait, stored >> 8 != 0)
        }

        var worldHold: CallHold {
            CallHold(rawValue: storedWorldHold.load(ordering: .relaxed)) ?? .portrait
        }

        func setHold(_ hold: CallHold, world: CallHold, isFaces: Bool) {
            storedHold.store(UInt16(hold.rawValue) | (isFaces ? 1 << 8 : 0), ordering: .relaxed)
            storedWorldHold.store(world.rawValue, ordering: .relaxed)
        }

        var gravityHold: CallHold? {
            CallHold(rawValue: storedGravityHold.load(ordering: .relaxed))
        }

        func setGravityHold(_ hold: CallHold?) {
            storedGravityHold.store(hold?.rawValue ?? .max, ordering: .relaxed)
        }
    }

    /// The accelerometer smoothed into gravity, in the phone's own axes.
    private struct Gravity {
        private var x = 0.0
        private var y = 0.0
        private var isStarted = false
        /// Nil until the first reading.
        private(set) var hold: CallHold?
        /// The hold while the phone is within 30 degrees of it, nil in between and near flat.
        private(set) var clearHold: CallHold?

        mutating func add(x newX: Double, y newY: Double) {
            // The first reading starts the average, so a phone on its side doesn't pass through
            // portrait first.
            let share = isStarted ? 0.3 : 1
            isStarted = true
            x += (newX - x) * share
            y += (newY - y) * share
            hold = CallHold.from(gravityX: x, y: y, last: hold ?? .portrait)
            clearHold = CallHold.from(gravityX: x, y: y, within: 30)
        }
    }
}
