import SwiftUI

/// Carries the question and the user's answer from the answer screen to their places in
/// the chat as one screen fades into the other. The chat is a UIKit table, which
/// `matchedGeometryEffect` can't reach into, so each part on both screens reports where
/// it sits, and when the move starts each copy is drawn at the other's place and travels
/// to its own. The answer screen's copy fades out with its screen and the chat's copy
/// fades in with the chat, so the text and the photo seem to move into the bubbles.
@MainActor
@Observable
final class DailyRevealMorph {
    enum Part: Hashable {
        case question
        case answerText
        case answerPhoto
    }

    enum Side {
        case answerScreen
        case chat
    }

    enum Phase: Comparable {
        /// The chat is laid out under the answer screen, still hidden, so its parts can say
        /// where they are.
        case measuring
        /// Each chat part is drawn where its answer screen copy is, ready to move.
        case placed
        case moving
        case landed
    }

    /// Where a part is on screen. Text carries its font size, so it scales by the change
    /// in type size and its letters keep their shape.
    struct Placement: Equatable {
        var frame: CGRect
        var fontSize: CGFloat?
    }

    static let animation = PaeoniaMotion.stateChange
    static let duration: Duration = .seconds(PaeoniaMotion.motionDefault)

    private(set) var phase = Phase.measuring
    /// Each part that is on both screens, with its place on each, fixed when it moves.
    private(set) var placements: [Part: [Side: Placement]] = [:]
    @ObservationIgnored private var measured: [Part: [Side: Placement]] = [:]

    var hasLanded: Bool { phase == .landed }

    func measure(_ placement: Placement, of part: Part, on side: Side) {
        guard phase == .measuring else { return }
        measured[part, default: [:]][side] = placement
    }

    /// Waits for the hidden chat to settle, then moves the parts and lands.
    func play() async {
        await waitForChatToSettle()
        guard !Task.isCancelled else { return }
        placements = measured.filter { $0.value.count == 2 }
        phase = .placed
        // Two frames, so the chat's copies are drawn at the answer screen's places
        // before the chat fades in.
        try? await Task.sleep(for: .milliseconds(34))
        phase = .moving
        try? await Task.sleep(for: Self.duration)
        phase = .landed
    }

    /// The chat scrolls to the day as it first lays out, so its parts are read once
    /// they report the same place twice, or after four frames.
    private func waitForChatToSettle() async {
        var last: [Part: Placement] = [:]
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(16))
            let current = measured.compactMapValues { $0[.chat] }
            if !current.isEmpty, current == last { return }
            last = current
        }
    }

    /// How far a copy is toward the other screen's place: 0 at its own, 1 at the other.
    fileprivate func progress(on side: Side) -> CGFloat {
        switch (side, phase) {
        case (.answerScreen, .moving), (.answerScreen, .landed), (.chat, .placed): 1
        default: 0
        }
    }
}

extension DailyRevealMorph {
    struct Link {
        let morph: DailyRevealMorph
        let side: Side
    }
}

extension EnvironmentValues {
    /// Set on the answer screen and the chat rows that take part in a reveal's morph.
    @Entry var dailyRevealMorph: DailyRevealMorph.Link?
    /// The morph the partner's revealing answer waits for before it plays.
    @Entry var dailyRevealHold: DailyRevealMorph?
}

extension View {
    /// Marks this view as one of the parts that move between the answer screen and the
    /// chat. Does nothing outside a reveal's morph. `fontSize` is for text in a custom
    /// size; other text is in the body style.
    func dailyRevealMorphPart(_ part: DailyRevealMorph.Part, fontSize: CGFloat? = nil) -> some View {
        modifier(DailyRevealMorphPart(part: part, fontSize: fontSize))
    }
}

private struct DailyRevealMorphPart: ViewModifier {
    let part: DailyRevealMorph.Part
    let fontSize: CGFloat?

    @Environment(\.dailyRevealMorph) private var link
    @ScaledMetric(relativeTo: .body) private var bodySize: CGFloat = 17

    func body(content: Content) -> some View {
        if let link {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    link.morph.measure(placement(frame), of: part, on: link.side)
                }
                .animation(link.morph.phase == .moving ? DailyRevealMorph.animation : nil) { content in
                    content.modifier(travel(link))
                }
        } else {
            content
        }
    }

    private func placement(_ frame: CGRect) -> DailyRevealMorph.Placement {
        DailyRevealMorph.Placement(frame: frame, fontSize: part == .answerPhoto ? nil : fontSize ?? bodySize)
    }

    private func travel(_ link: DailyRevealMorph.Link) -> DailyRevealMorphTravel {
        let other: DailyRevealMorph.Side = link.side == .chat ? .answerScreen : .chat
        let places = link.morph.placements[part]
        return DailyRevealMorphTravel(
            progress: link.morph.progress(on: link.side),
            own: places?[link.side],
            other: places?[other]
        )
    }
}

/// Moves a part from its own place toward the other screen's, by its top leading corner.
/// A copy shows only near its own place, so the two copies of a question, which wrap
/// differently, are never both readable halfway.
private struct DailyRevealMorphTravel: ViewModifier, Animatable {
    private static let fadeStart: CGFloat = 0.15
    private static let fadeEnd: CGFloat = 0.55

    var progress: CGFloat
    let own: DailyRevealMorph.Placement?
    let other: DailyRevealMorph.Placement?

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .transformEffect(transform)
            .opacity(own != nil && other != nil ? visibility : 1)
    }

    private var visibility: CGFloat {
        let faded = (progress - Self.fadeStart) / (Self.fadeEnd - Self.fadeStart)
        return 1 - min(max(faded, 0), 1)
    }

    private var transform: CGAffineTransform {
        guard let own, let other, own.frame.width > 0, own.frame.height > 0 else { return .identity }
        let scale: CGSize = if let ownSize = own.fontSize, let otherSize = other.fontSize {
            CGSize(width: otherSize / ownSize, height: otherSize / ownSize)
        } else {
            CGSize(width: other.frame.width / own.frame.width, height: other.frame.height / own.frame.height)
        }
        return CGAffineTransform(
            a: 1 + (scale.width - 1) * progress, b: 0,
            c: 0, d: 1 + (scale.height - 1) * progress,
            tx: (other.frame.minX - own.frame.minX) * progress,
            ty: (other.frame.minY - own.frame.minY) * progress
        )
    }
}
