import Foundation

/// Which cameras run while the camera is on. The main camera is the person's big picture and the
/// one the partner's stage shows first.
nonisolated enum CallCameraMode: Equatable, Sendable {
    case single(CallCameraLens)
    case both(main: CallCameraLens)

    /// Both cameras start with the back one as main, as in FaceTime.
    static let bothCameras = Self.both(main: .back)

    var main: CallCameraLens {
        switch self {
        case let .single(lens), let .both(lens): lens
        }
    }

    /// Main first.
    var lenses: [CallCameraLens] {
        switch self {
        case let .single(lens): [lens]
        case let .both(main): [main, main.other]
        }
    }

    var isBoth: Bool {
        if case .both = self { true } else { false }
    }
}

/// What the person asked for. The mode stays while the camera is off. Both cameras run with the back one as
/// main, as in FaceTime. The person can also turn off the front camera to send the back camera alone
/// (`toggleFrontCamera`), and the back camera runs alone wherever both can't run: on a phone that can't run two
/// cameras, and under critical heat or Low Power Mode (`CallBothCamerasBlock.lasts`), which also narrow a choice
/// of both to the camera that runs (`narrow`), so the other never turns on by itself once the block lifts. A
/// share and sleep mode, which the person ends, keep a choice of both, so both come back with their end.
nonisolated struct CallCameraChoice: Equatable, Sendable {
    var isOn = false
    private(set) var mode = CallCameraMode.single(.front)

    init(isOn: Bool = false, mode: CallCameraMode = .single(.front)) {
        self.isOn = isOn
        self.mode = mode
    }

    /// The flip button, from the camera that runs under `block`: from the front camera to both, with the back one
    /// as main, or to the back camera alone while a lasting block stops both. From the back camera alone, or from
    /// both (whichever is main), back to the front camera alone. While a block runs only the main of both, flip
    /// goes from that one, so it never lands on what already runs.
    mutating func flip(_ block: CallBothCamerasBlock?) {
        let toBack = block?.lasts == true ? CallCameraMode.single(.back) : .bothCameras
        mode = switch mode {
        case .single(.front): toBack
        case .single(.back): .single(.front)
        case let .both(main): block != nil && main == .front ? toBack : .single(.front)
        }
    }

    /// Turns the front camera off while showing the back camera (`.single(.back)`), or back on alongside it
    /// (`.bothCameras`) when nothing besides a past pair failure stops both.
    mutating func toggleFrontCamera(_ block: CallBothCamerasBlock?) {
        switch mode {
        case .both:
            mode = .single(.back)
        case .single(.back):
            if block == nil || block == .pairFailed {
                mode = .bothCameras
            }
        case .single(.front):
            break
        }
    }

    /// The partner started sending both after this phone, so only theirs runs (`CallTurns`). This phone keeps the
    /// camera that runs as main, alone, and does not send both again by itself when the partner stops. Nothing
    /// changes while one camera runs.
    mutating func giveUpBoth() {
        guard mode.isBoth else { return }
        mode = .single(mode.main)
    }

    /// A lasting block (`CallBothCamerasBlock.lasts`) keeps only the camera that runs, so its end turns on no
    /// camera the person didn't tap for. Returns true when it changed the choice.
    mutating func narrow(for block: CallBothCamerasBlock?) -> Bool {
        guard block?.lasts == true, mode.isBoth else { return false }
        mode = .single(mode.main)
        return true
    }

    /// A tap on the small camera: the two trade places. One camera has none to trade with.
    mutating func swapMain() {
        guard case let .both(main) = mode else { return }
        mode = .both(main: main.other)
    }
}

/// Why both cameras can't run now, in the order the policy checks.
nonisolated enum CallBothCamerasBlock: Equatable, Sendable {
    /// The phone can't run two cameras at once (`CallCameras.canRunBoth`).
    case unsupported
    /// A camera of the pair failed to start, so the main camera runs alone until the next try
    /// (`CallPairTries`).
    case pairFailed
    case sharingScreen
    case sleepMode
    /// `CallHeat.hot` (`critical`) or Low Power Mode.
    case heat

    /// The block lasts until something the person didn't do, or for good, so a choice of both narrows to the
    /// camera that runs (`CallCameraChoice.narrow`). A share and sleep mode end with the person's own tap.
    var lasts: Bool {
        self == .unsupported || self == .heat
    }
}

/// Everything besides the person's choice that decides what the cameras do.
nonisolated struct CallCameraConditions: Equatable, Sendable {
    var canRunBoth: Bool
    var hasPairFailed = false
    var isSharingScreen: Bool
    var isSleepModeOn: Bool
    var heat: CallHeat
    /// Low Power Mode is on, which blocks dual cameras even when the phone itself is cool.
    var isLowPowerMode = false
    /// How far dual cameras have stepped down while the phone stays at `CallHeat.fair`.
    var fairStep = CallFairStep.first
    /// The partner's phone is warm or hot and asked this phone to cap its outbound video.
    var partnerThermalCap = false
    /// A weak upload caps what every video sends, this phone's in a trial or the partner's
    /// (`CallVideoLimits.forUploads`).
    var uploadLimit: CallVideoLimits?
    /// How big the partner's phone shows this phone's cameras, as it says (`CallSignal.Message.shown`),
    /// once a change to small has lasted (`CallMediaSession.followShownByPartner`).
    var shownByPartner: CallShownSize
    /// How big this phone shows its own cameras (`CallCamerasShown.own`).
    var shownHere: CallShownSize
    /// The partner's phone sends both cameras, so a lone camera here shows in the partner's strip
    /// (`CallCameraCrop.strip`).
    var partnerSendsBoth: Bool
    /// The strip the partner's screen shows this phone's second picture in, as it says
    /// (`CallSignal.Message.hold`), or the fallback until it has.
    var partnerStrip: CGFloat = CallStripShape.fallback
}

/// What the cameras do under the conditions (`CallCameraPolicy`). The limits come with it, so
/// what each camera may send can't disagree with what runs.
nonisolated struct CallCameraPlan: Equatable, Sendable {
    /// Nil while the camera is off.
    var mode: CallCameraMode?
    /// Why both cameras can't run, or nil when they could. Set whatever the choice, so a control
    /// can say why.
    var bothBlock: CallBothCamerasBlock?
    /// What each camera lens may send.
    var limits: CallLensLimits
    /// Each camera captures the format nearest 640x480 in its full size's shape: in sleep mode, and while the
    /// partner shows the cameras small and this person doesn't show their own big, which a share ignores. A
    /// pair keeps its format whatever the size, because restarting both cameras freezes them for 1 to 4 s, so
    /// its limits alone follow the size.
    var capturesSmall: Bool
    var partnerSendsBoth: Bool
    /// The strip the partner's screen has for this phone's second picture.
    var partnerStrip = CallStripShape.fallback
    /// A camera the plan stops for now pauses, so it comes back at once and the other keeps the pair's format: while
    /// the person wants both cameras and only a share stops one, and while they turned the front camera off on the
    /// back camera's viewfinder, where the paused front camera still reads their face for the hold. A paused camera's
    /// sensor keeps running, so under critical heat, Low Power Mode or sleep mode, which last, and once the person
    /// turns their camera off, it stops, even during a share.
    var holdsBoth = false

    static let off = CallCameraPlan(
        mode: nil, bothBlock: nil, limits: CallLensLimits(repeating: CallVideoLimits()), capturesSmall: false,
        partnerSendsBoth: false)

    /// The limits for the main camera, or the front limits while the camera is off.
    var mainLimits: CallVideoLimits {
        limits[mode?.main ?? .front]
    }

    /// The crop every view shows `lens` in, or nil for none: the main of both cameras its own 3:4 picture
    /// as the phone is held, the other of them and a lone camera beside the partner's two the partner's strip.
    func crop(of lens: CallCameraLens) -> CallCameraCrop? {
        switch mode {
        case let .both(main): .ofBothCameras(isMain: lens == main, strip: partnerStrip)
        case .single: partnerSendsBoth ? .strip(partnerStrip) : nil
        case nil: nil
        }
    }
}

nonisolated enum CallCameraPolicy {
    /// A block narrows both cameras to the main one, so the big picture stays when the other one
    /// stops.
    static func plan(_ choice: CallCameraChoice, _ conditions: CallCameraConditions) -> CallCameraPlan {
        let block: CallBothCamerasBlock? = if !conditions.canRunBoth {
            .unsupported
        } else if conditions.hasPairFailed {
            .pairFailed
        } else if conditions.isSharingScreen {
            .sharingScreen
        } else if conditions.isSleepModeOn {
            .sleepMode
        } else if conditions.isLowPowerMode || conditions.heat == .hot {
            .heat
        } else {
            nil
        }
        let mode = choice.isOn ? (block == nil ? choice.mode : .single(choice.mode.main)) : nil
        let holdsBoth = choice.isOn && (choice.mode.isBoth || choice.mode == .single(.back))
            && conditions.canRunBoth && !conditions.hasPairFailed
            && !conditions.isSleepModeOn && !conditions.isLowPowerMode && conditions.heat != .hot
        let capturesSmall = conditions.isSleepModeOn || (!holdsBoth && shown(conditions) == .small)
        var cameraLimits = limits(of: mode, conditions)
        if conditions.partnerThermalCap, !capturesSmall, !conditions.isSleepModeOn {
            cameraLimits = cameraLimits.capped(by: .partnerThermalCap)
        }
        if let uploadLimit = conditions.uploadLimit {
            cameraLimits = cameraLimits.capped(by: uploadLimit)
        }
        return CallCameraPlan(
            mode: mode,
            bothBlock: block,
            limits: cameraLimits,
            capturesSmall: capturesSmall,
            partnerSendsBoth: conditions.partnerSendsBoth,
            partnerStrip: conditions.partnerStrip,
            holdsBoth: holdsBoth
        )
    }

    /// The cameras are large while either phone shows them large. During a share only the partner's
    /// counts: the screen comes first, so the person's own big picture doesn't make them sharp, but the
    /// partner who makes this person's face their big video sees it sharp. The screen keeps its priority
    /// on the network (`CallCodecs.limitScreen`).
    private static func shown(_ conditions: CallCameraConditions) -> CallShownSize {
        if conditions.isSharingScreen { return conditions.shownByPartner }
        return conditions.shownHere == .large ? .large : conditions.shownByPartner
    }

    /// Sleep mode's limit is below every heat's, so in it heat changes nothing. A share leaves
    /// sleep mode, so the two meet only until the engine has turned it off.
    private static func limits(of mode: CallCameraMode?, _ conditions: CallCameraConditions) -> CallLensLimits {
        if mode?.isBoth == true {
            return CallVideoLimits.ofBothCameras(
                heat: conditions.heat, fairStep: conditions.fairStep, shown: shown(conditions))
        }
        let single = conditions.isSleepModeOn
            ? CallVideoLimits.sleep
            : CallVideoLimits(heat: conditions.heat, shown: shown(conditions))
        return CallLensLimits(repeating: single)
    }
}

nonisolated extension CallByLane where Value == CallCameraLens? {
    /// The lanes for `mode`. A lens already on a lane stays there, a new one takes the first free
    /// lane, and one no longer in the mode leaves its lane. One camera that becomes the other takes
    /// the lane the first had, so a flip stays one stream.
    func assigning(_ mode: CallCameraMode?) -> Self {
        let lenses = mode?.lenses ?? []
        var lanes = map { lens in lens.flatMap { lenses.contains($0) ? $0 : nil } }
        if case let .single(lens) = mode, lanes.firstLane(where: { $0 == lens }) == nil,
           let occupied = firstLane(where: { $0 != nil }) {
            lanes[occupied] = lens
        }
        for lens in lenses where lanes.firstLane(where: { $0 == lens }) == nil {
            if let free = lanes.firstLane(where: { $0 == nil }) {
                lanes[free] = lens
            }
        }
        return lanes
    }
}

/// One of this phone's camera lanes: the lens the plan puts on it, and the lens whose frames it
/// carries. A lens sends from its first frame. Through a switch to another lens, the lane keeps
/// the old one's frames until the new one's first, so it never stops sending.
nonisolated struct CallOwnLane: Equatable, Sendable {
    var planned: CallCameraLens?
    var sending: CallCameraLens?
}

/// One phone's cameras: what each lane sends, and the lane of the main camera, which the stages show
/// first. The partner hears them as this phone's stage draws them (`CallLocalCameras.staged`), in the
/// relay's `camera` message.
nonisolated struct CallCameraSending: Equatable, Sendable {
    var states: CallByLane<CallCameraState>
    var main: CallCameraLane
    /// The lane whose camera crops its frames at capture to the shape the partner's screen asks for, the square
    /// front camera (`CallFrameShape`), so the partner's screen gives its picture all the room it has, in any
    /// shape (`CallTileArrangement.Want.room`). Nil while no lane has it.
    var anyShape: CallCameraLane?

    static let off = Self(states: CallByLane(repeating: .off), main: .first)

    /// The main camera's lane once it sends. Until then a lane that sends stays main, so the
    /// partner never switches to a stream with no picture yet. With nothing sending, the lane the
    /// main camera starts on, which this phone's own stage shows while it waits.
    init(lanes: CallByLane<CallOwnLane>, main: CallCameraLens?, isPaused: Bool) {
        states = lanes.map { lane in
            lane.sending == nil ? .off : isPaused ? .paused : .on
        }
        self.main = lanes.firstLane { $0.sending != nil && $0.sending == main }
            ?? lanes.firstLane { $0.sending != nil }
            ?? lanes.firstLane { $0.planned != nil && $0.planned == main }
            ?? .first
    }

    init(states: CallByLane<CallCameraState>, main: CallCameraLane, anyShape: CallCameraLane? = nil) {
        self.states = states
        self.main = main
        self.anyShape = anyShape
    }

    /// One camera on the first lane, as a phone that has run no other sends it.
    static func oneCamera(_ state: CallCameraState) -> Self {
        Self(states: CallByLane(first: state, second: .off), main: .first)
    }

    var isOn: Bool {
        states.firstLane { $0 != .off } != nil
    }

    var sendsBoth: Bool {
        states.firstLane { $0 == .off } == nil
    }
}

/// This phone's cameras: what they do under the conditions, and what each lane sends.
nonisolated struct CallLocalCameras: Equatable, Sendable {
    var plan = CallCameraPlan.off
    var sending = CallCameraSending.off
    /// The lens whose frames each lane carries. A lane keeps the lens it had through a switch until
    /// the new one's first frame, so this can trail the plan, and a picture's lens is the lane's.
    var lenses = CallByLane<CallCameraLens?>(repeating: nil)
    /// The lens the plan puts on each lane, which `lenses` reaches with the lens's first frame.
    var planned = CallByLane<CallCameraLens?>(repeating: nil)

    /// What this person's own stage draws and the partner hears: the lanes the plan runs, from the moment
    /// the person asks, so both stages slide at once and a camera that has sent no frame yet starts
    /// (`CallCameraState.starting`), under a cover until its first frame, which takes a phone 0.5 to 2.3 s.
    var staged: CallCameraSending {
        guard let main = plan.mode?.main, planned.firstLane(where: { $0 != nil }) != nil else { return sending }
        var staged = sending
        for lane in CallCameraLane.allCases {
            if planned[lane] == nil {
                staged.states[lane] = .off
            } else if staged.states[lane] == .off {
                staged.states[lane] = .starting
            }
        }
        staged.main = planned.firstLane { $0 == main } ?? sending.main
        return staged
    }

    /// The plan puts a lens on `lane` that has sent no frame there yet.
    func isStarting(_ lane: CallCameraLane) -> Bool {
        planned[lane] != nil && planned[lane] != lenses[lane]
    }
}
