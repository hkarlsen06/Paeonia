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
    var viewfinderFraming: CallCameraFraming?

    /// Which phone's two cameras the stage draws. A change slides a second camera in or out
    /// (`CallTileSlide`).
    struct Pairs: Equatable {
        var own: Bool
        var partner: Bool
    }

    var pairs: Pairs {
        Pairs(own: ownShown.sendsBoth, partner: partner.sendsBoth)
    }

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
        viewfinderFraming = session.viewfinderFraming
    }

    /// Whether a picture changes shape, such as when a phone turns.
    func changesShape(to new: Self) -> Bool {
        viewfinderFraming != new.viewfinderFraming
            || Self.differ(localShapes, new.localShapes) || Self.differ(partnerShapes, new.partnerShapes)
    }

    private static func differ(_ old: CallByLane<CGFloat?>, _ new: CallByLane<CGFloat?>) -> Bool {
        CallCameraLane.allCases.contains { lane in
            guard let before = old[lane], let after = new[lane] else { return false }
            return abs(before - after) > 0.01
        }
    }

    /// Whether `new` opens or closes this person's own second picture, or swaps their main camera.
    func changesOwn(to new: Self) -> Bool {
        Self.differ(ownShown, new.ownShown)
    }

    /// The same for the partner's.
    func changesPartner(to new: Self) -> Bool {
        Self.differ(partner, new.partner)
    }

    private static func differ(_ old: CallCameraSending, _ new: CallCameraSending) -> Bool {
        old.sendsBoth != new.sendsBoth || (old.sendsBoth && old.main != new.main)
    }
}

/// Under Reduce Motion the stage fades out and back in around a change of its cameras, where it otherwise
/// slides them (`CallTileSlide`), and around a picture that changes shape, where it otherwise grows it
/// into the new one (`CallScreen.changeStage`). Until the stage is out of sight it draws what it drew.
@MainActor
@Observable
final class CallStageFade {
    private var drawn: CallStageCameras?
    private var latest: CallStageCameras?
    private var isFading = false

    /// `session` as the stage draws it.
    func shown(_ session: CallSession, reducesMotion: Bool) -> CallSession {
        var shown = session
        if let held = session.ownPairGivingWay { shown.localCameras = held }
        guard reducesMotion, let drawn else { return shown }
        let new = CallStageCameras(session)
        if drawn.changesOwn(to: new) { shown.localCameras = drawn.own }
        if drawn.changesPartner(to: new) { shown.partnerCameras = drawn.partner }
        if drawn.changesShape(to: new) {
            shown.localAspectRatios = drawn.localShapes
            shown.viewfinderFraming = drawn.viewfinderFraming
            for lane in CallCameraLane.allCases {
                shown.partnerPictures[lane].aspectRatio = drawn.partnerShapes[lane]
            }
        }
        return shown
    }

    /// Takes the session's cameras as they are now. `fade` runs a change out of sight. A change that comes
    /// during a fade lands with it.
    func follow(_ session: CallSession, reducesMotion: Bool, fade: (@escaping () -> Void) -> Void) {
        let latest = CallStageCameras(session)
        self.latest = latest
        guard !isFading else { return }
        guard reducesMotion, let drawn,
              drawn.changesOwn(to: latest) || drawn.changesPartner(to: latest) || drawn.changesShape(to: latest)
        else {
            drawn = latest
            return
        }
        isFading = true
        fade { [weak self] in self?.land() }
    }

    /// The fade's completion never comes if the stage goes away meanwhile.
    func stop() {
        land()
    }

    private func land() {
        isFading = false
        drawn = latest
    }
}
