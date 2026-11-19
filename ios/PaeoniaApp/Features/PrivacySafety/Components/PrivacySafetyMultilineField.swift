import SwiftUI

struct PrivacySafetyMultilineField: View {
    @Binding var text: String
    /// The visible label above the field. VoiceOver reads it instead of the placeholder.
    let label: LocalizedStringResource
    let placeholder: LocalizedStringResource
    var lineLimit: ClosedRange<Int> = 3...7
    var characterLimit = 4_000
    var focusesOnAppear = false

    @FocusState private var isFocused: Bool

    private static let counterThreshold = 200

    private var charactersLeft: Int {
        max(characterLimit - text.count, 0)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: PaeoniaSpacing.space4) {
            field

            if charactersLeft <= Self.counterThreshold {
                Text(.commonCharactersLeft(charactersLeft))
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(charactersLeft == 0 ? .paeoniaErrorText : .paeoniaTextSecondary)
            }
        }
        .onChange(of: text) { _, newValue in
            if newValue.count > characterLimit {
                text = String(newValue.prefix(characterLimit))
            }
        }
        .task {
            if focusesOnAppear { isFocused = true }
        }
    }

    private var field: some View {
        PaeoniaMultilineTextField(text: $text, label: label, prompt: Text(placeholder))
        .lineLimit(lineLimit)
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextPrimary)
        .padding(PaeoniaSpacing.space12)
        .focused($isFocused)
        .background(.paeoniaBackgroundSecondary)
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                .stroke(
                    isFocused ? Color.paeoniaAccentPrimary : Color.paeoniaBorder,
                    lineWidth: isFocused ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeDefault
                )
        }
        .animation(PaeoniaMotion.stateChange, value: isFocused)
    }
}
