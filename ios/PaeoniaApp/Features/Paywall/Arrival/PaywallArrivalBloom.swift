import Foundation
import simd
import SwiftUI

/// The peony at one moment, ready for `PaywallArrivalBloom.metal`. The layouts match the structs
/// there, so every field is four floats.
nonisolated struct PaywallArrivalBloom: Sendable {
    struct Petal: Sendable {
        /// Center in x, y and z toward the viewer, then size.
        var position: SIMD4<Float>
        var rotation: SIMD4<Float>
        /// Tilt from the flower's axis, curl along the petal, cup across it, ruffle.
        var shape: SIMD4<Float>
        /// Length, half width, seed, notch.
        var size: SIMD4<Float>
        /// Tone from deep to pale, edge softness, opacity, how sheltered it is by its neighbors.
        var look: SIMD4<Float>
        /// Mark piece, progress into it, swirl on the way in radians, whether it casts a shadow.
        var fold: SIMD4<Float>
        /// Shares of lavender and of green in place of pink, then how dim and how gray. Only the
        /// couple's own flower uses them (`PeonyFlower`).
        var tint: SIMD4<Float> = .zero

        var isSoft: Bool { look.y > 0.01 }
    }

    struct Mote: Sendable {
        /// Center, then radius.
        var position: SIMD4<Float>
        var color: SIMD4<Float>
    }

    struct Scene: Sendable {
        /// Width and height in points, points per unit, camera distance.
        var view: SIMD4<Float>
        /// Dock point in points. The rest is unused.
        var stage: SIMD4<Float>
        /// Wash, glow, glow radius, heart.
        var light: SIMD4<Float>
    }

    var scene: Scene
    var petals: [Petal]
    var motes: [Mote]
    /// Whether to draw the scene's light behind the petals.
    var isLitFromBehind = true
}

private typealias Score = PaywallArrivalScore

extension PaywallArrivalBloom {
    nonisolated init(at time: TimeInterval, on stage: ArrivalStage) {
        scene = Scene(
            view: SIMD4(
                Float(stage.size.width), Float(stage.size.height), Float(stage.unit), Float(Score.cameraDistance)),
            stage: SIMD4(Float(stage.dock.x), Float(stage.dock.y), 0, 0),
            light: SIMD4(
                Float(Score.wash(time)), Float(Score.glow(time)), Float(Score.glowRadius(time)),
                Float(Score.heart(time))))
        guard time < Score.markFormed + Score.handOffOverlap else {
            petals = []
            motes = Self.pollen(at: time)
            return
        }
        let flower = Flower(at: time)
        petals = (0..<Score.petalCount).map { Self.petal($0, at: time, in: flower) }
        // Sharp petals go first and nearest first, so hidden ones cost nothing. Soft edges blend
        // over whatever is behind them, so those go last and nearest last.
        let sharp = petals.filter { !$0.isSoft }.sorted { $0.position.z > $1.position.z }
        petals = sharp + petals.filter(\.isSoft).sorted { $0.position.z < $1.position.z }
        motes = Self.pollen(at: time)
    }
}

// MARK: - Petals

private nonisolated struct Flower {
    let rotation: simd_quatd
    let size: Double

    init(at time: TimeInterval) {
        rotation = simd_quatd(angle: -Score.flowerLean(time) * .pi / 180, axis: [1, 0, 0])
            * simd_quatd(angle: Score.flowerSpin(time) * .pi / 180, axis: [0, 0, 1])
        size = Score.flowerSize(time)
    }
}

/// Where a petal belongs in the flower, and how far it has come toward it.
private nonisolated struct Course {
    let position: SIMD3<Double>
    let rotation: simd_quatd
    /// 1 while it tumbles on its own and 0 once it sits in the flower.
    let free: Double
    let blur: Double

    init(
        ring: Double, azimuth: Double, stream: Int, roll: (Double) -> Double, at time: TimeInterval, in flower: Flower
    ) {
        // The heart arrives first and the rest wrap round it.
        let window = Score.lastLands - Score.firstSetsOff
        let length = mix(Score.flight.lowerBound, Score.flight.upperBound, roll(1))
        let setsOff = Score.firstSetsOff + (window - length) * pow(ring, 0.8) + (roll(2) - 0.5) * 0.12
        let flight = min(max((time - setsOff) / length, 0), 1)
        let landed = smooth(flight)

        let base = mix(0.045, 0.17, ring)
        let slot = flower.rotation.act(
            SIMD3(cos(azimuth) * base, sin(azimuth) * base, mix(0.02, -0.30, ring)) * flower.size)
        let slotRotation = flower.rotation * simd_quatd(angle: azimuth - .pi / 2, axis: [0, 0, 1])

        // Each stream follows one spiral, half a turn from the other, so they wind into a single
        // flower. A petal leaves its spiral for its own place only at the end.
        let start = Score.streamAngles[stream] + (roll(3) - 0.5) * 2 * Score.streamFan
        let angle = (start + Score.streamTurn * pow(landed, 0.9)) * .pi / 180
        let reach = mix(Score.streamReach.lowerBound, Score.streamReach.upperBound, roll(4))
        let radius = mix(reach, Score.streamEye, pow(landed, 0.72))
        let depth = mix(Score.streamDepth.lowerBound, Score.streamDepth.upperBound, roll(5))
        let along = SIMD3(
            cos(angle) * radius, sin(angle) * radius * Score.streamFlatness,
            depth * (1 - landed) + sin(angle) * radius * Score.streamSlope)

        position = simd_mix(along, slot, SIMD3(repeating: smooth((flight - 0.45) / 0.55)))
        free = 1 - smooth((flight - 0.45) / 0.55)
        rotation = simd_slerp(slotRotation, Self.tumble(roll, at: time), free)
        blur = min(max(abs(position.z) - 0.8, 0) * 0.30, 0.75) * min(1, (1 - landed) * 3)
    }

    private static func tumble(_ roll: (Double) -> Double, at time: TimeInterval) -> simd_quatd {
        let axis = simd_normalize(SIMD3(roll(20) - 0.5, roll(21) - 0.5, (roll(22) - 0.5) * 0.7) + [0.001, 0, 0])
        let speed = mix(1.3, 2.5, roll(23)) * (roll(24) < 0.5 ? -1 : 1)
        return simd_quatd(angle: roll(25) * 2 * .pi, axis: [0, 0, 1])
            * simd_quatd(angle: roll(26) * 2 * .pi + speed * time, axis: axis)
    }
}

private nonisolated extension PaywallArrivalBloom {
    static func petal(_ index: Int, at time: TimeInterval, in flower: Flower) -> Petal {
        let roll = { (draw: Double) in dice(index, draw) }
        // 0 in the heart and 1 at the outermost petal.
        let ring = Double(index) / Double(Score.petalCount - 1)
        let azimuth = Double(index) * Score.petalTurn * .pi / 180
        let stream = index % 2
        let course = Course(ring: ring, azimuth: azimuth, stream: stream, roll: roll, at: time, in: flower)
        let free = course.free
        let open = settle((time - Score.openStarts - Score.openSpread * (1 - ring)) / Score.openLength)

        let length = mix(mix(0.36, 1.20, pow(ring, 0.8)) * mix(0.62, 1, open), mix(0.42, 0.66, roll(14)), free)
            * flower.size
        let halfWidth = length * mix(0.52, 0.56, ring) * (0.92 + 0.16 * roll(9))
        // Each partner's stream keeps its own shade until the two are one flower.
        let tint = (stream == 0 ? -1 : 1) * mix(0.05, 0.17, free)
        let tone = mix(0.34, 0.66, ring) + tint + (roll(13) - 0.5) * 0.10
        let shelter = (1 - free) * mix(1, 0.55, ring) * mix(1, 0.8, open)

        let foldStart = PaywallArrivalBeat.fold.start + Score.foldSpread * (0.8 * (1 - ring) + 0.2 * roll(10))
        let fold = standard((time - foldStart) / Score.foldLength)

        return Petal(
            position: SIMD4(SIMD3<Float>(course.position), 1),
            rotation: SIMD4<Float>(course.rotation.vector),
            shape: shape(ring: ring, open: open, free: free, roll: roll),
            size: SIMD4(
                Float(length), Float(halfWidth), Float(roll(11)), Float((0.4 + 0.6 * roll(12)) * (1 - 0.8 * free))),
            look: SIMD4(Float(tone), Float(course.blur), Float(Score.petalsShow(time)), Float(shelter)),
            fold: SIMD4(
                Float(piece(near: azimuth)), Float(fold), Float(Score.foldSwirl * .pi / 180),
                course.blur > 0.05 ? 0 : 1))
    }

    /// Cupped upright in the bud, laid open in bloom, and loosely curled in the air.
    static func shape(ring: Double, open: Double, free: Double, roll: (Double) -> Double) -> SIMD4<Float> {
        let bud = (tilt: mix(8, 26, ring), curl: mix(-24, -58, ring))
        let bloomed = (tilt: mix(12, 84, pow(ring, 0.78)), curl: mix(-34, 10, pow(ring, 0.85)))
        let loose = (tilt: 48.0, curl: 74.0)
        let tilt = mix(mix(bud.tilt, bloomed.tilt, open), loose.tilt, free) + (roll(7) - 0.5) * mix(4, 9, ring)
        let curl = mix(mix(bud.curl, bloomed.curl, open), loose.curl, free) + (roll(8) - 0.5) * mix(6, 16, ring)
        let cup = mix(mix(0.95, 0.20, pow(ring, 0.6)), 0.55, free)
        let ruffle = mix(0.35, 1, ring) * mix(0.6, 1, open)
        return SIMD4(Float(tilt * .pi / 180), Float(curl * .pi / 180), Float(cup), Float(ruffle))
    }

    /// The mark piece a petal folds into: the one its side of the flower faces, so no petal
    /// crosses the middle. Every piece gets petals from both streams.
    static func piece(near azimuth: Double) -> Int {
        let turned = azimuth.truncatingRemainder(dividingBy: 2 * .pi)
        return PaywallArrivalMarkGrid.pieceAngles.indices.min { lhs, rhs in
            distance(turned, PaywallArrivalMarkGrid.pieceAngles[lhs])
                < distance(turned, PaywallArrivalMarkGrid.pieceAngles[rhs])
        } ?? 0
    }

    static func distance(_ lhs: Double, _ rhs: Double) -> Double {
        abs(atan2(sin(lhs - rhs), cos(lhs - rhs)))
    }
}

// MARK: - Pollen

private nonisolated extension PaywallArrivalBloom {
    static func pollen(at time: TimeInterval) -> [Mote] {
        (0..<Score.pollenCount).compactMap { index in
            let roll = { (draw: Double) in dice(index + 900, draw) }
            let age = time - Score.pollenRises - roll(1) * Score.pollenSpread
            let life = mix(Score.pollenLife.lowerBound, Score.pollenLife.upperBound, roll(2))
            guard age > 0, age < life else { return nil }
            let angle = roll(3) * 2 * .pi + age * 0.5
            let glide = 1 - exp(-2.2 * age)
            let radius = 0.15 + mix(0.7, 1.75, sqrt(roll(4))) * glide
            let depth = mix(0.2, 2.2, roll(5)) * glide
            let share = age / life
            let shine = min(1, share * 6) * pow(1 - share, 1.5) * (0.75 + 0.25 * sin(age * 7 + roll(6) * 6))
            let isNear = roll(7) > 0.82
            let size = isNear ? mix(0.05, 0.085, roll(8)) : mix(0.012, 0.030, roll(8))
            let strength = shine * (isNear ? 0.16 : 0.85)
            return Mote(
                position: SIMD4(
                    Float(cos(angle) * radius), Float(sin(angle) * radius + 0.22 * age), Float(depth), Float(size)),
                color: SIMD4(1, Float(mix(0.74, 0.88, roll(9))), Float(mix(0.70, 0.90, roll(10))), Float(strength)))
        }
    }
}

// MARK: - Numbers

/// The same roll every time, so every run of the piece is the same.
private nonisolated func dice(_ index: Int, _ draw: Double) -> Double {
    let noise = sin(Double(index) * 12.9898 + draw * 78.233 + 6.17) * 43_758.5453
    return noise - floor(noise)
}

private nonisolated func mix(_ from: Double, _ to: Double, _ share: Double) -> Double { from + (to - from) * share }

private nonisolated func smooth(_ share: Double) -> Double {
    let x = min(max(share, 0), 1)
    return x * x * x * (x * (x * 6 - 15) + 10)
}

private nonisolated func standard(_ share: Double) -> Double { ArrivalEase.standard.value(at: min(max(share, 0), 1)) }

private nonisolated func settle(_ share: Double) -> Double { ArrivalEase.settle.value(at: min(max(share, 0), 1)) }
