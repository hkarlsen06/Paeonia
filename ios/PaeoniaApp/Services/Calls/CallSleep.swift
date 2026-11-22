import Foundation

/// Sleep mode in a call, for a couple who fall asleep on it. `docs/calling-plan.md` has the
/// decisions. It keeps two kinds of state apart. The mode belongs to the call, so either phone
/// changes it for both. Each phone's rest is its own, and only that phone sets it.
nonisolated struct CallSleep: Equatable, Sendable {
    private(set) var mode = CallSleepMode()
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

    /// When the call ends by itself, or nil without a timer.
    var endsAt: Date? {
        mode.endsAt
    }

    /// This person turned sleep mode on or off, or set its timer. The time is kept in whole
    /// seconds, as it travels.
    mutating func set(isOn: Bool, endsAt: Date?) {
        let seconds = isOn ? endsAt.map { $0.timeIntervalSince1970.rounded() } : nil
        mode = CallSleepMode(
            isOn: isOn, endsAt: seconds.map(Date.init(timeIntervalSince1970:)), version: mode.version + 1)
        if !isOn {
            forgetRest()
        }
    }

    /// Takes the mode the partner's phone sent when it is newer, and says whether anything changed.
    /// The higher version wins. Equal versions mean both changed it before either heard the
    /// other, and then the caller's stays, as with `CallShareTurns`.
    mutating func receive(_ partners: CallSleepMode, isCaller: Bool) -> Bool {
        guard partners.version > mode.version || (partners.version == mode.version && !isCaller),
              partners != mode
        else { return false }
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

/// Sleep mode as the two phones share it, in a `sleep` relay message.
nonisolated struct CallSleepMode: Equatable, Sendable {
    var isOn = false
    /// When the call ends by itself. Nil without a timer, and while sleep mode is off.
    var endsAt: Date?
    /// Goes up by one with each change either phone makes.
    var version = 0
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

/// What the call says for a few seconds when the partner changed sleep mode.
nonisolated enum CallSleepNotice: Equatable, Sendable {
    case partnerTurnedOn
    case partnerTurnedOff
}

/// How long the room at one phone has been quiet, from the level of the audio it sends. Nothing is
/// recorded, and no level leaves the phone.
///
/// The level comes after iOS's voice processing, whose gain moves a quiet room's floor, and mute
/// changes what it measures. So a phone that is muted, misses samples, has its audio interrupted
/// or starts its audio engine again is unknown, never quiet, and the quiet time starts over after it.
nonisolated struct CallQuiet: Equatable, Sendable {
    /// A sample above this is loud. A first guess, to be set from the overnight logs
    /// (`docs/calling-suite-plan.md`, "Phone checks"). Nothing ends a call on it yet.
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
