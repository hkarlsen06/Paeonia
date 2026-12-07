import SwiftUI

/// Every number in the paywall arrival. Each key is written against a beat (`.at(.dock, 0.3, v)`
/// is 0.3 s into the dock), so lengthening a beat moves everything after it.
///
/// Lengths are in the mark's SVG units, which the stage turns into points. Only `floatHeight` is
/// in points. Angles are degrees, clockwise. A half sits on a circle about the dock point:
/// `radius` in multiples of its docked distance and `turn` from its docked angle, so radius 1
/// and turn 0 is docked. The glows, the ring, the sweep and the burst are sized in multiples of
/// the mark's width, and the seed's arc in shares of its rise.
nonisolated enum PaywallArrivalScore {
    // MARK: Beats

    static func duration(of beat: PaywallArrivalBeat) -> TimeInterval {
        switch beat {
        case .liftOff: 0.40
        case .oneHalf: 0.70
        case .otherHalf: 0.60
        case .comingTogether: 0.80
        case .dock: 0.45
        case .breath: 0.40
        case .handOff: 0.50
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
    static let paywallEnters = time(.handOff, 0.24)
    static let handOffLanded = time(.handOff, 0.42)

    static func stillTime(of beat: PaywallArrivalBeat) -> TimeInterval {
        switch beat {
        case .liftOff: time(.liftOff, 0.24)
        case .oneHalf: time(.oneHalf, 0.55)
        case .otherHalf: time(.otherHalf, 0.45)
        case .comingTogether: time(.comingTogether, 0.45)
        case .dock: time(.dock, 0.06)
        case .breath: time(.breath, 0.2)
        case .handOff: time(.handOff, 0.2)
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
        let radius: ArrivalTrack
        let turn: ArrivalTrack
        let rotation: ArrivalTrack
        let scale: ArrivalTrack
        let blur: ArrivalTrack
        let opacity: ArrivalTrack
        let float: ArrivalTrack
        let floatPhase: Double
        let glow: ArrivalTrack
        let sidePetal: Piece
        let darkFold: Piece
        let lightPetal: Piece
    }

    struct Piece: Sendable {
        let opacity: ArrivalTrack
        let scale: ArrivalTrack
        let slide: ArrivalTrack

        static let shown = Piece(opacity: ArrivalTrack(1), scale: ArrivalTrack(1), slide: ArrivalTrack(0))
    }

    static let notice: TimeInterval = 0.10

    static let left = Half(
        radius: ArrivalTrack(
            2.0, .at(.otherHalf, 0.26, 2.0, .hold), .at(.otherHalf, 0.52, 2.12, .standard), .at(.dock, 0, 1, .impact)),
        turn: ArrivalTrack(
            -42, .at(.otherHalf, 0.26, -42, .hold), .at(.otherHalf, 0.52, -47, .standard), .at(.dock, 0, 0, .impact)),
        rotation: ArrivalTrack(
            -6, .at(.otherHalf, notice - 0.04, -6, .hold), .at(.otherHalf, notice + 0.14, -19, .easeOut),
            .at(.otherHalf, 0.52, 4, .standard), .at(.dock, 0, 0, .standard)),
        scale: ArrivalTrack(0.92, .at(.comingTogether, 0, 0.92, .hold), .at(.dock, 0, 1, .standard)),
        blur: ArrivalTrack(0),
        opacity: ArrivalTrack(1),
        float: ArrivalTrack(
            0, .at(.oneHalf, 0.30, 0, .hold), .at(.oneHalf, 0.70, 1, .standard),
            .at(.otherHalf, 0.06, 1, .hold), .at(.otherHalf, 0.30, 0, .standard)),
        floatPhase: 0,
        glow: ArrivalTrack(
            0, .at(.oneHalf, 0, 0, .hold), .at(.oneHalf, 0.08, 0.30, .easeOut), .at(.oneHalf, 0.60, 0.12, .standard),
            .at(.comingTogether, 0, 0.12, .hold), .at(.dock, 0, 0.18, .standard)),
        sidePetal: Piece(
            opacity: ArrivalTrack(0, .at(.oneHalf, 0.22, 0, .hold), .at(.oneHalf, 0.28, 1, .easeOut)),
            scale: ArrivalTrack(
                0.3, .at(.oneHalf, 0.22, 0.3, .hold), .at(.oneHalf, 0.52, 1, .spring(bounce: 0.45)),
                .at(.otherHalf, notice, 1, .hold), .at(.otherHalf, notice + 0.05, 1.16, .easeOut),
                .at(.otherHalf, notice + 0.35, 1, .spring(bounce: 0.5))),
            slide: ArrivalTrack(
                -10, .at(.oneHalf, 0.22, -10, .hold), .at(.oneHalf, 0.52, 0, .spring(bounce: 0.3)),
                .at(.otherHalf, notice, 0, .hold), .at(.otherHalf, notice + 0.05, 4, .easeOut),
                .at(.otherHalf, notice + 0.35, 0, .spring(bounce: 0.5)))),
        darkFold: Piece(
            opacity: ArrivalTrack(0, .at(.oneHalf, 0, 0, .hold), .at(.oneHalf, 0.08, 1, .easeOut)),
            scale: ArrivalTrack(0.3, .at(.oneHalf, 0, 0.3, .hold), .at(.oneHalf, 0.34, 1, .spring(bounce: 0.2))),
            slide: ArrivalTrack(0)),
        lightPetal: Piece(
            opacity: ArrivalTrack(0, .at(.oneHalf, 0.08, 0, .hold), .at(.oneHalf, 0.2, 1, .easeOut)),
            scale: ArrivalTrack(0.7, .at(.oneHalf, 0.08, 0.7, .hold), .at(.oneHalf, 0.38, 1, .easeOut)),
            slide: ArrivalTrack(24, .at(.oneHalf, 0.08, 24, .hold), .at(.oneHalf, 0.38, 0, .easeOut)))
    )

    static let right = Half(
        radius: ArrivalTrack(
            5.0, .at(.otherHalf, 0, 5.0, .hold), .at(.comingTogether, 0, 4.7, .easeOut), .at(.dock, 0, 1, .impact)),
        turn: ArrivalTrack(
            -74, .at(.otherHalf, 0, -74, .hold), .at(.comingTogether, 0, -70, .easeOut), .at(.dock, 0, 0, .impact)),
        rotation: ArrivalTrack(
            -30, .at(.otherHalf, 0, -30, .hold), .at(.comingTogether, 0, -26, .easeOut), .at(.dock, 0, 0, .standard)),
        scale: ArrivalTrack(
            0.26, .at(.otherHalf, 0, 0.26, .hold), .at(.comingTogether, 0, 0.32, .easeOut),
            .at(.dock, 0, 1, .standard)),
        blur: ArrivalTrack(6, .at(.comingTogether, 0.05, 6, .hold), .at(.comingTogether, 0.6, 0, .standard)),
        opacity: ArrivalTrack(
            0, .at(.otherHalf, 0, 0, .hold), .at(.otherHalf, 0.4, 0.55, .easeOut),
            .at(.comingTogether, 0.05, 0.55, .hold), .at(.comingTogether, 0.5, 1, .standard)),
        float: ArrivalTrack(1, .at(.comingTogether, 0, 1, .hold), .at(.comingTogether, 0.2, 0, .standard)),
        floatPhase: 0.37,
        glow: ArrivalTrack(
            0, .at(.otherHalf, 0, 0, .hold), .at(.otherHalf, 0.3, 0.16, .easeOut),
            .at(.otherHalf, notice + 0.22, 0.16, .hold), .at(.otherHalf, notice + 0.3, 0.42, .easeOut),
            .at(.comingTogether, 0.1, 0.16, .standard), .at(.dock, 0, 0.18, .standard)),
        sidePetal: .shown,
        darkFold: .shown,
        lightPetal: .shown
    )

    static func half(_ side: PaeoniaMarkPaths.Half) -> Half { side == .left ? left : right }

    static let floatHeight: CGFloat = 1.2
    static let floatTilt: Double = 0.6
    static let floatPeriod: TimeInterval = 1.3
    static let halfGlowRadius: CGFloat = 0.45

    static let lightPetalLag: TimeInterval = 0.05
    static let sidePetalLag: TimeInterval = 0.09
    static let followThrough = ArrivalTrack(1, .at(.dock, -0.16, 1, .hold), .at(.dock, 0, 0, .standard))
    static let lightPetalTrailCap: CGFloat = 2.5
    static let sidePetalTrailCap: CGFloat = 6

    static let echoOffsets: [TimeInterval] = [0.016, 0.032, 0.048, 0.064]
    static let echoOpacity: [Double] = [0.22, 0.14, 0.08, 0.04]
    static let echoSpread: CGFloat = 10
    static let echoBlur: CGFloat = 0.25

    // MARK: Beat 4, dock

    static let inward = ArrivalTrack(
        0, .at(.dock, 0, 0, .hold), .at(.dock, 0.045, 3.5, .easeOut), .at(.dock, 0.4, 0, .spring(bounce: 0.35)))
    static let recoil = ArrivalTrack(
        0, .at(.dock, 0, 0, .hold), .at(.dock, 0.06, 1.6, .easeOut), .at(.dock, 0.42, 0, .spring(bounce: 0.25)))
    static let bloom = ArrivalTrack(
        0.18, .at(.dock, 0, 0.18, .hold), .at(.dock, 0.05, 0.38, .easeOut), .at(.breath, 0.35, 0.1, .standard),
        .at(.handOff, 0.35, 0, .standard))
    static let bloomRadius: CGFloat = 0.85
    static let ringRadius = ArrivalTrack(0.5, .at(.dock, 0, 0.5, .hold), .at(.dock, 0.55, 1.7, .easeOut))
    static let ringWidth = ArrivalTrack(5, .at(.dock, 0, 5, .hold), .at(.dock, 0.55, 2, .easeOut))
    static let ringOpacity = ArrivalTrack(
        0, .at(.dock, 0, 0, .hold), .at(.dock, 0.03, 0.34, .linear), .at(.dock, 0.5, 0, .easeOut))
    static let sweep = ArrivalTrack(0, .at(.dock, 0.04, 0, .hold), .at(.dock, 0.44, 1, .standard))
    static let sweepAngle = Angle.degrees(22)
    static let sweepWidth: CGFloat = 0.2
    static let sweepOpacity: Double = 0.55

    // MARK: Beat 5, breath

    static let breath = ArrivalTrack(
        1, .at(.breath, 0, 1, .hold), .at(.breath, 0.2, 1.035, .standard), .at(.handOff, 0, 1, .standard))

    // MARK: Beat 6, hand-off

    static let handOff = ArrivalTrack(
        0, .at(.handOff, 0, 0, .hold), ArrivalTrack.Key(time: handOffLanded, value: 1, ease: .standard))
    static let handOffBow: CGFloat = 0.1
    static let handOffFadeWithoutSlot = ArrivalTrack(0, .at(.handOff, 0, 0, .hold), .at(.handOff, 0.36, 1, .easeOut))
    static let handOffRiseWithoutSlot: CGFloat = 12

    // MARK: Petals

    static let shedPetals: [(half: PaeoniaMarkPaths.Half, time: TimeInterval)] = [
        (.right, time(.comingTogether, 0.24)), (.left, time(.comingTogether, 0.34)),
        (.right, time(.comingTogether, 0.42)), (.left, time(.comingTogether, 0.52)),
        (.right, time(.comingTogether, 0.60)),
    ]
    static let shedCarry: CGFloat = 0.35
    static let shedLifetime: TimeInterval = 0.75
    static let burstCount = 12
    static let burstLifetime: TimeInterval = 0.8
    static let burstReach: ClosedRange<CGFloat> = 0.7...1.15
    static let petalSize: ClosedRange<CGFloat> = 0.2...0.32
    static let petalDrag: Double = 4
    static let petalSink: CGFloat = 50
    static let petalSeed: UInt64 = 0x5EED_2A11

    // MARK: Haptics and sound

    static var haptics: [PaeoniaHapticCue] {
        let contact = start(of: .dock)
        return [
            .tap(at: time(.oneHalf, 0.02), intensity: 0.35, sharpness: 0.3),
            .tap(at: time(.otherHalf, notice), intensity: 0.25, sharpness: 0.5),
            .rise(over: time(.comingTogether, 0.05)...(contact - 0.12), peak: 0.45, sharpness: 0.2),
            .tap(at: contact, intensity: 0.9, sharpness: 0.35),
            .tap(at: contact + 0.16, intensity: 0.6, sharpness: 0.25),
            .tap(at: handOffLanded, intensity: 0.3, sharpness: 0.4),
        ]
    }

    /// Not picked by ear yet. `docs/game-audio.md` says how.
    static let contactSound = GameSound.heartbeat
    static let contactSoundLevel = GameSoundLevel.subtle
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
    case impact
    case spring(bounce: Double)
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
        case spring(Spring)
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
            let curve = Self.curve(key.ease, over: key.time - start)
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
            let elapsed = time - segment.start
            let progress = elapsed / (segment.end - segment.start)
            let change = segment.to - segment.from
            switch segment.curve {
            case .hold: return segment.from
            case .linear: return segment.from + change * progress
            case .bezier(let curve): return segment.from + change * curve.value(at: progress)
            case .spring(let spring): return segment.from + spring.value(target: change, time: elapsed)
            }
        }
        return value
    }

    private static func curve(_ ease: ArrivalEase, over duration: TimeInterval) -> Curve {
        switch ease {
        case .hold: .hold
        case .linear: .linear
        case .easeOut: bezier(0.23, 1, 0.32, 1)
        case .standard: bezier(0.65, 0, 0.35, 1)
        case .impact: bezier(0.38, 0, 0.65, 0.75)
        case .spring(let bounce):
            // SwiftUI's duration is perceptual; stretch it so the spring is at rest by the key.
            .spring(Spring(
                duration: max(duration, 0.001) / Spring(duration: 1, bounce: bounce).settlingDuration,
                bounce: bounce))
        }
    }

    private static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> Curve {
        .bezier(.bezier(startControlPoint: UnitPoint(x: x1, y: y1), endControlPoint: UnitPoint(x: x2, y: y2)))
    }
}
