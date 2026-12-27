import SwiftUI

/// A text field that grows to more lines as the person types. Every multiline field in
/// the app is one of these.
///
/// On iOS 27.3 a `TextField` with `axis: .vertical` leaves its label out of accessibility,
/// so VoiceOver and Voice Control call the field "Horizontal scroll bar, 1 page" after its
/// text view's scroll indicator. This field sets the label for accessibility as well.
/// The label names what the field is for. It never repeats what the person typed.
///
/// A vertical `TextField` takes Return as a new line and never calls `onSubmit`, whatever
/// its `submitLabel` says. A field with `onReturn` keeps to one paragraph: a typed or
/// pasted line break is removed and `onReturn` runs instead.
package struct PaeoniaMultilineTextField: View {
    @Binding package var text: String
    package let label: LocalizedStringResource
    package var prompt: Text?
    package var onReturn: (() -> Void)?

    package init(
        text: Binding<String>, label: LocalizedStringResource, prompt: Text? = nil, onReturn: (() -> Void)? = nil
    ) {
        _text = text
        self.label = label
        self.prompt = prompt
        self.onReturn = onReturn
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var fitsItsLines = false

    package var body: some View {
        FieldHeight {
            TextField(text: $text, prompt: prompt, axis: .vertical) {
                Text(label)
            }
            .scrollIndicators(.hidden)
            .accessibilityLabel(Text(label))
            if fitsItsLines {
                sizingText.hidden().accessibilityHidden(true)
            }
        }
        .onChange(of: dynamicTypeSize) { old, new in fitsItsLines = new < old }
        .onChange(of: text) { oldText, newText in
            // Without the line break Return typed, the text is a line shorter.
            fitsItsLines = onReturn != nil && oldText.contains(where: \.isNewline)
            guard let onReturn, newText.contains(where: \.isNewline) else { return }
            text = newText.filter { !$0.isNewline }
            onReturn()
        }
    }

    private var sizingText: Text {
        if text.isEmpty { return prompt ?? Text(label) }
        return Text(verbatim: text.last?.isNewline == true ? text + " " : text)
    }

    /// The native field can keep the old height until the next edit when the text size
    /// decreases or a typed line break is removed. Fit the current lines at the field's own width.
    /// The field stays mounted so the selection and keyboard survive.
    private struct FieldHeight: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let field = subviews.first else { return .zero }
            var size = field.sizeThatFits(proposal)
            if subviews.count == 2 {
                let lines = subviews[1].sizeThatFits(.init(width: size.width, height: nil))
                size.height = min(size.height, lines.height)
            }
            return size
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(bounds.size))
        }
    }
}
