import Foundation

/// The couple's own flower between bud and bloom: your petals in pink, your partner's in lavender.
nonisolated extension PeonyFlower {
    static let bud = grown(opening: 0, heart: 0)
    static let open = grown(opening: 1, heart: 1)

    /// It turns to face the viewer early on, before the petals open far enough to be seen edge-on.
    /// `heart` is the middle, which opens on the day itself.
    static func grown(opening: Double, heart: Double) -> PeonyFlower {
        let half = PeonyHalf(
            opening: opening, heart: heart, size: mix(mix(1.30, 0.97, opening), 0.985, heart))
        var partners = half
        // Not all the way to lavender, so the two colors still belong to one flower.
        partners.lavender = 0.72
        return PeonyFlower(
            first: half, second: partners,
            stance: Stance(
                lean: mix(mix(66, 24, smooth((opening - 0.17) / 0.25)), 15, heart),
                spin: mix(mix(-70, -14, opening), -6, heart),
                sway: mix(9, 0, opening)),
            hasStem: true)
    }

    /// How far the flower has opened with `days` left. It opens a little more each day than the
    /// day before, so a date far off is a bud, and the last two weeks show from one day to the next.
    static func opening(daysLeft days: Int) -> Double {
        1 / (1 + Double(max(days, 0)) / 13)
    }

    init(daysLeft days: Int) {
        self = .grown(opening: Self.opening(daysLeft: days), heart: days <= 0 ? 1 : 0)
    }
}

private nonisolated func mix(_ from: Double, _ to: Double, _ share: Double) -> Double { from + (to - from) * share }

private nonisolated func smooth(_ x: Double) -> Double {
    let clamped = min(max(x, 0), 1)
    return clamped * clamped * (3 - 2 * clamped)
}
