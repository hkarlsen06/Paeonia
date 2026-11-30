import SwiftUI

/// The cameras the stage draws, this person's own and the partner's.
nonisolated struct CallStageCameras: Equatable, Sendable {
    /// This person's own cameras as their stage draws them (`CallLocalCameras.staged`), with the plan
    /// whose shapes they take.
    var own: CallLocalCameras
    var partner: CallCameraSending
    /// Each camera picture's shape as its latest frame has it, nil before its first.
    var localShapes: CallByLane<CGFloat?>
    var partnerShapes: CallByLane<CGFloat?>

    /// This person's cameras as the stage draws them. Only one phone sends both (`CallTurns`), so for the
    /// moment before this phone has given way to a partner who sends both, the stage draws the main camera
    /// alone, and never two phones' pairs at once.
    var ownShown: CallCameraSending {
        Self.shown(own.staged, beside: partner)
    }

    static func shown(_ own: CallCameraSending, beside partner: CallCameraSending) -> CallCameraSending {
        var cameras = own
        if partner.sendsBoth, cameras.sendsBoth {
            cameras.states[cameras.main.other] = .off
        }
        return cameras
    }

    init(_ session: CallSession) {
        own = session.localCameras
        partner = session.partnerCameras
        localShapes = session.localAspectRatios
        partnerShapes = session.partnerPictures.map(\.aspectRatio)
    }

    /// Whether a picture changes shape, such as to a square while a phone turns. Under Reduce Motion
    /// the stage fades through it, where otherwise the pictures grow into the new shape.
    func changesShape(to new: Self, reducesMotion: Bool) -> Bool {
        reducesMotion && (Self.differ(localShapes, new.localShapes) || Self.differ(partnerShapes, new.partnerShapes))
    }

    private static func differ(_ old: CallByLane<CGFloat?>, _ new: CallByLane<CGFloat?>) -> Bool {
        CallCameraLane.allCases.contains { lane in
            guard let before = old[lane], let after = new[lane] else { return false }
            return abs(before - after) > 0.01
        }
    }

    /// Whether `new` opens or closes this person's own second picture, which the spin covers. Under Reduce
    /// Motion a swap of the main camera counts too, because its pictures would otherwise change place
    /// with no fade.
    func changesOwn(to new: Self, reducesMotion: Bool) -> Bool {
        Self.differ(ownShown, new.ownShown, mainCounts: reducesMotion)
    }

    /// The same for the partner's, which opens and closes with a motion of its own unless Reduce Motion is on.
    func changesPartner(to new: Self, reducesMotion: Bool) -> Bool {
        reducesMotion && Self.differ(partner, new.partner, mainCounts: true)
    }

    private static func differ(_ old: CallCameraSending, _ new: CallCameraSending, mainCounts: Bool) -> Bool {
        old.sendsBoth != new.sendsBoth || (mainCounts && old.sendsBoth && old.main != new.main)
    }
}

/// Turns this person's own cameras round when both start or stop, as FaceTime flips its tile. The
/// stage keeps drawing the cameras as they were while the tile turns away, and draws the new
/// arrangement as it comes round, so the tile lands on a live picture and the change happens out of sight.
/// Under Reduce Motion the stage fades out and back in around the change instead (`CallScreen.changeStage`),
/// for the partner's second picture too, which otherwise opens from a line (`CallTileArrangement.cells`),
/// and for a picture that changes shape.
@MainActor
@Observable
final class CallStageSpin {
    /// How far round the tile is: 0 at rest, 90 when it is edge on, 360 when it has come round.
    private(set) var degrees = 0.0
    /// The partner's picture fills the stage behind this person's cameras while they turn away or
    /// come round, so their place never shows the stage's background before the picture has grown
    /// over it or the cameras have come back to it.
    private(set) var mainFillsStage = false

    private static let turnAway = Animation.timingCurve(0.4, 0, 1, 1, duration: 0.18)
    private static let comeRound = Animation.spring(duration: 0.45, bounce: 0.2)
    /// How long into the turn cameras that come round have their face to the person.
    private static let faceOn = Duration.milliseconds(80)

    /// The cameras the stage drew last, which a change of arrangement does not reach until it is out of sight.
    private var drawn: CallStageCameras?
    private var latest: CallStageCameras?
    /// The cameras the running turn lands on. A change that comes meanwhile waits for the next turn, so
    /// the stage never skips from what it reached to what is wanted now.
    private var target: CallStageCameras?
    private var isRunning = false
    private var reducesMotion = false
    private var fade: (@escaping () -> Void) -> Void = { $0() }
    /// Tells a change's steps from an older one's.
    private var serial = 0

    /// `session` as the stage draws it.
    func shown(_ session: CallSession, reducesMotion: Bool) -> CallSession {
        guard let drawn else { return session }
        let new = CallStageCameras(session)
        var shown = session
        if drawn.changesOwn(to: new, reducesMotion: reducesMotion) { shown.localCameras = drawn.own }
        if drawn.changesPartner(to: new, reducesMotion: reducesMotion) { shown.partnerCameras = drawn.partner }
        if drawn.changesShape(to: new, reducesMotion: reducesMotion) {
            shown.localAspectRatios = drawn.localShapes
            for lane in CallCameraLane.allCases {
                shown.partnerPictures[lane].aspectRatio = drawn.partnerShapes[lane]
            }
        }
        return shown
    }

    /// Takes the session's cameras as they are now. `fade` runs a change out of sight under Reduce Motion.
    /// A turn that is running when Reduce Motion goes on stops at once, and what it had left to change
    /// fades in instead.
    func follow(
        _ session: CallSession, reducesMotion: Bool, fade: @escaping (@escaping () -> Void) -> Void
    ) {
        let startsReducing = reducesMotion && !self.reducesMotion
        self.reducesMotion = reducesMotion
        self.fade = fade
        latest = CallStageCameras(session)
        if isRunning, startsReducing { cancel() }
        if !isRunning { next() }
    }

    func stop() {
        serial += 1
        isRunning = false
        degrees = 0
        mainFillsStage = false
        drawn = latest
    }

    /// Lays the tile flat where it is and drops the turn's steps, which are out of date.
    private func cancel() {
        serial += 1
        isRunning = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            degrees = 0
            mainFillsStage = false
        }
    }

    private var changesArrangement: Bool {
        guard let drawn, let latest else { return false }
        return drawn.changesOwn(to: latest, reducesMotion: reducesMotion)
            || drawn.changesPartner(to: latest, reducesMotion: reducesMotion)
            || drawn.changesShape(to: latest, reducesMotion: reducesMotion)
    }

    /// Draws the latest cameras now, unless that opens or closes a picture, which has its own motion.
    private func next() {
        guard changesArrangement else {
            drawn = latest
            return
        }
        isRunning = true
        target = latest
        serial += 1
        let run = serial
        guard !reducesMotion else {
            fade { [weak self] in self?.settle(run) }
            // The fade's completion never comes if the stage goes away meanwhile.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                self?.settle(run)
            }
            return
        }
        // Cameras that turn away leave their place bare unless the partner's picture grows over it meanwhile.
        if !opensOwn { withAnimation(PaeoniaMotion.callOverlay) { mainFillsStage = true } }
        withAnimation(Self.turnAway, completionCriteria: .logicallyComplete) {
            degrees = 90
        } completion: { [weak self] in
            self?.comeRound(run)
        }
    }

    /// The running turn opens this person's cameras into two pictures, rather than closing them to one.
    private var opensOwn: Bool {
        target?.ownShown.sendsBoth == true
    }

    /// New pictures start edge on, where the tile is, and a turn that began in the same step as them
    /// would show them face on, so it waits a frame. Cameras that open have the partner's picture behind
    /// them until they are face on, and then the picture shrinks into its own place.
    private func comeRound(_ run: Int) {
        guard run == serial else { return }
        let opens = opensOwn
        withAnimation(PaeoniaMotion.callOverlay) {
            drawn = target
            mainFillsStage = opens
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(20))
            guard let self, run == serial else { return }
            withAnimation(Self.comeRound, completionCriteria: .logicallyComplete) {
                degrees = 360
            } completion: { [weak self] in
                self?.settle(run)
            }
            guard opens else { return }
            try? await Task.sleep(for: Self.faceOn)
            guard run == serial else { return }
            withAnimation(PaeoniaMotion.callOverlay) { mainFillsStage = false }
        }
    }

    private func settle(_ run: Int) {
        guard run == serial, isRunning else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            degrees = 0
            drawn = target
        }
        isRunning = false
        next()
    }
}

/// Turns a picture of this person's own cameras about the vertical axis of the stage as the person
/// sees it, through the middle of their cameras' tile (`CallStageSpin`), with depth. Seen from behind,
/// a picture is mirrored, so the turn past edge on shows the new picture the right way round, which
/// reads as a coin spinning: the old picture turns away, and the new one comes round.
struct CallTileSpin: ViewModifier, Animatable {
    private static let perspective: CGFloat = 0.5

    var degrees: Double
    /// The middle of the cameras' tile, as a share of the stage.
    let anchor: UnitPoint
    /// A phone on its side turns the picture about the screen's horizontal axis, which is the person's vertical.
    let isSideways: Bool

    var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }

    var isTurning: Bool { degrees != 0 }

    init(degrees: Double, tile: CallStageLayout.Tile?, in stage: CGSize, isSideways: Bool) {
        self.degrees = degrees
        self.isSideways = isSideways
        anchor = tile.map { UnitPoint(x: $0.center.x / max(1, stage.width), y: $0.center.y / max(1, stage.height)) }
            ?? .center
    }

    /// `degrees` brought into the half turn either side of facing the person, where a picture is not mirrored.
    private var facing: Double {
        (degrees + 90).truncatingRemainder(dividingBy: 180) - 90
    }

    func body(content: Content) -> some View {
        content.rotation3DEffect(
            .degrees(facing), axis: isSideways ? (x: 1, y: 0, z: 0) : (x: 0, y: 1, z: 0), anchor: anchor,
            perspective: Self.perspective)
    }
}
