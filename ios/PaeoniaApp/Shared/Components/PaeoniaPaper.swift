import SwiftUI

/// The pink paper of every letter and note in the app, with its grain. Write on it with `paeoniaPaperInk`.
/// Envelopes have their own white paper (`paeoniaEnvelopePaper`).
struct PaeoniaPaper: View {
    var cornerRadius: CGFloat = PaeoniaRadius.radius8
    /// Under 1 for a sheet drawn smaller than it is, so its grain is as fine as the rest of it.
    var grain: CGFloat = 1

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape
            .fill(.paeoniaPaper)
            .overlay {
                // Part of the fill, so it moves with the paper.
                shape.fill(.image(Image(.homeNoteGrain), scale: grain))
            }
            .accessibilityHidden(true)
    }
}

extension View {
    /// A whole letter, laid on the paper it is written on.
    func paeoniaLetterSheet() -> some View {
        padding(PaeoniaSpacing.space20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                PaeoniaPaper().shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 6, y: 3)
            }
    }
}
