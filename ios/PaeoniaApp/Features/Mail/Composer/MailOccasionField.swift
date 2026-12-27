import SwiftUI

/// The author's own line for the envelope.
struct MailOccasionField: View {
    @Binding var line: String
    let isWriting: FocusState<Bool>.Binding
    let onWrite: (String) -> Void

    var body: some View {
        PaeoniaMultilineTextField(text: $line, label: .mailOccasionOwn) { isWriting.wrappedValue = false }
            .font(.system(.body, design: .serif))
            .foregroundStyle(.paeoniaTextPrimary)
            .focused(isWriting)
            .paeoniaTextFieldChrome(isFocused: isWriting.wrappedValue) { isWriting.wrappedValue = true }
            .accessibilityIdentifier("mail.occasion.own.field")
            // Cut here and not in the binding, or the field goes on showing words the envelope doesn't get.
            .onChange(of: line) { _, written in
                line = LetterOccasion.limited(written)
                onWrite(line)
            }
    }
}
