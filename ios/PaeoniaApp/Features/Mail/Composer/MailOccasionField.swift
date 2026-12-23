import SwiftUI

/// The author's own line for the envelope.
struct MailOccasionField: View {
    @Binding var line: String
    let isWriting: FocusState<Bool>.Binding
    let onWrite: (String) -> Void

    var body: some View {
        let limited = Binding(get: { line }, set: {
            line = LetterOccasion.limited($0)
            onWrite(line)
        })
        PaeoniaMultilineTextField(text: limited, label: .mailOccasionOwn) { isWriting.wrappedValue = false }
            .font(.system(.body, design: .serif))
            .foregroundStyle(.paeoniaTextPrimary)
            .focused(isWriting)
            .paeoniaTextFieldChrome(isFocused: isWriting.wrappedValue) { isWriting.wrappedValue = true }
            .accessibilityIdentifier("mail.occasion.own.field")
    }
}
