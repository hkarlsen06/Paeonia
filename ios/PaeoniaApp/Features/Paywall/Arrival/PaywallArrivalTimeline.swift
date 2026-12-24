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
    var landing: PaywallArrivalLanding?
}

/// What waits in the paywall header, and where.
nonisolated enum PaywallArrivalLanding: Equatable, Sendable {
    case mark(CGRect)
    case canvas(CGRect)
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

    /// Points in one SVG unit of the mark at the dock.
    var markScale: CGFloat { unit * PaywallArrivalScore.markWidth / PaeoniaMarkPaths.bounds.width }
}

private typealias Score = PaywallArrivalScore

nonisolated enum PaywallArrivalTimeline {
    /// The drawn mark, which covers the folded petals and flies to the header. From
    /// `handOffLanded` on, over a header with a mark, it is `.fitting(slot)` exactly, which is
    /// what the header draws, so the cut to the header's own mark shows no change.
    /// Nil once it unfolds into a canvas, which `PaywallArrivalUnfolding` draws.
    static func mark(at time: TimeInterval, in geometry: PaywallArrivalGeometry) -> PaeoniaMarkPose? {
        guard time >= Score.markFormed else { return nil }
        let stage = ArrivalStage(geometry)
        switch geometry.landing {
        case let .mark(slot):
            return time >= Score.handOffLanded
                ? .fitting(slot) : flight(to: slot, progress: Score.handOff(time), on: stage)
        case let .canvas(sheet):
            return time < Score.unfoldStarts ? canvasFlight(to: sheet, at: time, on: stage) : nil
        case nil:
            let fade = Score.handOffFadeWithoutSlot(time)
            let rise = fade * Score.handOffRiseWithoutSlot * stage.unit
            return PaeoniaMarkPose(
                center: CGPoint(x: stage.dock.x, y: stage.dock.y - rise), scale: stage.markScale, opacity: 1 - fade)
        }
    }

    static func canvasFlight(to sheet: CGRect, at time: TimeInterval, on stage: ArrivalStage) -> PaeoniaMarkPose {
        let width = sheet.width * Score.markWidthOfCanvas
        return flight(
            to: CGRect(x: sheet.midX - width / 2, y: sheet.midY, width: width, height: 0),
            progress: Score.toCanvas(time), on: stage)
    }

    private static func flight(to slot: CGRect, progress: Double, on stage: ArrivalStage) -> PaeoniaMarkPose {
        let scale = stage.markScale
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
