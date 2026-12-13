import SwiftUI

/// The writer's part of the page: who is reading along, the word the partner
/// dared this person to use, and the field where the next line gets written. The
/// field is the last paragraph of the page, in the writer's own ink.
///
/// The controls that belong above the keyboard (the word to give, the last-line
/// chip, the counter and Send) are in `StoryChainComposerBar`.
struct StoryChainComposer: View {
    @Bindable var viewModel: StoryChainViewModel

    @ScaledMetric(relativeTo: .title3) private var fieldMinHeight: CGFloat = 56
    /// The rule under the field. It changes through `withAnimation`, because an
    /// `.animation(value:)` modifier here would also re-time the movement the
    /// keyboard causes (see `DailyAnswerTextField`).
    @State private var ruleColor = Color.paeoniaBorder
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            StoryChainPartnerLine(
                participants: viewModel.participants,
                text: liveText,
                isHere: viewModel.partnerPresence.isHere
            )
            .animation(PaeoniaMotion.stateChange, value: viewModel.partnerPresence)
            if let dare = viewModel.dareForMe {
                StoryChainDareCapsule(word: dare, isUsed: viewModel.lineCheck.usesDare == true)
            }
            field
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Field

    private var field: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            ZStack(alignment: .topLeading) {
                StoryChainDraftField(text: $viewModel.draft, minimumHeight: fieldMinHeight) { focused in
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                        ruleColor = focused ? .paeoniaAccentPrimary : .paeoniaBorder
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                if viewModel.draft.isEmpty {
                    Text(prompt)
                        .font(StoryChainPageStyle.bodyFont)
                        .lineSpacing(StoryChainPageStyle.lineSpacing)
                        .foregroundStyle(.paeoniaTextTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(Text(prompt))
            .accessibilityIdentifier("storyChain.composer")

            Rectangle()
                .fill(ruleColor)
                .frame(height: PaeoniaRadius.strokeDefault)
                .accessibilityHidden(true)
        }
    }

    private var prompt: LocalizedStringResource {
        if viewModel.isLastLine {
            return .storyChainWriteLastLinePrompt
        }
        if viewModel.nextLineNumber == 1, viewModel.page.opening == nil {
            return .storyChainWritePlaceholderFirst
        }
        return .storyChainWritePlaceholder
    }

    // MARK: Live row

    /// Always laid out, so the field does not move when the partner comes or goes.
    private var liveText: LocalizedStringResource {
        let name = viewModel.partnerName
        switch viewModel.partnerPresence {
        case .reading: return .storyChainWriteReadingAlong(name)
        case .away: return .storyChainWriteLater(name)
        case .here, .writing, .choosing, .result: return .storyChainWriteHere(name)
        }
    }
}

/// "Use the word LIGHTHOUSE" in a capsule with a gold outline. Its empty circle
/// turns into a green check once the draft contains the word.
struct StoryChainDareCapsule: View {
    let word: String
    let isUsed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Label {
            Text(.storyChainWriteMustUse(word.uppercased()))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: isUsed ? "checkmark.circle.fill" : "circle")
                .contentTransition(.identity)
                .accessibilityHidden(true)
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(isUsed ? .paeoniaSuccess : .paeoniaTextPrimary)
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
        .overlay {
            RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)
                .strokeBorder(
                    isUsed ? Color.paeoniaSuccess : Color.paeoniaCelebration,
                    lineWidth: PaeoniaRadius.strokeEmphasis
                )
        }
        // Return to the empty circle immediately when a send clears the draft.
        .animation(isUsed && !reduceMotion ? PaeoniaMotion.buttonPress : nil, value: isUsed)
        .onChange(of: isUsed) { _, used in
            if used {
                PaeoniaHaptics.selection()
                GameSound.bonus.play()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.storyChainWriteMustUse(word)))
        .accessibilityAddTraits(isUsed ? .isSelected : [])
        .accessibilityIdentifier("storyChain.dare")
    }
}
