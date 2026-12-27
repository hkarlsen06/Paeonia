import SwiftUI

/// A styled multiline text field matching the daily composer: surface background, a
/// hairline border that brightens on focus, and Dynamic Type-friendly body text.
/// With `characterLimit`, typing stops at the limit, so the text never gets longer
/// than the server accepts, and the last tenth of the limit shows how much is left.
struct MemoryTextField<Field: Hashable>: View {
    @Binding var text: String
    let placeholder: LocalizedStringResource
    var isFocused: FocusState<Field?>.Binding
    let field: Field
    var lineLimit: ClosedRange<Int>? = 1...4
    var characterLimit: Int?
    /// Return runs this instead of starting a new line (`PaeoniaMultilineTextField`).
    var onReturn: (() -> Void)?

    private var isActive: Bool {
        isFocused.wrappedValue == field
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            textInput
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .focused(isFocused, equals: field)
                .paeoniaTextFieldChrome(isFocused: isActive) { isFocused.wrappedValue = field }
            if let characterLimit {
                let left = characterLimit - text.unicodeScalars.count
                if left <= characterLimit / 10 {
                    Text(.commonCharactersLeft(max(left, 0)))
                        .font(PaeoniaTypography.caption)
                        .monospacedDigit()
                        .foregroundStyle(.paeoniaTextSecondary)
                }
            }
        }
        .onChange(of: text) { _, newText in
            guard let characterLimit, MemoryDataService.isOverLimit(newText, characterLimit) else { return }
            text = MemoryDataService.prefix(newText, fittingCodePoints: characterLimit)
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidChangeNotification)) { change in
            guard isActive, let written = change.object as? UITextView else { return }
            // Once the field has grown to its new height.
            Task { written.bringCursorIntoPage() }
        }
    }

    @ViewBuilder
    private var textInput: some View {
        let input = PaeoniaMultilineTextField(
            text: $text,
            label: placeholder,
            prompt: Text(placeholder).foregroundStyle(.paeoniaTextSecondary),
            onReturn: onReturn
        )
        if let lineLimit { input.lineLimit(lineLimit) } else { input }
    }
}

extension UITextView {
    /// Scrolls the page around the field to the line being written. A SwiftUI text field scrolls
    /// only itself, so a longer note was written behind the button and the keyboard.
    fileprivate func bringCursorIntoPage() {
        guard let cursor = selectedTextRange?.end else { return }
        var around = superview
        while let view = around, !(view is UIScrollView) { around = view.superview }
        guard let page = around as? UIScrollView else { return }
        var line = caretRect(for: cursor)
        // A field at its line limit may still be scrolling to that line, which ends up inside it.
        line.origin.y = max(bounds.minY, min(line.minY, bounds.maxY - line.height))
        page.scrollRectToVisible(convert(line, to: page).insetBy(dx: 0, dy: -PaeoniaSpacing.space16), animated: true)
    }
}
