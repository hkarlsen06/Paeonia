import Foundation

nonisolated enum CallCameraLens: Hashable, Sendable {
    case front
    case back

    var other: Self {
        self == .front ? .back : .front
    }
}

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

/// What the person asked for. The mode stays while the camera is off, and while the policy runs
/// one camera of two, so both come back by themselves. Back means both, as in FaceTime: the back
/// camera is only ever asked for together with the front one, and only a block (`CallCameraPolicy`)
/// narrows it to the back camera alone. So the choice is the front camera alone or both cameras.
nonisolated struct CallCameraChoice: Equatable, Sendable {
    var isOn = false
    private(set) var mode = CallCameraMode.single(.front)

    init(isOn: Bool = false, mode: CallCameraMode = .single(.front)) {
        self.isOn = isOn
        self.mode = mode == .single(.back) ? .bothCameras : mode
    }

    /// The flip button: from the front camera alone to both, with the back one as main, and from
    /// both, whichever is main, back to the front camera alone.
    mutating func flip() {
        mode = mode.isBoth ? .single(.front) : .bothCameras
    }

    /// The partner started sending both after this phone did, so only theirs runs (`CallTurns`). This
    /// phone goes to the front camera alone, as a share that was taken over does, and does not come back
    /// by itself when the partner stops. Nothing changes while one camera runs.
    mutating func giveUpBoth() {
        guard mode.isBoth else { return }
        mode = .single(.front)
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
    /// `CallHeat.warm` or hotter, which Low Power Mode also gives.
    case heat
}

/// Everything besides the person's choice that decides what the cameras do.
nonisolated struct CallCameraConditions: Equatable, Sendable {
    var canRunBoth: Bool
    var hasPairFailed = false
    var isSharingScreen: Bool
    var isSleepModeOn: Bool
    var heat: CallHeat
    /// How big the partner's phone shows this phone's cameras, as it says (`CallSignal.Message.shown`),
    /// once a change to small has lasted (`CallMediaSession.followShownByPartner`).
    var shownByPartner: CallShownSize
    /// How big this phone shows its own cameras (`CallCamerasShown.own`).
    var shownHere: CallShownSize
    /// The partner's phone sends both cameras, so a lone camera here sends the partner's strip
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
    /// What each camera that runs may send.
    var limits: CallVideoLimits
    /// Each camera captures the format nearest 640x480 in its full size's shape, and the crop still
    /// applies after: in sleep mode, and for a lone camera beside a shared screen and while the partner
    /// shows the cameras small and this person doesn't show their own big. A pair keeps its format
    /// whatever the size, because restarting both cameras freezes them for 1 to 4 s, so its limits
    /// alone follow the size.
    var capturesSmall: Bool
    var partnerSendsBoth: Bool
    /// The strip the partner's screen has for this phone's second picture.
    var partnerStrip = CallStripShape.fallback
    /// The person wants both cameras and only a share stops one for now, so it pauses and comes back
    /// at once, and the other keeps the pair's format. A paused camera's sensor keeps running, so under
    /// heat or sleep mode, which last, and once the person turns it off, it stops, even during a share.
    var holdsBoth = false

    static let off = CallCameraPlan(
        mode: nil, bothBlock: nil, limits: CallVideoLimits(), capturesSmall: false, partnerSendsBoth: false)

    /// The shape `lens` sends in, or nil for the camera's own: the main of both cameras its own 3:4 picture
    /// as the phone is held, the other of them and a lone camera beside the partner's two the partner's strip.
    func crop(of lens: CallCameraLens) -> CallCameraCrop? {
        switch mode {
        case let .both(main): .ofBothCameras(isMain: lens == main, strip: partnerStrip)
        case .single: partnerSendsBoth ? .strip(partnerStrip) : nil
        case nil: nil
        }
    }

    /// Each lane's shape as the lenses that send carry the plan out (`carriedOut`). A lens that has
    /// sent nothing yet takes the plan's own shape, so its first frame goes out in it.
    func crops(of lanes: CallByLane<CallOwnLane>) -> CallByLane<CallCameraCrop?> {
        let carried = carriedOut(by: lanes.map(\.sending))
        return lanes.map { lane in
            lane.planned.flatMap { lane.sending == $0 ? carried.crop(of: $0) : crop(of: $0) }
        }
    }

    /// Whether the pictures this phone sends are cut to a shape the plan chose, which the partner is
    /// told (`CallCameraSending.isCropped`) and this phone's own views know.
    var cropsPictures: Bool {
        mode.map { crop(of: $0.main) != nil } ?? false
    }

    /// The plan as the lenses that send (`sending`, by lane) carry it out. While both cameras are asked for
    /// and one sends, that one keeps the shape it sends alone, so neither screen changes before this
    /// person's stage has turned, and both take their crops with the other one's first frame.
    func carriedOut(by sending: CallByLane<CallCameraLens?>) -> Self {
        guard let mode, mode.isBoth else { return self }
        let sent = mode.lenses.filter { lens in sending.firstLane { $0 == lens } != nil }
        guard sent.count == 1 else { return self }
        var plan = self
        plan.mode = .single(sent[0])
        return plan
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
        } else if conditions.heat != .normal {
            .heat
        } else {
            nil
        }
        let mode = choice.isOn ? (block == nil ? choice.mode : .single(choice.mode.main)) : nil
        let holdsBoth = choice.isOn && choice.mode.isBoth && conditions.canRunBoth && !conditions.hasPairFailed
            && !conditions.isSleepModeOn && conditions.heat == .normal
        return CallCameraPlan(
            mode: mode,
            bothBlock: block,
            limits: limits(of: mode, conditions),
            capturesSmall: conditions.isSleepModeOn || (!holdsBoth && shown(conditions) == .small),
            partnerSendsBoth: conditions.partnerSendsBoth,
            partnerStrip: conditions.partnerStrip,
            holdsBoth: holdsBoth
        )
    }

    /// A share keeps the cameras small however either phone shows them, because the screen comes
    /// first. Otherwise they are large while either phone shows them large.
    private static func shown(_ conditions: CallCameraConditions) -> CallShownSize {
        if conditions.isSharingScreen { return .small }
        return conditions.shownHere == .large ? .large : conditions.shownByPartner
    }

    /// Sleep mode's limit is below every heat's, so in it heat changes nothing. A share leaves
    /// sleep mode, so the two meet only until the engine has turned it off.
    private static func limits(of mode: CallCameraMode?, _ conditions: CallCameraConditions) -> CallVideoLimits {
        if mode?.isBoth == true {
            return shown(conditions) == .small ? CallVideoLimits(shown: .small) : .eachOfBothCameras
        }
        return conditions.isSleepModeOn
            ? .sleep
            : CallVideoLimits(heat: conditions.heat, shown: shown(conditions))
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

/// One phone's cameras as the partner hears them: what each lane sends, and the lane of the main
/// camera, which the partner's stage shows. The relay's `camera` message.
nonisolated struct CallCameraSending: Equatable, Sendable {
    var states: CallByLane<CallCameraState>
    var main: CallCameraLane
    /// The pictures on the lanes are cut to a shape the sender's plan chose (`CallCameraPlan.crop`),
    /// so a screen shows them whole and knows it from this, not from their size.
    var isCropped = false

    static let off = Self(states: CallByLane(repeating: .off), main: .first)

    /// The main camera's lane once it sends. Until then a lane that sends stays main, so the
    /// partner never switches to a stream with no picture yet. With nothing sending, the lane the
    /// main camera starts on, which this phone's own stage shows while it waits.
    init(lanes: CallByLane<CallOwnLane>, main: CallCameraLens?, isPaused: Bool, isCropped: Bool = false) {
        self.isCropped = isCropped
        states = lanes.map { lane in
            lane.sending == nil ? .off : isPaused ? .paused : .on
        }
        self.main = lanes.firstLane { $0.sending != nil && $0.sending == main }
            ?? lanes.firstLane { $0.sending != nil }
            ?? lanes.firstLane { $0.planned != nil && $0.planned == main }
            ?? .first
    }

    init(states: CallByLane<CallCameraState>, main: CallCameraLane, isCropped: Bool = false) {
        self.states = states
        self.main = main
        self.isCropped = isCropped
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

    /// The crop of each lane's pictures (`CallCameraPlan.crop`), as the screen that asked for `strip` knows it.
    func crops(strip: CGFloat) -> CallByLane<CallCameraCrop?> {
        CallByLane { lane in
            guard isCropped else { return nil }
            return sendsBoth ? .ofBothCameras(isMain: lane == main, strip: strip) : .strip(strip)
        }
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

    /// What this person's own stage draws: the lanes the plan runs, from the moment the person asks,
    /// so the stage slides at once and a camera that is still starting (`isStarting`) shows a cover
    /// until its first frame, which takes a phone 0.5 to 2.3 s. The partner hears only `sending`.
    var staged: CallCameraSending {
        guard let main = plan.mode?.main, planned.firstLane(where: { $0 != nil }) != nil else { return sending }
        var staged = sending
        for lane in CallCameraLane.allCases {
            if planned[lane] == nil {
                staged.states[lane] = .off
            } else if staged.states[lane] == .off {
                staged.states[lane] = .on
            }
        }
        staged.main = planned.firstLane { $0 == main } ?? sending.main
        return staged
    }

    /// The crop each lane's frames come in (`CallCameraPlan.crops`).
    var crops: CallByLane<CallCameraCrop?> {
        plan.crops(of: CallByLane { CallOwnLane(planned: planned[$0], sending: lenses[$0]) })
    }

    /// The plan puts a lens on `lane` that has sent no frame there yet.
    func isStarting(_ lane: CallCameraLane) -> Bool {
        planned[lane] != nil && planned[lane] != lenses[lane]
    }
}
