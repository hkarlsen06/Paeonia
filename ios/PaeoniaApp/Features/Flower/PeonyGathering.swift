import Foundation
import simd
import SwiftUI

/// The first answers a couple shares, becoming their flower. The person's own petals come from
/// the lower left and the partner's from the upper right. They wind round each other, close into
/// one flower, and it opens. Times are seconds from the first frame.
nonisolated enum PeonyGathering {
    /// The flower stands still from here on. Its pollen is gone a little later.
    static let settles: TimeInterval = 3.5
    static let end: TimeInterval = 4.7
    /// The words come in while the flower opens.
    static let wordsEnter: TimeInterval = 2.35

    private static let firstSetsOff: TimeInterval = -0.35
    private static let lastLands: TimeInterval = 2.45
    private static let flight: ClosedRange<TimeInterval> = 1.45...1.95
    private static let opens: ClosedRange<TimeInterval> = 1.55...3.2
    private static let heartOpens: ClosedRange<TimeInterval> = 1.95...settles
    private static let pollenRises: TimeInterval = 2.5

    static func bloom(at time: TimeInterval, on stage: PeonyStage) -> PaywallArrivalBloom {
        var flower = PeonyFlower.grown(
            opening: mix(0.32, 1, ArrivalEase.settle.value(at: share(of: time, in: opens))),
            heart: ArrivalEase.settle.value(at: share(of: time, in: heartOpens)))
        flower.hasStem = false
        flower.glow = smooth(share(of: time, in: 0.6...2.4))
        var bloom = flower.bloom(on: stage) { index, petal in
            petal = flying(petal, index: index, at: time, on: stage)
        }
        bloom.motes = PeonyPollen.motes(at: time - pollenRises)
        return bloom
    }

    /// The petal on its way to its place in the flower, or in it once it has landed.
    private static func flying(
        _ petal: PaywallArrivalBloom.Petal, index: Int, at time: TimeInterval, on stage: PeonyStage
    ) -> PaywallArrivalBloom.Petal {
        let roll = { (draw: Double) in PeonyFlower.roll(index, draw) }
        // The heart arrives first and the rest wrap round it.
        let ring = Double(index) / Double(PaywallArrivalScore.petalCount - 1)
        let length = mix(flight.lowerBound, flight.upperBound, roll(1))
        let setsOff = firstSetsOff + (lastLands - firstSetsOff - length) * pow(ring, 0.8) + (roll(2) - 0.5) * 0.12
        let progress = share(of: time, in: setsOff...(setsOff + length))
        guard progress < 1 else { return petal }

        // Each stream follows one spiral, half a turn from the other. A petal leaves its spiral
        // for its own place only at the end.
        let landed = smooth(progress)
        let free = 1 - smooth((progress - 0.45) / 0.55)
        let start = PaywallArrivalScore.streamAngles[index % 2] + (roll(3) - 0.5) * 2 * PaywallArrivalScore.streamFan
        let angle = (start + 250 * pow(landed, 0.9)) * .pi / 180
        // On a wide screen the edge is further away than the arrival's reach.
        let reach = max(PaywallArrivalScore.streamReach.lowerBound, edge(at: start, on: stage) + 0.7) + 0.8 * roll(4)
        let radius = mix(reach, 0.45, pow(landed, 0.72))
        let depth = mix(-1.6, 1.7, roll(5)) * (1 - landed)
        let along = SIMD3(
            cos(angle) * radius, sin(angle) * radius * 0.95, depth - sin(angle) * radius * 0.35)
        let slot = SIMD3<Double>(Double(petal.position.x), Double(petal.position.y), Double(petal.position.z))
        let position = simd_mix(slot, along, SIMD3(repeating: free))

        let axis = simd_normalize(SIMD3(roll(20) - 0.5, roll(21) - 0.5, (roll(22) - 0.5) * 0.7) + [0.001, 0, 0])
        let speed = mix(0.9, 1.8, roll(23)) * (roll(24) < 0.5 ? -1 : 1)
        let tumble = simd_quatf(simd_quatd(angle: roll(25) * 2 * .pi, axis: [0, 0, 1])
            * simd_quatd(angle: roll(26) * 2 * .pi + speed * time, axis: axis))
        let loose = SIMD4<Float>(0.84, 1.29, 0.55, 0.6)
        let looseLength = Float(mix(0.42, 0.66, roll(14)))
        let share = Float(free)

        var petal = petal
        petal.position = SIMD4(SIMD3<Float>(position), 1)
        petal.rotation = simd_slerp(simd_quatf(vector: petal.rotation), tumble, share).vector
        petal.shape = simd_mix(petal.shape, loose, SIMD4(repeating: share))
        petal.size.x += (looseLength - petal.size.x) * share
        petal.size.y += (looseLength * 0.52 - petal.size.y) * share
        // Petals close to the viewer are out of focus.
        petal.look.y = Float(min(max(position.z - 0.8, 0) * 0.30, 0.75) * min(1, (1 - landed) * 3))
        petal.look.z = Float(smooth(time / 0.4))
        petal.look.w *= 1 - share
        // The colors are full in the air and meet halfway in the flower.
        petal.tint.x += (index % 2 == 1 ? 0.2 : 0) * share
        petal.fold.w = petal.look.y > 0.05 ? 0 : 1
        return petal
    }

    /// How far the edge of the screen is from the flower along a stream, in units of the flower.
    private static func edge(at angle: Double, on stage: PeonyStage) -> Double {
        let across = cos(angle * .pi / 180), up = sin(angle * .pi / 180) * 0.95
        let sideways = across > 0 ? stage.size.width - stage.center.x : stage.center.x
        let upright = up > 0 ? stage.center.y : stage.size.height - stage.center.y
        return min(sideways / max(abs(across), 0.01), upright / max(abs(up), 0.01)) / stage.unit
    }
}

/// The gold dust that rises once when the flower opens all the way. It is the arrival's own.
nonisolated enum PeonyPollen {
    static let life: TimeInterval = PaywallArrivalScore.pollenSpread + PaywallArrivalScore.pollenLife.upperBound

    private static let stage = ArrivalStage(PaywallArrivalGeometry(size: CGSize(width: 1, height: 1), margins: .init()))

    static func motes(at age: TimeInterval) -> [PaywallArrivalBloom.Mote] {
        guard age > 0, age < life else { return [] }
        return PaywallArrivalBloom(at: PaywallArrivalScore.pollenRises + age, on: stage).motes
    }
}

// MARK: - Numbers

private nonisolated func share(of time: TimeInterval, in span: ClosedRange<TimeInterval>) -> Double {
    min(max((time - span.lowerBound) / (span.upperBound - span.lowerBound), 0), 1)
}

private nonisolated func mix(_ from: Double, _ to: Double, _ share: Double) -> Double { from + (to - from) * share }

private nonisolated func smooth(_ share: Double) -> Double {
    let x = min(max(share, 0), 1)
    return x * x * x * (x * (x * 6 - 15) + 10)
}

private nonisolated extension simd_quatf {
    init(_ rotation: simd_quatd) { self.init(vector: SIMD4<Float>(rotation.vector)) }
}
