import SwiftUI

/// The two choices share a row while their labels fit. A selection never changes
/// the label's width or moves the other choice.
struct DailyOptionChoicePicker: View {
    let options: DailyAnswerOptions
    let selection: DailyAnswerOption?
    let onSelect: (DailyAnswerOption?) -> Void

    @Environment(\.dailyAnswerComposerColors) private var colors
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: PaeoniaSpacing.space12) { cards }
            }
            VStack(spacing: PaeoniaSpacing.space12) { cards }
        }
        .accessibilityElement(children: .contain)
    }

    private var cards: some View {
        ForEach(Array(DailyAnswerOption.allCases.enumerated()), id: \.element) { index, option in
            card(option, position: index + 1)
        }
    }

    private func card(_ option: DailyAnswerOption, position: Int) -> some View {
        let isSelected = selection == option
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)
        return Button {
            PaeoniaHaptics.selection()
            onSelect(isSelected ? nil : option)
        } label: {
            HStack(spacing: PaeoniaSpacing.space8) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.body.weight(.medium))
                    .foregroundStyle(isSelected ? colors.accent : colors.secondary)
                    .contentTransition(.opacity)
                    .accessibilityHidden(true)
                Text(verbatim: options.label(for: option))
                    .font(PaeoniaTypography.sectionTitle)
                    .foregroundStyle(colors.foreground)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(isSelected ? colors.selected : colors.control, in: shape)
            .overlay {
                shape.strokeBorder(
                    isSelected ? colors.accent : .paeoniaBorder,
                    lineWidth: isSelected ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeHairline
                )
                .allowsHitTesting(false)
            }
            .contentShape(shape)
        }
        .buttonStyle(.paeoniaPressableCard)
        .animation(reduceMotion ? nil : PaeoniaMotion.buttonPress, value: isSelected)
        .accessibilityValue(Text(.dailyChallengePickOptionPosition(position, DailyAnswerOption.allCases.count)))
        .accessibilityHint(Text(.dailyChallengePickClearHint), isEnabled: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
