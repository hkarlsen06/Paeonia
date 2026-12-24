import SwiftUI

nonisolated enum PaywallArrivalPhase: Equatable, Sendable {
    case playing
    case handingOff
    case landed

    static func at(_ time: TimeInterval) -> PaywallArrivalPhase {
        if time < PaywallArrivalScore.paywallEnters { return .playing }
        return time < PaywallArrivalScore.end ? .handingOff : .landed
    }
}

nonisolated enum PaywallArrivalEvent: Equatable, Sendable {
    case handOff
    case land

    static var schedule: [(time: TimeInterval, event: PaywallArrivalEvent)] {
        [
            (PaywallArrivalScore.paywallEnters, .handOff),
            (PaywallArrivalScore.end, .land),
        ]
    }
}

/// The space the piece plays in, in the overlay's coordinates, which fill the window.
nonisolated struct PaywallArrivalGeometry: Equatable, Sendable {
    var size: CGSize
    /// The system's side margins, which the paywall's column sits inside.
    var margins: EdgeInsets
    /// Nil until the paywall header lays out.
    var headerSlot: CGRect?
}

nonisolated struct ArrivalStage: Equatable, Sendable {
    let size: CGSize
    let dock: CGPoint
    /// Points in one unit of `PaywallArrivalScore`.
    let unit: CGFloat

    init(_ geometry: PaywallArrivalGeometry) {
        size = geometry.size
        let margins = geometry.margins.leading + geometry.margins.trailing
        let column = min(size.width - margins, PaeoniaSpacing.focusedContentWidth)
        let width = min(max(column, 0) * PaywallArrivalScore.markWidthOfColumn, PaywallArrivalScore.markMaxWidth)
        unit = width / PaywallArrivalScore.markWidth
        dock = CGPoint(x: size.width / 2, y: size.height * PaywallArrivalScore.dockHeight)
    }
}

private typealias Score = PaywallArrivalScore

nonisolated enum PaywallArrivalTimeline {
    /// The drawn mark, which covers the folded petals and flies to the header. From
    /// `handOffLanded` on, with a header slot, it is `.fitting(slot)` exactly, which is what the
    /// header draws, so the cut to the header's own mark shows no change.
    static func mark(at time: TimeInterval, in geometry: PaywallArrivalGeometry) -> PaeoniaMarkPose? {
        guard time >= Score.markFormed else { return nil }
        let stage = ArrivalStage(geometry)
        let scale = stage.unit * Score.markWidth / PaeoniaMarkPaths.bounds.width
        guard let slot = geometry.headerSlot else {
            let fade = Score.handOffFadeWithoutSlot(time)
            let rise = fade * Score.handOffRiseWithoutSlot * stage.unit
            return PaeoniaMarkPose(
                center: CGPoint(x: stage.dock.x, y: stage.dock.y - rise), scale: scale, opacity: 1 - fade)
        }
        if time >= Score.handOffLanded { return .fitting(slot) }
        let progress = Score.handOff(time)
        let rest = 1 - progress
        let target = CGPoint(x: slot.midX, y: slot.midY)
        let targetScale = slot.width / PaeoniaMarkPaths.bounds.width
        let bow = Score.handOffBow
        let control = CGPoint(
            x: (stage.dock.x + target.x) / 2 - (target.y - stage.dock.y) * bow,
            y: (stage.dock.y + target.y) / 2 + (target.x - stage.dock.x) * bow)
        return PaeoniaMarkPose(
            center: CGPoint(
                x: rest * rest * stage.dock.x + 2 * rest * progress * control.x + progress * progress * target.x,
                y: rest * rest * stage.dock.y + 2 * rest * progress * control.y + progress * progress * target.y),
            scale: scale > 0 && targetScale > 0
                ? scale * pow(targetScale / scale, progress) : scale + (targetScale - scale) * progress)
    }
}
