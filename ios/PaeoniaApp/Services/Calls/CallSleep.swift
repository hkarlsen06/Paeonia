import Foundation

/// Sleep mode in a call, for a couple who fall asleep on it. `docs/features/calling.md` has the
/// decisions. It keeps two kinds of state apart. The mode belongs to the call, so either phone
/// changes it for both. Each phone's rest is its own, and only that phone sets it.
nonisolated struct CallSleep: Equatable, Sendable {
    private(set) var mode = CallSleepMode()
    /// This person woke up on this phone while the mode stays on for the partner, so only this phone
    /// shows the call again. Only this phone sets it, and the mode turning on or off clears it.
    private(set) var isAwakeHere = false
    /// Whether this phone's person seems to sleep (`CallQuiet`).
    private(set) var rest = CallRest.unknown
    /// Goes up with each change to `rest`, so the partner's phone keeps the newest it has heard.
    private(set) var restCounter = 0
    /// What the partner's phone last said about its person. Unknown while sleep mode is off, and
    /// from the moment their phone goes away until it says so again.
    private(set) var partnerRest = CallRest.unknown
    /// The counter of the partner's newest `rest`. Nil accepts any, which a phone that came back
    /// needs, because its counter starts over.
    private var partnerRestCounter: Int?

    var isOn: Bool {
        mode.isOn
    }

    /// Sleep mode is on and this person has not woken up on this phone, so it shows the dark sleep screen
    /// and stays quiet.
    var isAsleepHere: Bool {
        mode.isOn && !isAwakeHere
    }

    /// When the call ends by itself, or nil without a timer.
    var endsAt: Date? {
        mode.endsAt
    }

    /// This person turned sleep mode on or off, or set its timer, on this phone's clock.
    mutating func set(isOn: Bool, endsAt: Date?) {
        if isOn != mode.isOn {
            isAwakeHere = false
        }
        mode = CallSleepMode(isOn: isOn, endsAt: isOn ? endsAt : nil, version: mode.version + 1)
        if !isOn {
            forgetRest()
        }
    }

    /// This person turned sleep mode on or off for both phones. On while the mode is already on puts
    /// only this phone back to sleep. Returns whether the mode changed, which the partner's phone must hear.
    mutating func choose(isOn: Bool) -> Bool {
        if isOn, mode.isOn {
            isAwakeHere = false
            return false
        }
        guard isOn != mode.isOn else { return false }
        set(isOn: isOn, endsAt: nil)
        return true
    }

    /// This person woke up on this phone only. The partner's phone keeps the mode.
    mutating func wakeUpHere() {
        isAwakeHere = mode.isOn
    }

    /// Takes the mode the partner's phone sent when it is newer, and says whether anything changed.
    /// The higher version wins. Equal versions mean both changed it before either heard the
    /// other, and then the caller's stays, as with `CallTurns`. A mode said again changes
    /// nothing, though its end moved by the time the message took (`CallSleepWire`).
    mutating func receive(_ partners: CallSleepMode, isCaller: Bool) -> Bool {
        guard partners.version > mode.version || (partners.version == mode.version && !isCaller),
              !partners.matches(mode)
        else { return false }
        if partners.isOn != mode.isOn {
            isAwakeHere = false
        }
        mode = partners
        if !mode.isOn {
            forgetRest()
        }
        return true
    }

    /// Returns whether this phone's rest changed, which is when the partner needs to hear it.
    mutating func setRest(_ new: CallRest) -> Bool {
        guard new != rest else { return false }
        rest = new
        restCounter += 1
        return true
    }

    /// Takes the partner's rest when it is newer than the last one heard, and says whether it changed.
    mutating func receiveRest(_ new: CallRest, counter: Int) -> Bool {
        guard mode.isOn else { return false }
        if let partnerRestCounter, counter <= partnerRestCounter {
            return false
        }
        partnerRestCounter = counter
        guard new != partnerRest else { return false }
        partnerRest = new
        return true
    }

    /// The partner's phone left the relay, came back with a new connection or moved the call to
    /// another device. Its rest counts again only after a fresh `rest` message. Returns whether
    /// the partner's rest changed.
    mutating func partnerWentAway() -> Bool {
        partnerRestCounter = nil
        guard partnerRest != .unknown else { return false }
        partnerRest = .unknown
        return true
    }

    private mutating func forgetRest() {
        _ = setRest(.unknown)
        partnerRest = .unknown
        partnerRestCounter = nil
    }
}

/// Sleep mode as the two phones share it, with its end on this phone's clock.
nonisolated struct CallSleepMode: Equatable, Sendable {
    /// Two ends this close are the same timer, said again after a trip through the relay.
    static let arrivalSlack: TimeInterval = 60

    var isOn = false
    /// When the call ends by itself, on this phone's clock. Nil without a timer, and while sleep
    /// mode is off.
    var endsAt: Date?
    /// Goes up by one with each change either phone makes.
    var version = 0

    /// The same change, with an end that moved only by the time the message took.
    func matches(_ other: CallSleepMode) -> Bool {
        guard isOn == other.isOn, version == other.version else { return false }
        switch (endsAt, other.endsAt) {
        case (nil, nil): return true
        case let (mine?, theirs?): return abs(mine.timeIntervalSince(theirs)) < Self.arrivalSlack
        default: return false
        }
    }
}

/// Sleep mode as a `sleep` relay message carries it. The timer travels as the seconds left on the
/// sender's clock, and the phone that hears it ends the call that many seconds after it arrived on
/// its own clock. So a phone whose clock is wrong ends the call neither early nor late.
nonisolated struct CallSleepWire: Equatable, Sendable {
    /// The highest version a phone takes. A call changes sleep mode a few times a night, and a
    /// version above this comes from a broken or hostile sender.
    static let maxVersion = 100_000
    /// The longest timer (`CallSleepTimer`). More seconds left than this is refused.
    static let maxSecondsLeft = Int(CallSleepTimer.allCases.compactMap(\.length).max() ?? 0)

    let isOn: Bool
    /// Nil without a timer.
    let secondsLeft: Int?
    let version: Int

    init?(isOn: Bool, secondsLeft: Int?, version: Int) {
        guard (0 ... Self.maxVersion).contains(version),
              secondsLeft.map({ (0 ... Self.maxSecondsLeft).contains($0) }) ?? true
        else { return nil }
        self.isOn = isOn
        self.secondsLeft = isOn ? secondsLeft : nil
        self.version = version
    }

    /// `mode` as this phone sends it at `now`. A timer that has run out sends 0.
    init(_ mode: CallSleepMode, at now: Date) {
        isOn = mode.isOn
        secondsLeft = mode.isOn
            ? mode.endsAt.map { min(Self.maxSecondsLeft, max(0, Int($0.timeIntervalSince(now).rounded()))) }
            : nil
        version = mode.version
    }

    /// The mode on the clock of the phone that heard it at `now`.
    func mode(receivedAt now: Date) -> CallSleepMode {
        CallSleepMode(isOn: isOn, endsAt: secondsLeft.map { now + TimeInterval($0) }, version: version)
    }
}

/// Whether a phone's person seems to sleep, in a `rest` relay message.
nonisolated enum CallRest: String, Equatable, Sendable {
    /// Plugged in, and no sound for `CallQuiet.restAfter`.
    case resting
    case awake
    /// The phone cannot tell, such as while it is muted or its audio was interrupted.
    case unknown
}

/// How long a sleeping call runs before it ends by itself.
nonisolated enum CallSleepTimer: CaseIterable, Equatable, Sendable {
    case off
    case halfHour
    case hour
    case twoHours

    var length: TimeInterval? {
        switch self {
        case .off: nil
        case .halfHour: 30 * 60
        case .hour: 60 * 60
        case .twoHours: 2 * 60 * 60
        }
    }
}

/// What the call says for a few seconds when the partner changed sleep mode or its timer.
nonisolated enum CallSleepNotice: Equatable, Sendable {
    case partnerTurnedOn
    case partnerTurnedOff
    /// The partner set the call to end at this time on this phone's clock.
    case partnerSetTimer(endsAt: Date)
    case partnerRemovedTimer
}

/// How long the room at one phone has been quiet, from the level of the audio it sends. Nothing is
/// recorded, and no level leaves the phone.
///
/// The level comes after iOS's voice processing, whose gain moves a quiet room's floor, and mute
/// changes what it measures. So a phone that is muted, misses samples, has its audio interrupted
/// or starts its audio engine again is unknown, never quiet, and the quiet time starts over after it.
nonisolated struct CallQuiet: Equatable, Sendable {
    /// A sample above this is loud. A first guess, to be set from the overnight logs
    /// (`docs/features/calling.md`, "Needs a phone"). Nothing ends a call on it yet.
    static let loudLevel = -50.0
    /// Two loud samples this close together are sound, so one cough is not.
    static let soundWindow: TimeInterval = 60
    /// A phone rests once it has been quiet this long.
    static let restAfter: TimeInterval = 30 * 60

    /// Since when the room has been quiet. Nil while the phone cannot tell.
    private(set) var quietSince: Date?
    private var lastLoudAt: Date?

    /// One sample of the sent audio's level, in dBFS (`CallStatsSample.microphoneLevel`).
    mutating func note(level: Double, at now: Date) {
        if quietSince == nil {
            quietSince = now
        }
        guard level > Self.loudLevel else { return }
        if let lastLoudAt, now.timeIntervalSince(lastLoudAt) <= Self.soundWindow {
            quietSince = now
        }
        lastLoudAt = now
    }

    /// The phone could not measure, so what it heard before no longer counts.
    mutating func noteUnknown() {
        quietSince = nil
        lastLoudAt = nil
    }

    func rest(isPluggedIn: Bool, at now: Date) -> CallRest {
        guard let quietSince else { return .unknown }
        return isPluggedIn && now.timeIntervalSince(quietSince) >= Self.restAfter ? .resting : .awake
    }
}
