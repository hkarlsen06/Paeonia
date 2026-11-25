import SwiftUI

/// A growing text field. Embedded fields share their surrounding composer's surface.
struct DailyAnswerTextField: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    var label: LocalizedStringResource = .dailyChallengeTextAnswerLabel
    var placeholder: LocalizedStringResource = .dailyChallengeTextAnswerPlaceholder
    var limit = DailyAnswerDraft.maxTextLength
    var isEmbedded = false
    var lines: ClosedRange<Int>?
    var accessibilityIdentifier = "daily.answer.text"

    @Environment(\.dailyAnswerComposerColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            if !isEmbedded {
                HStack {
                    Text(label)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(colors.secondary)
                    Spacer(minLength: PaeoniaSpacing.space8)
                    characterCount
                }
            }

            field

            if isEmbedded {
                characterCount.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }

    private var field: some View {
        PaeoniaMultilineTextField(
            text: $text,
            label: label,
            prompt: Text(placeholder).foregroundStyle(colors.secondary)
        )
        .lineLimit(lines ?? (isEmbedded ? 2...4 : 3...8))
        .font(PaeoniaTypography.body)
        .foregroundStyle(colors.foreground)
        .dailyRevealMorphPart(.answerText)
        .tint(colors.accent)
        .focused(isFocused)
        .accessibilityIdentifier(accessibilityIdentifier)
        .paeoniaTextFieldChrome(isFocused: isFocused.wrappedValue, accent: colors.accent, isEmbedded: isEmbedded) {
            isFocused.wrappedValue = true
        }
    }

    @ViewBuilder
    private var characterCount: some View {
        let length = DailyAnswerDraft.measuredLength(of: text)
        if length > limit - min(200, limit / 4) {
            Text(verbatim: "\(length.formatted()) / \(limit.formatted())")
                .font(PaeoniaTypography.caption.monospacedDigit())
                .foregroundStyle(length > limit ? Color.paeoniaErrorText : colors.secondary)
                .accessibilityLabel(Text(.dailyChallengeTextAnswerCharacterCount(length, limit)))
        }
    }
}
