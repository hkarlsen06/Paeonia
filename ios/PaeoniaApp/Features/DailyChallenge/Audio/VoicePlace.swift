import Foundation

/// Where a playing voice message sounds, and what the phone's way to the ear and back does to it.
///
/// At the ear it plays in the earpiece. Taken down, it pauses in place instead of going on out loud, because
/// the person just chose to hear it alone. Telegram does the same.
nonisolated enum VoicePlace {
    case speaker
    /// The clip waits in place while iOS moves the sound.
    case movingToEar
    case ear
    /// In headphones, a car or another speaker, or inside a call. The sound stays there.
    case elsewhere

    enum Step {
        case moveToEar
        case pause
    }

    /// The phone has a use for its sensor.
    var followsEar: Bool { self != .elsewhere }

    var isAtEar: Bool { self == .movingToEar || self == .ear }

    /// The place after a clip starts or iOS moves the sound. `isOnPhone` is false once something is connected.
    func moved(isOnPhone: Bool, isInCall: Bool) -> VoicePlace {
        guard isOnPhone, !isInCall else { return .elsewhere }
        return isAtEar ? self : .speaker
    }

    /// Nil when the phone's move changes nothing.
    func step(isNearEar: Bool) -> Step? {
        switch self {
        case .speaker: isNearEar ? .moveToEar : nil
        case .movingToEar, .ear: isNearEar ? nil : .pause
        case .elsewhere: nil
        }
    }

    /// The last second went by on the way to the ear, so it plays again there.
    static func startAtEar(from time: TimeInterval) -> TimeInterval {
        max(0, time - 1)
    }
}
