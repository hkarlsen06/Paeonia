import SwiftUI

/// Text that wraps into lines of about the same length, where `Text` fills the first lines and can leave a word or
/// two on the last. SwiftUI has nothing for this, and `NSParagraphStyle.LineBreakStrategy.pushOut` only keeps one word
/// from standing alone. It takes as many lines as `Text` does in the same room, so nothing around it moves.
struct BalancedText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        BalancedLines {
            Text(text)
            // Only measured. A price has a no-break space, so it counts as one word.
            ForEach(Array(text.split(separator: " ").enumerated()), id: \.offset) { _, word in
                Text(word).hidden()
            }
        }
    }
}

/// Lays out the first view, a text, in the narrowest width that takes no more lines than all the room does. The other
/// views are its words, because a line narrower than the longest one would break it in two.
private struct BalancedLines: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let text = subviews.first else { return .zero }
        let full = text.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        guard full.height > text.sizeThatFits(.unspecified).height else { return full }

        var tooNarrow = subviews.dropFirst().map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        var fits = full.width
        while fits - tooNarrow > 1 {
            let middle = (tooNarrow + fits) / 2
            if text.sizeThatFits(ProposedViewSize(width: middle, height: nil)).height > full.height {
                tooNarrow = middle
            } else {
                fits = middle
            }
        }
        return text.sizeThatFits(ProposedViewSize(width: fits, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
