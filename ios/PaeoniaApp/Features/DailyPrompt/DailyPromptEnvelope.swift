import SwiftUI

/// How far the envelope on today's question has opened.
enum DailyPromptEnvelopeOpening {
    case closed
    /// The flap is folding back.
    case flapOpening
    /// The flap is behind the letter, which has risen in the pocket.
    case letterOut
}

/// The envelope on today's question with a letter in its pocket, `width` wide. The open flap
/// reaches above its frame.
struct DailyPromptEnvelope: View {
    let width: CGFloat
    let opening: DailyPromptEnvelopeOpening

    @Environment(\.dailyLetterHasLeft) private var letterHasLeft

    var body: some View {
        let letter = Self.letterSize(in: width)
        PaeoniaEnvelope(width: width, isOpen: opening != .closed, isFlapBehind: opening == .letterOut) {
            PaeoniaEnvelopeLetter(width: letter.width, height: letter.height)
                .offset(y: opening == .letterOut ? -Self.letterRise(in: width) : width * 0.07)
                .animation(PaeoniaMotion.easeOut(duration: 0.1)) { $0.opacity(letterHasLeft ? 0 : 1) }
        }
    }

    private static func letterSize(in width: CGFloat) -> CGSize { CGSize(width: width * 0.55, height: width * 0.45) }
    private static func letterRise(in width: CGFloat) -> CGFloat { width * 0.14 }

    /// Where the letter has risen to in an open envelope with this frame.
    static func risenLetter(in envelope: CGRect) -> CGRect {
        let size = letterSize(in: envelope.width)
        return CGRect(
            x: envelope.midX - size.width / 2, y: envelope.midY - letterRise(in: envelope.width) - size.height / 2,
            width: size.width, height: size.height
        )
    }
}
