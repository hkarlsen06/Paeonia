import SwiftUI

/// Under the whole story, the person who did not write the last line gives it a
/// title: a flower, a short line that says why, and a centered serif field with
/// a counter. "Name the story" is pinned in `StoryChainStoryView`.
struct StoryChainNamingBottom: View {
    @Bindable var viewModel: StoryChainViewModel
    /// The reveal has started and this part is fading out, so it takes no input.
    var isLeaving = false

    @FocusState private var isFocused: Bool
    @State private var ruleColor = Color.paeoniaBorder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let titleFont = Font.system(.title2, design: .serif, weight: .regular)

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            StoryChainOrnament(isShown: true)
            Text(.storyChainNamePrompt(viewModel.partnerName))
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            titleField
            counter
        }
        .frame(maxWidth: .infinity)
        .disabled(isLeaving)
        .allowsHitTesting(!isLeaving)
        .accessibilityHidden(true, isEnabled: isLeaving)
        .onChange(of: isFocused) { _, focused in
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                ruleColor = focused ? .paeoniaAccentPrimary : .paeoniaBorder
            }
        }
    }

    private var titleField: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            PaeoniaMultilineTextField(
                text: $viewModel.titleDraft,
                label: .storyChainNamePlaceholder,
                prompt: Text(.storyChainNamePlaceholder).foregroundStyle(.paeoniaTextTertiary),
                // A title is one line, so Return puts the keyboard away.
                onReturn: { isFocused = false }
            )
            .textFieldStyle(.plain)
            .autocorrectionDisabled(false)
            .font(Self.titleFont)
            .multilineTextAlignment(.center)
            .foregroundStyle(.paeoniaTextPrimary)
            .tint(.paeoniaAccentPrimary)
            .lineLimit(1...3)
            .submitLabel(.done)
            .focused($isFocused)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .background {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { isFocused = true }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHidden(true)
            }
            .accessibilityIdentifier("storyChain.titleField")

            Rectangle()
                .fill(ruleColor)
                .frame(height: PaeoniaRadius.strokeDefault)
                .accessibilityHidden(true)
        }
    }

    private var counter: some View {
        let length = GameText.length(viewModel.titleDraft)
        let limit = GameText.maxTitleLength
        return HStack(spacing: PaeoniaSpacing.space4) {
            if length > limit {
                Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
            }
            Text(verbatim: "\(length.formatted())/\(limit.formatted())")
        }
        .font(PaeoniaTypography.caption.monospacedDigit())
        .foregroundStyle(length > limit ? .paeoniaErrorText : .paeoniaTextTertiary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.storyChainWriteCountA11Y(length, limit)))
    }
}
