import SwiftUI

/// How the note gets to its place on Us. When the seal has broken it comes out of the open envelope as
/// the letter that rose there: it starts on the letter, grows to its own size and settles askew, while
/// the picture card fades out behind it and the title fades in over it.
extension AnyTransition {
    /// For `DailyPromptNote` as a whole. Its parts read `dailyNoteHasLanded` and each move their own way.
    static let dailyNoteFromEnvelope = AnyTransition.asymmetric(
        insertion: .modifier(active: DailyNoteLanded(value: false), identity: DailyNoteLanded(value: true)),
        removal: .opacity
    )

    /// The question gives way to the note. It is one kind of transition for both, because SwiftUI keeps the
    /// kind the question came with, and that is mostly while it loads.
    static func dailyQuestion(leavesAtOnce: Bool) -> AnyTransition {
        .modifier(
            active: DailyQuestionLeaving(hasLeft: true, atOnce: leavesAtOnce),
            identity: DailyQuestionLeaving(hasLeft: false, atOnce: leavesAtOnce)
        )
    }

    /// A note that comes to lie where its outline or the folded note was.
    static let dailyNoteLanding = AnyTransition.opacity.combined(with: .scale(scale: 1.12))
}

extension EnvironmentValues {
    /// False in the first frame of a note that comes out of the envelope.
    @Entry fileprivate var dailyNoteHasLanded = true
    /// The note has taken over from the letter in the envelope, which is still fading out.
    @Entry var dailyLetterHasLeft = false
    /// The couple's first answers open at the end of onboarding, where the letter is white. After that
    /// it has the note's paper.
    @Entry var dailyLetterIsWhite = false
}

nonisolated enum DailyNoteSpace {
    /// The coordinates of the whole of today's question on Us, where the envelope and the note meet.
    static let name = "dailyPromptCard"
}

private struct DailyNoteLanded: ViewModifier {
    let value: Bool

    func body(content: Content) -> some View {
        content.environment(\.dailyNoteHasLanded, value)
    }
}

private struct DailyQuestionLeaving: ViewModifier {
    let hasLeft: Bool
    let atOnce: Bool

    func body(content: Content) -> some View {
        content
            .opacity(hasLeft ? 0 : 1)
            .transaction {
                guard hasLeft else { return }
                $0.animation = atOnce ? nil : PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionFast)
            }
    }
}

struct DailyNoteFlight: ViewModifier {
    /// In `DailyNoteSpace`.
    let letter: CGRect?
    let tilt: Double

    @Environment(\.dailyNoteHasLanded) private var hasLanded

    func body(content: Content) -> some View {
        content
            .visualEffect { [letter = hasLanded ? nil : letter, tilt] effect, proxy in
                let place = proxy.frame(in: .named(DailyNoteSpace.name))
                let start = letter ?? place
                return effect
                    .rotationEffect(.degrees(letter == nil ? 0 : -tilt))
                    .scaleEffect(place.width > 0 ? start.width / place.width : 1)
                    .offset(x: start.midX - place.midX, y: start.midY - place.midY)
            }
            // At once, so the note covers the letter it takes over from.
            .animation(PaeoniaMotion.easeOut(duration: 0.1)) { $0.opacity(hasLanded ? 1 : 0) }
    }
}

struct DailyNoteHeadingArrival: ViewModifier {
    @Environment(\.dailyNoteHasLanded) private var hasLanded

    func body(content: Content) -> some View {
        // After the question's own words, which stand in the same place.
        content.animation(PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionMorph).delay(0.1)) {
            $0.opacity(hasLanded ? 1 : 0)
        }
    }
}

extension View {
    /// Reports where the envelope of today's question stands, for the note that comes out of it.
    func reportsDailyEnvelope() -> some View {
        background {
            GeometryReader { proxy in
                let frame = proxy.frame(in: .named(DailyNoteSpace.name))
                Color.clear.preference(key: DailyEnvelopeFrame.self, value: frame)
            }
        }
    }
}

nonisolated enum DailyEnvelopeFrame: PreferenceKey {
    static let defaultValue: CGRect? = nil

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = value ?? nextValue()
    }
}
