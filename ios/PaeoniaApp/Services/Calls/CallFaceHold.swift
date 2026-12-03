import CoreGraphics
import Foundation

/// How the person holds the phone as their face says: the hold that stands their face upright in the front
/// camera's picture, while the face is sure of it. Gravity says how the phone hangs, and that is the wrong
/// question for someone lying on their side with the phone along their face, where gravity said ±90° and the
/// face 0°, or for a phone flat on a table, where gravity can't decide (face probe, 2026-12-03). While this has
/// a hold, the call turns by it without asking (`CallHoldSensor`), and while it has none, gravity decides as
/// before.
///
/// The camera reports a face 30 times a second with its roll in the sensor's frame, in 1° steps, steady to
/// 0.4–2.3°, and an upright face on an upright phone reads 270°. With no face it stops reporting, so a face that
/// sends nothing for `lostAfter` is gone.
nonisolated struct CallFaceHold: Equatable, Sendable {
    /// How far from a quarter turn a face may lean and still count, so a head tilted 30 to 40° turns nothing.
    static let window = 25.0
    /// How many reports in a row must agree before the face turns the call.
    static let steadyReports = 10
    static let lostAfter: TimeInterval = 0.25
    /// How long gravity must hold the phone another way than it did while the face was last sure, before
    /// gravity takes over again from a face that is gone, the same second the turn button waits.
    static let gravityWait: TimeInterval = 1

    /// The hold the face set, nil while gravity decides.
    private(set) var hold: CallHold?
    /// The hold the latest reports agree on, and how many in a row.
    private var candidate: CallHold?
    private var streak = 0
    private var lastSeenAt: TimeInterval?
    /// Gravity's hold while the face was last sure, and the other hold gravity has said since, from when.
    private var gravityWhenSure: CallHold?
    private var gravityMoved: Moved?

    private struct Moved: Equatable {
        let hold: CallHold
        let at: TimeInterval
    }

    /// The face is in view and steady on `hold` now.
    var isSure: Bool {
        hold != nil && candidate == hold && streak >= Self.steadyReports
    }

    /// One report of the largest face, its roll in degrees in the sensor's frame, at `time` in seconds, with
    /// gravity's hold then.
    mutating func seen(roll: Double, at time: TimeInterval, gravity: CallHold?) {
        lastSeenAt = time
        guard let seen = Self.hold(roll: roll) else {
            (candidate, streak) = (nil, 0)
            return
        }
        streak = seen == candidate ? streak + 1 : 1
        candidate = seen
        guard streak >= Self.steadyReports else { return }
        hold = seen
        gravityWhenSure = gravity
        gravityMoved = nil
    }

    /// The passing of time with gravity's hold, such as at each accelerometer reading: a face that stopped
    /// reporting is gone, and a gone or unsure face keeps its hold until gravity holds one other way than it did
    /// while the face was sure for `gravityWait`. Passing through several ways restarts the wait at each.
    mutating func tick(at time: TimeInterval, gravity: CallHold?) {
        if let lastSeenAt, time - lastSeenAt > Self.lostAfter {
            (candidate, streak) = (nil, 0)
            self.lastSeenAt = nil
        }
        guard hold != nil, !isSure, let gravity, gravity != gravityWhenSure else {
            gravityMoved = nil
            return
        }
        guard let moved = gravityMoved, moved.hold == gravity else {
            gravityMoved = Moved(hold: gravity, at: time)
            return
        }
        if time - moved.at >= Self.gravityWait {
            self = Self()
        }
    }

    /// The front camera stopped, so no face is in view.
    mutating func lose() {
        (candidate, streak, lastSeenAt) = (nil, 0, nil)
    }

    /// The hold sensor stopped, so only gravity decides.
    mutating func reset() {
        self = Self()
    }

    /// The roll of the face nearest the camera, the largest, of the faces in one report, so a second person in
    /// the background doesn't turn the call.
    static func roll(ofLargest faces: [(bounds: CGRect, roll: Double)]) -> Double? {
        faces.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }?.roll
    }

    /// The hold whose quarter turn is within `window` of `roll`: 270° stands the face upright on an upright
    /// phone, 180° with the phone's top to the left and 0° to the right, as the probe measured.
    static func hold(roll: Double) -> CallHold? {
        let degrees = roll.truncatingRemainder(dividingBy: 360) + (roll < 0 ? 360 : 0)
        let step = Int((degrees / 90).rounded()) % 4
        guard abs(degrees - Double(step) * 90) <= window || abs(degrees - 360) <= window else { return nil }
        return switch step {
        case 3: .portrait
        case 2: .left
        case 1: .upsideDown
        default: .right
        }
    }
}
