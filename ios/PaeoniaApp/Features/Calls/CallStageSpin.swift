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
    /// The partner's `camera` messages heard so far (`CallSession.partnerCamerasHeard`).
    var partnerHeard: Int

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
        own = session.ownPairGivingWay ?? session.localCameras
        partner = session.partnerCameras
        localShapes = session.localAspectRatios
        partnerShapes = session.partnerPictures.map(\.aspectRatio)
        partnerHeard = session.partnerCamerasHeard
    }

    /// Whether a picture changes shape, such as when a phone turns. Under Reduce Motion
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

    /// The same for the partner's, which turn as FaceTime turns the partner's picture.
    func changesPartner(to new: Self, reducesMotion: Bool) -> Bool {
        Self.differ(partner, new.partner, mainCounts: reducesMotion)
    }

    /// The videos whose pictures open or close on the way to `new`, which turn: this person's, the
    /// partner's, or both while one phone's pair gives way to the other's (`ownShown`).
    func turning(to new: Self) -> Set<CallVideoSource> {
        var turning: Set<CallVideoSource> = []
        if changesOwn(to: new, reducesMotion: false) { turning.insert(.local) }
        if changesPartner(to: new, reducesMotion: false) { turning.insert(.partner) }
        return turning
    }

    private static func differ(_ old: CallCameraSending, _ new: CallCameraSending, mainCounts: Bool) -> Bool {
        old.sendsBoth != new.sendsBoth || (mainCounts && old.sendsBoth && old.main != new.main)
    }
}

/// Turns a video's cameras round when its phone starts or stops sending both, as FaceTime flips the
/// tile: one motion from the person's tap or the partner's `camera` message, with depth. The tile turns
/// away showing the cameras as they were. Edge on, the stage takes the new arrangement, with the turning
/// pictures held where their tile was (`holds`), and then one spring brings the tile round while it moves
/// and grows into its new place and every other picture moves with it, so nothing changes place after it
/// lands. A camera that is still starting lands under a cover until its first frame
/// (`CallStartingCameraCover`). When one phone's pair gives way to the other's, both tiles turn in the same
/// motion. Under Reduce Motion the stage fades out and back in around the change instead
/// (`CallScreen.changeStage`), and for a picture that changes shape.
@MainActor
@Observable
final class CallStageSpin {
    /// How far round the tile is: 0 at rest, 90 when it is edge on, 360 when it has come round.
    private(set) var degrees = 0.0
    /// The videos the running turn turns (`CallStageCameras.turning`).
    private(set) var turning: Set<CallVideoSource> = []
    /// The turning pictures sit where their tile was before the change, laid out in the new arrangement,
    /// from the moment the tile is edge on until the spring that brings it round takes them to their places.
    private(set) var holds = false

    private static let giveWay: TimeInterval = 0.08
    private static let turnAway = Animation.timingCurve(0.5, 0, 0.9, 0.6, duration: 0.15)
    /// About 0.7 s with the turn away, as FaceTime's flip takes.
    private static let comeRound = Animation.spring(duration: 0.55, bounce: 0.14)

    /// The cameras the stage drew last, which a change of arrangement does not reach until it is out of sight.
    private var drawn: CallStageCameras?
    private var latest: CallStageCameras?
    /// The cameras the running turn lands on. A change that comes meanwhile waits for the next turn, so
    /// the stage never skips from what it reached to what is wanted now.
    private var target: CallStageCameras?
    private var isRunning = false
    private var reducesMotion = false
    private var fade: (@escaping () -> Void) -> Void = { $0() }
    private var reached: (Int) -> Void = { _ in }
    /// Tells a change's steps from an older one's.
    private var serial = 0

    /// `session` as the stage draws it.
    func shown(_ session: CallSession, reducesMotion: Bool) -> CallSession {
        var shown = session
        if let held = session.ownPairGivingWay { shown.localCameras = held }
        guard let drawn else { return shown }
        let new = CallStageCameras(session)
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
    /// `reached` hears how many of the partner's messages the stage draws, edge on for a turn, so their
    /// frames held for it can show (`CallEngineActions.partnerCamerasDrawn`). A turn that is running when
    /// Reduce Motion goes on stops at once, and what it had left to change fades in instead.
    func follow(
        _ session: CallSession, reducesMotion: Bool, fade: @escaping (@escaping () -> Void) -> Void,
        reached: @escaping (Int) -> Void
    ) {
        let startsReducing = reducesMotion && !self.reducesMotion
        self.reducesMotion = reducesMotion
        self.fade = fade
        self.reached = reached
        latest = CallStageCameras(session)
        if isRunning, startsReducing { cancel() }
        if !isRunning { next() }
    }

    func stop() {
        serial += 1
        isRunning = false
        degrees = 0
        holds = false
        turning = []
        drawn = latest
        reportDrawn()
    }

    /// Lays the tile flat where it is and drops the turn's steps, which are out of date.
    private func cancel() {
        serial += 1
        isRunning = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            degrees = 0
            holds = false
            turning = []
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
        guard changesArrangement, let drawn, let latest else {
            drawn = latest
            reportDrawn()
            return
        }
        isRunning = true
        target = latest
        turning = drawn.turning(to: latest)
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
        withAnimation(Self.turnAway) { degrees = 90 }
        // On the clock rather than the animation's completion, which comes frames late and left the tile
        // edge on with nothing moving.
        Task { [weak self] in
            try? await Task.sleep(for: PaeoniaMotion.callTurnAwayDuration)
            self?.comeRound(run)
        }
    }

    /// Edge on, the stage takes the new arrangement with the turning pictures held at their tile, and the
    /// other pictures start for their places: a picture that grows over the place this person's tile
    /// leaves runs ahead of it, and one that gives way to the tile as it grows waits a moment, so the stage
    /// shows no gap between them. New pictures start edge on, and a turn that began in the same step as them
    /// would show them face on, so the spring that brings them round waits a frame.
    private func comeRound(_ run: Int) {
        guard run == serial else { return }
        let opens = target?.ownShown.sendsBoth == true
        withAnimation(opens ? Self.comeRound.delay(Self.giveWay) : PaeoniaMotion.callOverlay) {
            drawn = target
            holds = true
        }
        reportDrawn()
        DispatchQueue.main.async { [weak self] in
            guard let self, run == serial else { return }
            withAnimation(Self.comeRound, completionCriteria: .logicallyComplete) {
                degrees = 360
                holds = false
            } completion: { [weak self] in
                self?.settle(run)
            }
        }
    }

    private func reportDrawn() {
        if let drawn { reached(drawn.partnerHeard) }
    }

    private func settle(_ run: Int) {
        guard run == serial, isRunning else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            degrees = 0
            holds = false
            turning = []
            drawn = target
        }
        reportDrawn()
        isRunning = false
        next()
    }
}

/// Turns a picture of a turning video about the vertical axis of the stage as the person sees it, through
/// the middle of the video's tile (`CallStageSpin`), with depth. Seen from behind,
/// a picture is mirrored, so the turn past edge on shows the new picture the right way round, which
/// reads as a coin spinning: the old picture turns away, and the new one comes round.
struct CallTileSpin: ViewModifier, Animatable {
    private static let perspective: CGFloat = 0.5

    var degrees: Double
    /// The middle of the video's tile, as a share of the stage, which moves with the tile.
    var anchor: UnitPoint
    /// A phone on its side turns the picture about the screen's horizontal axis, which is the person's vertical.
    let isSideways: Bool
    /// The picture sits where its tile was, laid out in the new arrangement (`CallStageSpin.holds`).
    let isHeld: Bool

    var animatableData: AnimatablePair<Double, UnitPoint.AnimatableData> {
        get { AnimatablePair(degrees, anchor.animatableData) }
        set {
            degrees = newValue.first
            anchor.animatableData = newValue.second
        }
    }

    var isTurning: Bool { degrees != 0 }

    init(degrees: Double, around center: CGPoint?, in stage: CGSize, isSideways: Bool, isHeld: Bool) {
        self.degrees = degrees
        self.isSideways = isSideways
        self.isHeld = isHeld
        anchor = center.map { UnitPoint(x: $0.x / max(1, stage.width), y: $0.y / max(1, stage.height)) } ?? .center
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
