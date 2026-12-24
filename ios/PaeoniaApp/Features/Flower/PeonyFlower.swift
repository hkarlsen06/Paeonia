import Foundation
import simd

/// One person's petals in a `PeonyFlower`.
nonisolated struct PeonyHalf: Equatable, Sendable {
    /// 0 is a closed bud. At 1 every petal but the innermost is open.
    var opening = 1.0
    /// How far the innermost petals have opened, which they do last.
    var heart = 1.0
    /// Share of the petals' full size.
    var size = 1.0
    /// 0 is pink and 1 is lavender.
    var lavender = 0.0
    /// 1 is asleep. The petals keep their color and lose most of their light.
    var dimming = 0.0
    /// 1 has no color left.
    var gray = 0.0

    func moved(toward other: PeonyHalf, by share: Double) -> PeonyHalf {
        PeonyHalf(
            opening: mix(opening, other.opening, share), heart: mix(heart, other.heart, share),
            size: mix(size, other.size, share), lavender: mix(lavender, other.lavender, share),
            dimming: mix(dimming, other.dimming, share), gray: mix(gray, other.gray, share))
    }
}

/// The couple's peony as it stands at one moment, for `PeonyView`. The arrival before the paywall
/// owns the petals' geometry and the shaders (`PaywallArrivalBloom.metal`), and this poses them.
nonisolated struct PeonyFlower: Equatable, Sendable {
    enum Arrangement: Sendable {
        /// The two of them have every other petal.
        case woven
        /// The first has the left side of the flower and the second has the right.
        case sides
    }

    /// How the flower is held, in degrees. At zero it faces the viewer.
    struct Stance: Equatable, Sendable {
        /// The top leans away.
        var lean = 15.0
        /// About the flower's own axis.
        var spin = -6.0
        /// To the side.
        var sway = 0.0
    }

    var first = PeonyHalf(lavender: 0)
    var second = PeonyHalf(lavender: 1)
    var arrangement = Arrangement.woven
    var stance = Stance()
    /// The stem, and the green leaves that hold the bud.
    var hasStem = false
    /// Share of the light behind the flower. It fades out well outside the petals, so a view that
    /// ends close to them shows its edge. At 0 only the flower is drawn.
    var glow = 1.0

    /// `share` can pass 1, for a flower that opens a little too far and settles.
    func moved(toward other: PeonyFlower, by share: Double) -> PeonyFlower {
        PeonyFlower(
            first: first.moved(toward: other.first, by: share), second: second.moved(toward: other.second, by: share),
            arrangement: other.arrangement,
            stance: Stance(
                lean: mix(stance.lean, other.stance.lean, share), spin: mix(stance.spin, other.stance.spin, share),
                sway: mix(stance.sway, other.stance.sway, share)),
            hasStem: other.hasStem, glow: mix(glow, other.glow, share))
    }
}

/// Where a flower stands, in its view's points.
nonisolated struct PeonyStage: Equatable, Sendable {
    var size: CGSize
    var center: CGPoint
    /// Points in one unit. An open flower is about 2.4 units across.
    var unit: CGFloat
}

// MARK: - Drawing

nonisolated extension PeonyFlower {
    static let petalCount = PaywallArrivalScore.petalCount

    /// Where a petal grows: 0 in the heart and 1 at the outermost.
    static func ring(of petal: Int) -> Double { Double(petal) / Double(petalCount - 1) }

    /// The same roll every time, so the couple's flower is always the same flower.
    static func roll(_ index: Int, _ draw: Double) -> Double {
        let noise = sin(Double(index) * 12.9898 + draw * 78.233 + 6.17) * 43_758.5453
        return noise - floor(noise)
    }

    /// The flower in the space of `stage`, ready for the renderer. `stir` can move a petal first.
    /// It gets the petal's number, counted from the heart.
    func bloom(
        on stage: PeonyStage, stir: (Int, inout PaywallArrivalBloom.Petal) -> Void = { _, _ in }
    ) -> PaywallArrivalBloom {
        let turned = turned
        var petals = (0..<Self.petalCount).map { index in
            var petal = petal(index, turned: turned)
            stir(index, &petal)
            return petal
        }
        if hasStem {
            petals += (0..<PeonyShape.sepalCount).map { sepal($0, turned: turned) }
            petals.append(stem(turned: turned))
        }
        // Soft edges blend over whatever is behind them, so those go last and nearest last. The
        // rest go nearest first, so hidden petals cost nothing.
        let sharp = petals.filter { !$0.isSoft }.sorted { $0.position.z > $1.position.z }
        let soft = petals.filter(\.isSoft).sorted { $0.position.z < $1.position.z }
        return PaywallArrivalBloom(scene: scene(on: stage), petals: sharp + soft, motes: [], isLitFromBehind: glow > 0)
    }

    /// Whether the second person has this petal, counted from the heart.
    func isSecond(_ petal: Int) -> Bool { secondShare(of: petal) > 0.5 }

    /// Between 0 and 1 where the sides meet, so the petals there open and grow together. Two
    /// neighbors that stand too differently cut through each other.
    private func secondShare(of petal: Int) -> Double {
        switch arrangement {
        case .woven:
            petal % 2 == 1 ? 1 : 0
        case .sides:
            min(max((cos((Double(petal) * PeonyShape.petalTurn + stance.spin) * .pi / 180) + 0.6) / 1.2, 0), 1)
        }
    }

    private var both: PeonyHalf { first.moved(toward: second, by: 0.5) }

    private var turned: simd_quatd {
        simd_quatd(angle: -stance.sway * .pi / 180, axis: [0, 0, 1])
            * simd_quatd(angle: -stance.lean * .pi / 180, axis: [1, 0, 0])
            * simd_quatd(angle: stance.spin * .pi / 180, axis: [0, 0, 1])
    }

    private func scene(on stage: PeonyStage) -> PaywallArrivalBloom.Scene {
        let both = both
        let light = (mix(0.16, 0.40, both.opening) + 0.22 * both.heart) * glow
        return .init(
            view: SIMD4(
                Float(stage.size.width), Float(stage.size.height), Float(stage.unit),
                Float(PaywallArrivalScore.cameraDistance)),
            stage: SIMD4(Float(stage.center.x), Float(stage.center.y), 0, 0),
            light: SIMD4(0, Float(light), Float(mix(1.4, 2.1, both.opening)), Float(both.heart)))
    }

    private func petal(_ index: Int, turned: simd_quatd) -> PaywallArrivalBloom.Petal {
        let roll = { (draw: Double) in Self.roll(index, draw) }
        let ring = Self.ring(of: index)
        let share = secondShare(of: index)
        let half = share > 0.5 ? second : first
        let open = mix(
            PeonyShape.openness(of: first, ring: ring), PeonyShape.openness(of: second, ring: ring), share)

        let size = mix(first.size, second.size, share)

        let azimuth = Double(index) * PeonyShape.petalTurn * .pi / 180
        let bloomed = PeonyShape.bloomed(ring: ring)
        let base = mix(0.045, 0.17, ring) * mix(0.3, bloomed.base, min(open, 1))
        let position = turned.act(
            SIMD3(cos(azimuth) * base, sin(azimuth) * base, mix(0.02, -0.30, ring)) * size)
        // Each petal turns a little about its own length, so it tucks under its neighbor.
        let tuck = simd_quatd(
            angle: mix(-16 * mix(0.6, 1, ring), bloomed.tuck, open) * .pi / 180, axis: [0, 1, 0])
        let rotation = turned * simd_quatd(angle: azimuth - .pi / 2, axis: [0, 0, 1]) * tuck

        let length = mix(0.36, 1.20, pow(ring, 0.8)) * mix(0.78, bloomed.length, open) * size
        let halfWidth = length * mix(0.52, 0.56, ring) * (0.92 + 0.16 * roll(9)) * mix(0.70, bloomed.width, open)
        // Lavender is the darker of the two, so its petals start a little paler.
        let tone = mix(0.34, 0.66, ring) + (roll(13) - 0.5) * 0.10 + half.lavender * 0.07
        let shelter = mix(1, 0.55, ring) * mix(0.9, 0.8, open)

        return PaywallArrivalBloom.Petal(
            position: SIMD4(SIMD3<Float>(position), 1),
            rotation: SIMD4<Float>(rotation.vector),
            shape: PeonyShape.petal(ring: ring, open: open, bloomed: bloomed, roll: roll),
            size: SIMD4(Float(length), Float(halfWidth), Float(roll(11)), Float(0.4 + 0.6 * roll(12))),
            look: SIMD4(Float(tone), 0, 1, Float(shelter)),
            fold: SIMD4(0, 0, 0, 1),
            tint: SIMD4(Float(half.lavender), 0, Float(half.dimming), Float(half.gray)))
    }

    /// The green leaves that hold the bud. They fold back as it opens.
    private func sepal(_ index: Int, turned: simd_quatd) -> PaywallArrivalBloom.Petal {
        let roll = { (draw: Double) in Self.roll(index + 400, draw) }
        let both = both
        let azimuth = (Double(index) / Double(PeonyShape.sepalCount) + roll(1) * 0.06) * 2 * .pi
        let open = min(1, both.opening * 1.3)
        // Longer on an open flower, so their tips still show round it.
        let length = mix(0.62, 0.86, roll(2)) * both.size * mix(1, 1.35, both.opening)
        let base = SIMD3(cos(azimuth) * 0.03, sin(azimuth) * 0.03, -0.37) * both.size
        return PaywallArrivalBloom.Petal(
            position: SIMD4(SIMD3<Float>(turned.act(base)), 1),
            rotation: SIMD4<Float>((turned * simd_quatd(angle: azimuth - .pi / 2, axis: [0, 0, 1])).vector),
            shape: PeonyShape.angles(tilt: mix(88, 110, open), curl: mix(-96, 30, open), cup: 0.5, ruffle: 0.3),
            size: SIMD4(Float(length), Float(length * 0.40), Float(roll(3)), 0),
            look: SIMD4(0.46, 0, 1, 0.4),
            fold: SIMD4(0, 0, 0, 1),
            tint: SIMD4(0, 1, Float(both.dimming), Float(both.gray)))
    }

    private func stem(turned: simd_quatd) -> PaywallArrivalBloom.Petal {
        let both = both
        let down = turned * simd_quatd(angle: .pi, axis: [1, 0, 0])
        // It bends toward the ground, and more under a flower that faces the viewer, or the flower
        // would hide it.
        let lean = stance.lean * .pi / 180
        let bend = mix(60, 28, min(stance.lean / 66, 1)) * .pi / 180
        // It is thin where it starts, so it starts inside the bud.
        let start = mix(0.25, -0.30, both.opening) * both.size
        // How far down and away one unit of it reaches.
        let fall = (sin(bend) * sin(lean) + (1 - cos(bend)) * cos(lean)) / bend
        let away = (sin(bend) * cos(lean) - (1 - cos(bend)) * sin(lean)) / bend
        // It grows softer along its length and ends just above the bottom of `CountdownFlower`.
        let drop = 1.46 + start * sin(lean)
        let length = drop / (fall - drop * away / PaywallArrivalScore.cameraDistance)
        return PaywallArrivalBloom.Petal(
            position: SIMD4(SIMD3<Float>(turned.act([0, 0, start])), 1),
            rotation: SIMD4<Float>(down.vector),
            shape: PeonyShape.angles(tilt: 0, curl: bend * 180 / .pi, cup: 1.4, ruffle: 0),
            size: SIMD4(Float(length), 0.05, 0.5, 0),
            look: SIMD4(0.36, 0.3, 1, 0),
            fold: SIMD4(0, 0, 0, 1),
            tint: SIMD4(0, 1, Float(both.dimming), Float(both.gray)))
    }
}

/// The petals' own numbers. Outside the heart the open ones start from the arrival's
/// (`PaywallArrivalBloom`), with less chance in the angles and calmer edges, so no two petals cut
/// through each other when the flower stands still.
private nonisolated enum PeonyShape {
    static let petalTurn = PaywallArrivalScore.petalTurn
    static let sepalCount = 5

    /// How far one petal is open. The outer ones go first.
    static func openness(of half: PeonyHalf, ring: Double) -> Double {
        let held = pow(max(half.opening, 0), mix(2.4, 0.85, ring)) * mix(0.55, 1, smooth(ring * 2.2))
        // The innermost stay curled round the middle, or the flower would have a hole in it.
        return mix(held, mix(0.36, 1, smooth(ring * 3)) * max(half.opening, 0), half.heart)
    }

    /// How an open petal stands. Tilt, curl and tuck are in degrees.
    struct Pose {
        var tilt, curl, cup, tuck: Double
        /// Shares of what the petal would have for its place in the flower.
        var width = 1.0, length = 1.0, base = 1.0, ruffle = 1.0

        func moved(toward other: Pose, by share: Double) -> Pose {
            Pose(
                tilt: mix(tilt, other.tilt, share), curl: mix(curl, other.curl, share),
                cup: mix(cup, other.cup, share), tuck: mix(tuck, other.tuck, share),
                width: mix(width, other.width, share), length: mix(length, other.length, share),
                base: mix(base, other.base, share), ruffle: mix(ruffle, other.ruffle, share))
        }
    }

    /// The petals of the heart, one pose for every tenth of the way out. The first close to a small
    /// ball, and the next lie round it like cups. They are narrow and stand well out from the axis,
    /// because a petal wider than the circle it stands on cuts through its neighbors.
    private static let heart = [
        Pose(tilt: 11, curl: -62, cup: 0.55, tuck: 0, width: 0.55, length: 1.20, base: 2.35, ruffle: 0.17),
        Pose(tilt: 46, curl: -88, cup: 0.80, tuck: 0, width: 0.51, length: 1.09, base: 2.50, ruffle: 0.06),
        Pose(tilt: 48, curl: 6, cup: 0.10, tuck: -6.6, width: 0.50, length: 0.80, base: 1.65, ruffle: 0.48),
        Pose(tilt: 54, curl: -17, cup: 0.33, tuck: -13, width: 0.63, length: 0.87, base: 0.82, ruffle: 0.27),
    ]

    static func bloomed(ring: Double) -> Pose {
        let place = ring * 10, inner = Int(place)
        guard inner < heart.count else { return outer(ring: ring) }
        let next = inner + 1 < heart.count ? heart[inner + 1] : outer(ring: Double(heart.count) / 10)
        return heart[inner].moved(toward: next, by: place - Double(inner))
    }

    private static func outer(ring: Double) -> Pose {
        Pose(
            tilt: mix(12, 84, pow(ring, 0.78)), curl: mix(-14, 10, pow(ring, 0.85)),
            cup: mix(0.95, 0.20, pow(ring, 0.6)), tuck: -16 * mix(0.6, 1, ring))
    }

    /// In the bud a petal bends all the way round, from the stem to the top, so together they
    /// close to a ball. It opens by unrolling.
    static func petal(ring: Double, open: Double, bloomed: Pose, roll: (Double) -> Double) -> SIMD4<Float> {
        let bud = (tilt: mix(66, 84, ring), curl: mix(-140, -152, ring))
        // The heart is too tight for chance.
        let chance = 0.2 * min(1, ring / 0.4)
        return angles(
            tilt: mix(bud.tilt, bloomed.tilt, open) + (roll(7) - 0.5) * mix(4, 9, ring) * chance,
            curl: mix(bud.curl, bloomed.curl, open) + (roll(8) - 0.5) * mix(6, 16, ring) * chance,
            cup: mix(0.62, bloomed.cup, open),
            ruffle: mix(0.35, 1, ring) * mix(0.25, 1, open) * mix(1, bloomed.ruffle, open) * 0.5)
    }

    static func angles(tilt: Double, curl: Double, cup: Double, ruffle: Double) -> SIMD4<Float> {
        SIMD4(Float(tilt * .pi / 180), Float(curl * .pi / 180), Float(cup), Float(ruffle))
    }
}

// MARK: - Numbers

private nonisolated func mix(_ from: Double, _ to: Double, _ share: Double) -> Double { from + (to - from) * share }

private nonisolated func smooth(_ share: Double) -> Double {
    let x = min(max(share, 0), 1)
    return x * x * (3 - 2 * x)
}
