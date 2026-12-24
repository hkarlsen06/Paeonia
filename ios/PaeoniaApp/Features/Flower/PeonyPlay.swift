import Foundation

/// How the couple's own flower moves on a screen. Every play ends with it standing still, so it
/// costs nothing while a person reads the words under it.
nonisolated enum PeonyPlay: PeonyMotion {
    /// Nothing shows yet.
    case waiting
    case still(PeonyFlower)
    case turning(PeonyTurn)
    case gathering(since: Date)

    /// The flower it stands as in the end.
    var destination: PeonyFlower? {
        switch self {
        case let .still(flower): flower
        case let .turning(turn): turn.to
        case .waiting, .gathering: nil
        }
    }

    func isMoving(at now: Date) -> Bool {
        switch self {
        case .waiting, .still: false
        case let .turning(turn): turn.isMoving(at: now)
        case let .gathering(since): now.timeIntervalSince(since) < PeonyGathering.end
        }
    }

    func bloom(at now: Date, on stage: PeonyStage) -> PaywallArrivalBloom {
        switch self {
        case .waiting:
            var bloom = PeonyFlower(glow: 0).bloom(on: stage)
            bloom.petals = []
            return bloom
        case let .still(flower): return flower.bloom(on: stage)
        case let .turning(turn): return turn.bloom(at: now, on: stage)
        case let .gathering(since): return PeonyGathering.bloom(at: now.timeIntervalSince(since), on: stage)
        }
    }
}

/// The flower opening or closing from one stage to another.
nonisolated struct PeonyTurn: PeonyMotion {
    let from: PeonyFlower
    let to: PeonyFlower
    let since: Date
    let length: TimeInterval

    /// The heart opens on the day itself, and only then pollen rises.
    private var opensHeart: Bool { to.first.heart > from.first.heart }

    func isMoving(at now: Date) -> Bool {
        now.timeIntervalSince(since) < length + (opensHeart ? PeonyPollen.life : 0)
    }

    func bloom(at now: Date, on stage: PeonyStage) -> PaywallArrivalBloom {
        let time = now.timeIntervalSince(since)
        let share = ArrivalEase.settle.value(at: min(max(time / length, 0), 1))
        var bloom = from.moved(toward: to, by: share).bloom(on: stage)
        if opensHeart { bloom.motes = PeonyPollen.motes(at: time - length * 0.5) }
        return bloom
    }
}
