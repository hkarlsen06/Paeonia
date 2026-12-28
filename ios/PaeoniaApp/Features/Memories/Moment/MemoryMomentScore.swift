import SwiftUI

/// When everything in a moment happens, in seconds after the form starts to leave.
nonisolated struct MemoryMomentScore {
    enum What {
        /// The screen's own photo, or its words, take over from what the moment drew.
        case arrival
        case end
    }

    struct Beat {
        let at: TimeInterval
        let what: What
    }

    let beats: [Beat]
    let haptics: [PaeoniaHapticCue]

    init(style: MemoryMomentStyle, reduceMotion: Bool) {
        guard !reduceMotion else {
            beats = [Beat(at: 0.42, what: .arrival), Beat(at: 1, what: .end)]
            haptics = [.tap(at: 0.50, intensity: 0.55, sharpness: 0.25)]
            return
        }
        let leaving = PaeoniaHapticCue.tap(at: 0, intensity: 0.35, sharpness: 0.5)
        switch style {
        case .develop:
            beats = [Beat(at: Develop.span.upperBound, what: .arrival), Beat(at: 1.8, what: .end)]
            // Two soft beats, as the two colors meet.
            haptics = [
                leaving,
                .tap(at: Develop.meet, intensity: 0.5, sharpness: 0.1),
                .tap(at: Develop.meet + 0.17, intensity: 0.7, sharpness: 0.1),
            ]
        case .print:
            beats = [
                Beat(at: Print.grow.upperBound, what: .arrival), Beat(at: Print.leave.upperBound + 0.02, what: .end),
            ]
            haptics = [leaving, .tap(at: Print.contact, intensity: 0.7, sharpness: 0.2)]
        case .page:
            beats = [Beat(at: Page.turn.upperBound, what: .end)]
            haptics = [
                leaving,
                .rise(over: 0.05...0.55, peak: 0.16, sharpness: 0.35),
                .tap(at: 0.82, intensity: 0.55, sharpness: 0.15),
            ]
        }
    }

    enum Develop {
        static let span = 0.10...1.48
        /// Words are up a little sooner than a photo, so they can be read.
        static let words = 0.10...1.30
        static let meet = 0.80
    }

    enum Print {
        static let rise = 0.0...0.48
        static let fall = 0.44...0.84
        static let contact = 0.80
        static let grow = 0.96...1.38
        /// The bar and the dots come back over the photo.
        static let leave = 1.42...1.56
    }

    enum Page {
        static let turn = 0.0...1.12
    }

    /// How far `time` is through `span`, on `curve`.
    static func share(
        _ time: TimeInterval, of span: ClosedRange<TimeInterval>, _ curve: UnitCurve = .linear
    ) -> CGFloat {
        let progress = (time - span.lowerBound) / (span.upperBound - span.lowerBound)
        return CGFloat(curve.value(at: min(max(progress, 0), 1)))
    }

    static func mix(_ from: CGFloat, _ to: CGFloat, _ share: CGFloat) -> CGFloat { from + (to - from) * share }

    static func mix(_ from: CGPoint, _ to: CGPoint, _ share: CGFloat) -> CGPoint {
        CGPoint(x: mix(from.x, to.x, share), y: mix(from.y, to.y, share))
    }

    static func mix(_ from: CGSize, _ to: CGSize, _ share: CGFloat) -> CGSize {
        CGSize(width: mix(from.width, to.width, share), height: mix(from.height, to.height, share))
    }
}
