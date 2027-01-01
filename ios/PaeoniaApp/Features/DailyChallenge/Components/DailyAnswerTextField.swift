import SwiftUI

/// A growing text field. An embedded field shares its composer's surface.
struct DailyAnswerTextField: View {
    @Binding var text: String
    var isFocused: FocusState<Bool>.Binding
    var label: LocalizedStringResource = .dailyChallengeTextAnswerLabel
    var placeholder: LocalizedStringResource = .dailyChallengeTextAnswerPlaceholder
    var limit = DailyAnswerDraft.maxTextLength
    var placement = PaeoniaTextFieldPlacement.screen
    var lines: ClosedRange<Int>?
    /// For a page whose other text starts at the margin. The field moves out, and the label stays on their line.
    var keepsLabelAtMargin = false
    var accessibilityIdentifier = "daily.answer.text"

    @Environment(\.dailyAnswerComposerColors) private var colors

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            if placement != .embedded {
                HStack {
                    Text(label)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(colors.secondary)
                    Spacer(minLength: PaeoniaSpacing.space8)
                    characterCount
                }
                .paeoniaLabelInset(over: placement == .screen && !keepsLabelAtMargin ? PaeoniaRadius.card : 0)
            }

            field
                .paeoniaMarginOffset(radius: keepsLabelAtMargin ? PaeoniaRadius.card : 0)

            if placement == .embedded {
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
        .lineLimit(lines ?? (placement == .embedded ? 2...4 : 3...8))
        .font(PaeoniaTypography.body)
        .foregroundStyle(colors.foreground)
        .dailyRevealMorphPart(.answerText)
        .tint(colors.accent)
        .focused(isFocused)
        .accessibilityIdentifier(accessibilityIdentifier)
        .paeoniaTextFieldChrome(isFocused: isFocused.wrappedValue, accent: colors.accent, placement: placement) {
            isFocused.wrappedValue = true
        }
    }

    @ViewBuilder
    private var characterCount: some View {
        let length = DailyAnswerDraft.measuredLength(of: text)
        if length > limit - min(200, limit / 4) {
            HStack(spacing: PaeoniaSpacing.space4) {
                if length > limit {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.paeoniaError)
                        .accessibilityHidden(true)
                }
                Text(verbatim: "\(length.formatted()) / \(limit.formatted())")
                    .foregroundStyle(length > limit ? Color.paeoniaErrorText : colors.secondary)
                    .accessibilityLabel(Text(.dailyChallengeTextAnswerCharacterCount(length, limit)))
            }
            .font(PaeoniaTypography.caption.monospacedDigit())
        }
    }
}
