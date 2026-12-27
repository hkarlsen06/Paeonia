import SwiftUI

package struct PrivacySafetyMultilineField: View {
    @Binding package var text: String
    /// The visible label above the field. VoiceOver reads it instead of the placeholder.
    package let label: LocalizedStringResource
    package let placeholder: LocalizedStringResource
    package var lineLimit: ClosedRange<Int> = 3...7
    package var characterLimit = 4_000
    package var focusesOnAppear = false

    @FocusState.Binding package var isFocused: Bool

    package init(
        text: Binding<String>,
        label: LocalizedStringResource,
        placeholder: LocalizedStringResource,
        lineLimit: ClosedRange<Int> = 3...7,
        characterLimit: Int = 4_000,
        focusesOnAppear: Bool = false,
        isFocused: FocusState<Bool>.Binding
    ) {
        _text = text
        self.label = label
        self.placeholder = placeholder
        self.lineLimit = lineLimit
        self.characterLimit = characterLimit
        self.focusesOnAppear = focusesOnAppear
        _isFocused = isFocused
    }

    private static let counterThreshold = 200

    private var charactersLeft: Int {
        max(characterLimit - text.count, 0)
    }

    package var body: some View {
        VStack(alignment: .trailing, spacing: PaeoniaSpacing.space4) {
            field

            if charactersLeft <= Self.counterThreshold {
                Text(.commonCharactersLeft(charactersLeft))
                    .font(PaeoniaTypography.caption)
                    .monospacedDigit()
                    .foregroundStyle(charactersLeft == 0 ? .paeoniaErrorText : .paeoniaTextSecondary)
            }
        }
        .onChange(of: text) { _, newValue in
            if newValue.count > characterLimit {
                text = String(newValue.prefix(characterLimit))
            }
        }
        .pageFollowsCursor(isWriting: isFocused)
        .task {
            if focusesOnAppear { isFocused = true }
        }
    }

    private var field: some View {
        PaeoniaMultilineTextField(
            text: $text, label: label, prompt: Text(placeholder).foregroundStyle(.paeoniaTextTertiary)
        )
        .lineLimit(lineLimit)
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextPrimary)
        .focused($isFocused)
        .paeoniaTextFieldChrome(isFocused: isFocused) { isFocused = true }
    }
}
