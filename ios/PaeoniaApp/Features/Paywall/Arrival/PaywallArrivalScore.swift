import Foundation
import SwiftUI

/// Every number in the paywall arrival. Petals from two sides, one stream for each partner, wind
/// round each other into one peony. It opens, then its petals fold flat into the mark.
///
/// Each key is written against a beat (`.at(.bloom, 0.3, v)` is 0.3 s into the bloom), so
/// lengthening a beat moves everything after it. The mark is `markWidth` units wide, and every
/// length is in those units. Angles are degrees.
nonisolated enum PaywallArrivalScore {
    // MARK: Beats

    static func duration(of beat: PaywallArrivalBeat) -> TimeInterval {
        switch beat {
        case .drift: 0.55
        case .gather: 1.55
        case .bloom: 0.95
        case .breath: 0.40
        case .fold: 0.95
        case .handOff: 1.00
        }
    }

    static func start(of beat: PaywallArrivalBeat) -> TimeInterval { starts[beat.rawValue] }

    private static let starts = PaywallArrivalBeat.allCases.map { beat in
        PaywallArrivalBeat.allCases.prefix { $0 < beat }.reduce(0) { $0 + duration(of: $1) }
    }

    static func time(_ beat: PaywallArrivalBeat, _ offset: TimeInterval) -> TimeInterval {
        start(of: beat) + offset
    }

    static let end = PaywallArrivalBeat.allCases.reduce(0) { $0 + duration(of: $1) }
    static let paywallEnters = time(.handOff, 0.40)
    static let handOffLanded = time(.handOff, 0.73)

    static func stillTime(of beat: PaywallArrivalBeat) -> TimeInterval {
        switch beat {
        case .drift: time(.drift, 0.45)
        case .gather: time(.gather, 0.85)
        case .bloom: time(.bloom, 0.45)
        case .breath: time(.breath, 0.20)
        case .fold: time(.fold, 0.42)
        case .handOff: time(.handOff, 0.62)
        }
    }

    // MARK: Stage

    static let markWidthOfColumn: CGFloat = 0.62
    static let markMaxWidth: CGFloat = 240
    static let markWidth: CGFloat = 1.8
    static let dockHeight: CGFloat = 0.46
    static let cameraDistance: Double = 5.5

    // MARK: Flower

    static let petalCount = 54
    /// The golden angle, which is how a real flower spaces its petals.
    static let petalTurn: Double = 137.508
    static let flowerSpin = ArrivalTrack(
        -115, .at(.bloom, 0, -34, .linear), .at(.breath, 0, -6, .settle), .at(.fold, 0.75, 0, .standard))
    /// How far the flower leans back from the viewer. It turns to face them as it opens.
    static let flowerLean = ArrivalTrack(
        52, .at(.gather, 0.4, 52, .hold), .at(.breath, 0, 17, .gentle), .at(.fold, 0.55, 0, .standard))
    static let flowerSize = ArrivalTrack(
        0.92, .at(.bloom, 0, 0.92, .hold), .at(.breath, 0, 1.0, .settle), .at(.fold, 0, 1.03, .standard),
        .at(.fold, 0.7, 0.9, .standard))

    /// The outer petals open first and the heart last.
    static let openStarts = time(.gather, 1.05)
    static let openSpread: TimeInterval = 0.50
    static let openLength: TimeInterval = 1.15

    // MARK: Streams

    static let firstSetsOff: TimeInterval = -0.62
    static let lastLands = time(.bloom, 0.12)
    static let flight: ClosedRange<TimeInterval> = 1.15...1.55
    static let petalsShow = ArrivalTrack(0, .at(.drift, 0.40, 1, .easeOut))
    static let streamAngles: [Double] = [222, 42]
    static let streamFan: Double = 13
    static let streamReach: ClosedRange<Double> = 3.1...3.9
    static let streamTurn: Double = 330
    /// The spirals close in to this radius, and tip away from the viewer at the top.
    static let streamEye: Double = 0.45
    static let streamFlatness: Double = 0.85
    static let streamSlope: Double = -0.35
    static let streamDepth: ClosedRange<Double> = -1.8...2.3

    // MARK: Light

    static let wash = ArrivalTrack(
        0, .at(.drift, 0.5, 0.42, .standard), .at(.fold, 0.2, 0.42, .hold), .at(.handOff, 0.45, 0, .standard))
    static let glow = ArrivalTrack(
        0, .at(.drift, 0.2, 0, .hold), .at(.gather, 1.2, 0.30, .standard), .at(.bloom, 0.75, 0.62, .gentle),
        .at(.fold, 0, 0.52, .standard), .at(.fold, 0.7, 0.34, .standard), .at(.handOff, 0.5, 0, .standard))
    static let glowRadius = ArrivalTrack(
        1.3, .at(.gather, 1.2, 1.5, .standard), .at(.bloom, 0.8, 2.5, .gentle), .at(.fold, 0.7, 1.7, .standard))
    static let heart = ArrivalTrack(
        0, .at(.bloom, 0, 0, .hold), .at(.bloom, 0.65, 1, .gentle), .at(.fold, 0, 0.8, .standard),
        .at(.fold, 0.4, 0, .standard))

    // MARK: Pollen

    static let pollenCount = 46
    static let pollenRises = time(.bloom, 0.15)
    static let pollenSpread: TimeInterval = 0.5
    static let pollenLife: ClosedRange<TimeInterval> = 1.0...1.7

    // MARK: Fold

    static let foldLength: TimeInterval = 0.62
    static let foldSpread: TimeInterval = 0.22
    static let foldSwirl: Double = 38
    /// The petals are flat and in place, so the drawn mark takes over from them.
    static let markFormed = time(.fold, foldLength + foldSpread)
    /// The petals stay under the drawn mark this long, so no frame shows neither.
    static let handOffOverlap: TimeInterval = 0.05

    // MARK: Hand-off

    static let handOff = ArrivalTrack(
        0, .at(.handOff, 0, 0, .hold), ArrivalTrack.Key(time: handOffLanded, value: 1, ease: .gentle))
    static let handOffBow: CGFloat = 0.1
    static let handOffFadeWithoutSlot = ArrivalTrack(0, .at(.handOff, 0, 0, .hold), .at(.handOff, 0.5, 1, .easeOut))
    static let handOffRiseWithoutSlot: CGFloat = 0.1

    // MARK: Unfolding into the canvas of the person's drawing, where the header shows one

    static let toCanvas = ArrivalTrack(0, .at(.handOff, 0, 0, .hold), .at(.handOff, 0.72, 1, .gentle))
    /// The mark's width over the canvas, in shares of the canvas's side.
    static let markWidthOfCanvas: CGFloat = 0.84
    static let unfoldStarts = time(.handOff, 0.34)
    static let unfold = ArrivalTrack(0, .at(.handOff, 0.34, 0, .hold), .at(.handOff, 0.92, 1, .standard))
    /// The pieces' own pinks become one.
    static let onePink = ArrivalTrack(0, .at(.handOff, 0.58, 0, .hold), .at(.handOff, 0.90, 1, .standard))
    /// The whole sheet, which closes the seams between the pieces.
    static let sheet = ArrivalTrack(0, .at(.handOff, 0.80, 0, .hold), .at(.handOff, 0.94, 1, .standard))
    /// After the landing the pink opens from the middle and shows the drawing.
    static let drawingShows: TimeInterval = 0.75

    // MARK: Haptics

    static var haptics: [PaeoniaHapticCue] {
        [
            .tap(at: time(.drift, 0.10), intensity: 0.2, sharpness: 0.2),
            .rise(over: time(.gather, 0.35)...time(.bloom, 0), peak: 0.35, sharpness: 0.12),
            .tap(at: time(.bloom, 0.05), intensity: 0.55, sharpness: 0.15),
            .tap(at: time(.bloom, 0.40), intensity: 0.3, sharpness: 0.12),
            .tap(at: markFormed, intensity: 0.5, sharpness: 0.3),
            .tap(at: handOffLanded, intensity: 0.25, sharpness: 0.3),
        ]
    }
}

// MARK: - Beats

nonisolated enum PaywallArrivalBeat: Int, CaseIterable, Comparable, Sendable {
    case drift
    case gather
    case bloom
    case breath
    case fold
    case handOff

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var start: TimeInterval { PaywallArrivalScore.start(of: self) }

    var stillTime: TimeInterval { PaywallArrivalScore.stillTime(of: self) }
}

// MARK: - Notation

nonisolated enum ArrivalEase: Sendable {
    case hold
    case linear
    case easeOut
    case standard
    case gentle
    /// Quick to start and long to come to rest, as a flower opens.
    case settle

    func value(at share: Double) -> Double {
        switch self {
        case .hold: share < 1 ? 0 : 1
        case .linear: share
        case .easeOut: Self.easeOutCurve.value(at: share)
        case .standard: Self.standardCurve.value(at: share)
        case .gentle: Self.gentleCurve.value(at: share)
        case .settle: Self.settleCurve.value(at: share)
        }
    }

    private static let easeOutCurve = curve(0.23, 1, 0.32, 1)
    private static let standardCurve = curve(0.65, 0, 0.35, 1)
    private static let gentleCurve = curve(0.4, 0, 0.2, 1)
    private static let settleCurve = curve(0.3, 0.12, 0.22, 1)

    private static func curve(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> UnitCurve {
        .bezier(startControlPoint: UnitPoint(x: x1, y: y1), endControlPoint: UnitPoint(x: x2, y: y2))
    }
}

nonisolated struct ArrivalTrack: Sendable {
    struct Key: Sendable {
        let time: TimeInterval
        let value: Double
        let ease: ArrivalEase

        static func at(
            _ beat: PaywallArrivalBeat, _ offset: TimeInterval, _ value: Double, _ ease: ArrivalEase = .standard
        ) -> Key {
            Key(time: beat.start + offset, value: value, ease: ease)
        }
    }

    private let initial: Double
    private let keys: [Key]

    init(_ initial: Double, _ keys: Key...) {
        assert(
            zip(keys, keys.dropFirst()).allSatisfy { $0.time <= $1.time },
            "Track keys must run forward in time. A beat got shorter than a key written into it."
        )
        self.initial = initial
        self.keys = keys
    }

    func callAsFunction(_ time: TimeInterval) -> Double {
        var start: TimeInterval = 0
        var value = initial
        for key in keys {
            if time < key.time {
                guard time > start else { return value }
                return value + (key.value - value) * key.ease.value(at: (time - start) / (key.time - start))
            }
            start = key.time
            value = key.value
        }
        return value
    }
}
