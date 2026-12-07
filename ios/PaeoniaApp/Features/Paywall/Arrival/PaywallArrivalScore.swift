import SwiftUI

/// Every number in the paywall arrival. Each key is written against a beat (`.at(.dock, 0.3, v)`
/// is 0.3 s into the dock), so lengthening a beat moves everything after it.
///
/// Lengths are in the mark's SVG units, which the stage turns into points. Only `floatHeight` is
/// in points. Angles are degrees, clockwise. `apart` places a half on a circle about the dock
/// point: `radius` in multiples of its docked distance and `turn` from its docked angle. The
/// glows, the ring, the sweep and the burst are sized in multiples of the mark's width, and the
/// seed's arc in shares of its rise.
nonisolated enum PaywallArrivalScore {
    // MARK: Beats

    static func duration(of beat: PaywallArrivalBeat) -> TimeInterval {
        switch beat {
        case .liftOff: 0.45
        case .oneHalf: 0.80
        case .otherHalf: 0.65
        case .comingTogether: 1.10
        case .dock: 0.70
        case .breath: 0.45
        case .handOff: 0.75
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
    static let paywallEnters = time(.handOff, 0.38)
    static let handOffLanded = time(.handOff, 0.68)

    static func stillTime(of beat: PaywallArrivalBeat) -> TimeInterval {
        switch beat {
        case .liftOff: time(.liftOff, 0.28)
        case .oneHalf: time(.oneHalf, 0.65)
        case .otherHalf: time(.otherHalf, 0.50)
        case .comingTogether: time(.comingTogether, 0.60)
        case .dock: time(.dock, 0.12)
        case .breath: time(.breath, 0.20)
        case .handOff: time(.handOff, 0.30)
        }
    }

    // MARK: Stage

    static let markWidthOfColumn: CGFloat = 0.62
    static let markMaxWidth: CGFloat = 240
    static let dockHeight: CGFloat = 0.46

    // MARK: Beat 0, lift-off

    static let lift = ArrivalTrack(0, .at(.liftOff, 0.06, 0, .hold), .at(.oneHalf, 0, 1, .standard))
    static let seedLaunch: CGFloat = 0.38
    static let seedHook = CGVector(dx: -0.16, dy: 0.42)
    static let seedTrail: TimeInterval = 0.07
    static let seedRadius = ArrivalTrack(
        0, .at(.liftOff, 0.12, 6, .easeOut), .at(.oneHalf, 0, 6, .hold), .at(.oneHalf, 0.14, 0, .easeOut))
    static let seedGlow = ArrivalTrack(
        48, .at(.liftOff, 0.14, 28, .easeOut), .at(.oneHalf, 0, 22, .hold), .at(.oneHalf, 0.06, 40, .easeOut),
        .at(.oneHalf, 0.34, 0, .standard))
    static let seedOpacity = ArrivalTrack(
        0, .at(.liftOff, 0.05, 1, .easeOut), .at(.oneHalf, 0.12, 1, .hold), .at(.oneHalf, 0.34, 0, .easeOut))

    // MARK: Halves (beats 1 to 3)

    struct Half: Sendable {
        /// Where the half waits before it travels. `approach` 0 is here and 1 is docked.
        let apart: Apart
        let approach: ArrivalTrack
        /// Degrees it is rotated by while closed. It gives them up as it unfurls.
        let unfurlRotation: Double
        let unfurl: ArrivalTrack
        let blur: ArrivalTrack
        let opacity: ArrivalTrack
        let float: ArrivalTrack
        let floatPhase: Double
        let glow: ArrivalTrack
        let sidePetal: Piece
        let darkFold: Piece
        let lightPetal: Piece
    }

    struct Apart: Sendable {
        let radius: Double
        let turn: Double
        let rotation: Double
        let scale: Double
    }

    struct Piece: Sendable {
        let opacity: ArrivalTrack
        let scale: ArrivalTrack
        let slide: ArrivalTrack

        static let shown = Piece(opacity: ArrivalTrack(1), scale: ArrivalTrack(1), slide: ArrivalTrack(0))
    }

    static let nearSetsOff: TimeInterval = 0.25
    static let farAnswers: TimeInterval = 0.50

    static let left = Half(
        apart: Apart(radius: 2.0, turn: -42, rotation: -14, scale: 0.92),
        approach: ArrivalTrack(0, .at(.otherHalf, nearSetsOff, 0, .hold), .at(.dock, 0, 1, .closing)),
        unfurlRotation: -8,
        unfurl: ArrivalTrack(0, .at(.oneHalf, 0, 0, .hold), .at(.oneHalf, 0.70, 1, .gentle)),
        blur: ArrivalTrack(0),
        opacity: ArrivalTrack(1),
        float: ArrivalTrack(
            0, .at(.oneHalf, 0.40, 0, .hold), .at(.oneHalf, 0.80, 1, .standard),
            .at(.otherHalf, nearSetsOff, 1, .hold), .at(.comingTogether, 0.30, 0, .standard)),
        floatPhase: 0,
        glow: ArrivalTrack(
            0, .at(.oneHalf, 0, 0, .hold), .at(.oneHalf, 0.25, 0.30, .easeOut), .at(.oneHalf, 0.70, 0.12, .standard),
            .at(.otherHalf, 0, 0.12, .hold), .at(.otherHalf, farAnswers, 0.26, .standard),
            .at(.comingTogether, 0.30, 0.14, .standard), .at(.dock, 0, 0.18, .standard)),
        sidePetal: Piece(
            opacity: ArrivalTrack(0, .at(.oneHalf, 0.22, 0, .hold), .at(.oneHalf, 0.42, 1, .easeOut)),
            scale: ArrivalTrack(0.55, .at(.oneHalf, 0.22, 0.55, .hold), .at(.oneHalf, 0.78, 1, .gentle)),
            slide: ArrivalTrack(-8, .at(.oneHalf, 0.22, -8, .hold), .at(.oneHalf, 0.78, 0, .gentle))),
        darkFold: Piece(
            opacity: ArrivalTrack(0, .at(.oneHalf, 0, 0, .hold), .at(.oneHalf, 0.14, 1, .easeOut)),
            scale: ArrivalTrack(0.55, .at(.oneHalf, 0, 0.55, .hold), .at(.oneHalf, 0.55, 1, .gentle)),
            slide: ArrivalTrack(0)),
        lightPetal: Piece(
            opacity: ArrivalTrack(0, .at(.oneHalf, 0.10, 0, .hold), .at(.oneHalf, 0.32, 1, .easeOut)),
            scale: ArrivalTrack(0.8, .at(.oneHalf, 0.10, 0.8, .hold), .at(.oneHalf, 0.65, 1, .gentle)),
            slide: ArrivalTrack(18, .at(.oneHalf, 0.10, 18, .hold), .at(.oneHalf, 0.65, 0, .gentle)))
    )

    static let right = Half(
        apart: Apart(radius: 5.0, turn: -74, rotation: -30, scale: 0.26),
        approach: ArrivalTrack(0, .at(.otherHalf, 0, 0, .hold), .at(.dock, 0, 1, .closing)),
        unfurlRotation: 0,
        unfurl: ArrivalTrack(1),
        blur: ArrivalTrack(6, .at(.comingTogether, 0.10, 6, .hold), .at(.comingTogether, 0.80, 0, .standard)),
        opacity: ArrivalTrack(
            0, .at(.otherHalf, 0, 0, .hold), .at(.otherHalf, 0.50, 0.55, .easeOut),
            .at(.comingTogether, 0.05, 0.55, .hold), .at(.comingTogether, 0.70, 1, .standard)),
        float: ArrivalTrack(1, .at(.comingTogether, 0, 1, .hold), .at(.comingTogether, 0.40, 0, .standard)),
        floatPhase: 0.37,
        glow: ArrivalTrack(
            0, .at(.otherHalf, 0, 0, .hold), .at(.otherHalf, 0.40, 0.16, .standard),
            .at(.otherHalf, farAnswers + 0.15, 0.34, .standard), .at(.comingTogether, 0.20, 0.16, .standard),
            .at(.dock, 0, 0.18, .standard)),
        sidePetal: .shown,
        darkFold: .shown,
        lightPetal: .shown
    )

    static func half(_ side: PaeoniaMarkPaths.Half) -> Half { side == .left ? left : right }

    static let floatHeight: CGFloat = 1.2
    static let floatTilt: Double = 0.4
    static let floatPeriod: TimeInterval = 1.3
    static let halfGlowRadius: CGFloat = 0.45

    static let echoOffsets: [TimeInterval] = [0.016, 0.032, 0.048, 0.064]
    static let echoOpacity: [Double] = [0.22, 0.14, 0.08, 0.04]
    static let echoSpread: CGFloat = 10
    static let echoBlur: CGFloat = 0.25

    // MARK: Beat 4, dock

    static let inward = ArrivalTrack(
        0, .at(.dock, 0, 0, .hold), .at(.dock, 0.26, 2.6, .pressing), .at(.dock, 0.95, 0, .gentle))
    static let bloom = ArrivalTrack(
        0.18, .at(.dock, 0, 0.18, .hold), .at(.dock, 0.30, 0.40, .gentle), .at(.breath, 0.40, 0.12, .standard),
        .at(.handOff, 0.50, 0, .standard))
    static let bloomRadius: CGFloat = 0.85
    static let ringRadius = ArrivalTrack(0.5, .at(.dock, 0, 0.5, .hold), .at(.dock, 1.0, 1.8, .easeOut))
    static let ringWidth = ArrivalTrack(4, .at(.dock, 0, 4, .hold), .at(.dock, 1.0, 1.5, .easeOut))
    static let ringOpacity = ArrivalTrack(
        0, .at(.dock, 0, 0, .hold), .at(.dock, 0.10, 0.26, .standard), .at(.dock, 0.95, 0, .standard))
    static let sweep = ArrivalTrack(0, .at(.dock, 0.10, 0, .hold), .at(.dock, 0.85, 1, .standard))
    static let sweepAngle = Angle.degrees(22)
    static let sweepWidth: CGFloat = 0.2
    static let sweepOpacity: Double = 0.4

    // MARK: Beat 5, breath

    static let breath = ArrivalTrack(
        1, .at(.dock, 0.30, 1, .hold), .at(.breath, 0.10, 1.03, .gentle), .at(.handOff, 0, 1, .gentle))

    // MARK: Beat 6, hand-off

    static let handOff = ArrivalTrack(
        0, .at(.handOff, 0, 0, .hold), ArrivalTrack.Key(time: handOffLanded, value: 1, ease: .gentle))
    static let handOffBow: CGFloat = 0.1
    static let handOffFadeWithoutSlot = ArrivalTrack(0, .at(.handOff, 0, 0, .hold), .at(.handOff, 0.5, 1, .easeOut))
    static let handOffRiseWithoutSlot: CGFloat = 12

    // MARK: Petals

    static let shedPetals: [(half: PaeoniaMarkPaths.Half, time: TimeInterval)] = [
        (.right, time(.comingTogether, 0.40)), (.left, time(.comingTogether, 0.55)),
        (.right, time(.comingTogether, 0.70)),
    ]
    static let shedCarry: CGFloat = 0.35
    static let shedLifetime: TimeInterval = 0.9
    static let burstCount = 10
    static let burstLifetime: TimeInterval = 1.3
    static let burstSpread: TimeInterval = 0.25
    static let burstReach: ClosedRange<CGFloat> = 0.55...0.95
    static let petalSize: ClosedRange<CGFloat> = 0.2...0.32
    static let petalDrag: Double = 2.6
    static let petalSink: CGFloat = 16
    static let petalSeed: UInt64 = 0x5EED_2A11

    // MARK: Haptics

    static var haptics: [PaeoniaHapticCue] {
        let contact = start(of: .dock)
        return [
            .tap(at: time(.oneHalf, 0.02), intensity: 0.3, sharpness: 0.2),
            .tap(at: time(.otherHalf, nearSetsOff), intensity: 0.2, sharpness: 0.3),
            .rise(over: time(.comingTogether, 0.10)...(contact - 0.10), peak: 0.4, sharpness: 0.15),
            .tap(at: contact, intensity: 0.6, sharpness: 0.2),
            .tap(at: contact + 0.26, intensity: 0.35, sharpness: 0.15),
            .tap(at: handOffLanded, intensity: 0.25, sharpness: 0.3),
        ]
    }
}

// MARK: - Beats

nonisolated enum PaywallArrivalBeat: Int, CaseIterable, Comparable, Sendable {
    case liftOff
    case oneHalf
    case otherHalf
    case comingTogether
    case dock
    case breath
    case handOff

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var start: TimeInterval { PaywallArrivalScore.start(of: self) }

    var stillTime: TimeInterval { PaywallArrivalScore.stillTime(of: self) }
}

// MARK: - Notation

nonisolated enum ArrivalEase: Equatable, Sendable {
    case hold
    case linear
    case easeOut
    case standard
    case gentle
    /// Still moving at its end, at an eighth of its average speed, so the touch is a moment you can
    /// see. A flat landing like `gentle` spends a third of the flight on the last tenth of the way.
    case closing
    /// Starts at its average speed and slows, so the press carries on from `closing`.
    case pressing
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

    private struct Segment: Sendable {
        let start: TimeInterval
        let end: TimeInterval
        let from: Double
        let to: Double
        let curve: Curve
    }

    private enum Curve: Sendable {
        case hold
        case linear
        case bezier(UnitCurve)
    }

    private let initial: Double
    private let segments: [Segment]

    init(_ initial: Double, _ keys: Key...) {
        var segments: [Segment] = []
        var start: TimeInterval = 0
        var from = initial
        for key in keys {
            assert(
                key.time >= start,
                "Track keys must run forward in time from 0. A beat got shorter than a key written into it."
            )
            let curve = Self.curve(key.ease)
            segments.append(Segment(start: start, end: key.time, from: from, to: key.value, curve: curve))
            start = key.time
            from = key.value
        }
        self.initial = initial
        self.segments = segments
    }

    func callAsFunction(_ time: TimeInterval) -> Double {
        var value = initial
        for segment in segments {
            if time >= segment.end {
                value = segment.to
                continue
            }
            guard time > segment.start else { return value }
            let progress = (time - segment.start) / (segment.end - segment.start)
            let change = segment.to - segment.from
            switch segment.curve {
            case .hold: return segment.from
            case .linear: return segment.from + change * progress
            case .bezier(let curve): return segment.from + change * curve.value(at: progress)
            }
        }
        return value
    }

    private static func curve(_ ease: ArrivalEase) -> Curve {
        switch ease {
        case .hold: .hold
        case .linear: .linear
        case .easeOut: bezier(0.23, 1, 0.32, 1)
        case .standard: bezier(0.65, 0, 0.35, 1)
        case .gentle: bezier(0.4, 0, 0.2, 1)
        case .closing: bezier(0.45, 0, 0.5, 0.94)
        case .pressing: bezier(0.3, 0.3, 0.4, 1)
        }
    }

    private static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> Curve {
        .bezier(.bezier(startControlPoint: UnitPoint(x: x1, y: y1), endControlPoint: UnitPoint(x: x2, y: y2)))
    }
}
