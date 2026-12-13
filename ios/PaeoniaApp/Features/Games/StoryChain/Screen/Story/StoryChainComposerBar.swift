import SwiftUI

/// Optional writing controls and Send, pinned above the keyboard.
struct StoryChainComposerBar: View {
    let viewModel: StoryChainViewModel
    let showsOptions: Bool
    let openDareSheet: () -> Void

    var body: some View {
        controls
            .padding(.vertical, PaeoniaSpacing.space8)
            .paeoniaReadableWidth(StoryChainPageStyle.measure)
            .contentMargins(for: .container, edges: .horizontal)
            .background(.paeoniaBackgroundSecondary)
    }

    @ViewBuilder
    private var controls: some View {
        if showsOptions {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space8) {
                    options.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    sendControls
                }
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    options
                    sendControls.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        } else {
            sendControls.frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var options: some View {
        StoryChainWritingOptions(viewModel: viewModel, openDareSheet: openDareSheet)
    }

    private var sendControls: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            counter
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            StoryChainSendButton(viewModel: viewModel)
        }
    }

    // MARK: Counter

    @ViewBuilder
    private var counter: some View {
        let check = viewModel.lineCheck
        if check.showsCounter {
            HStack(spacing: PaeoniaSpacing.space4) {
                if check.isTooLong {
                    Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
                }
                Text(verbatim: "\(check.length.formatted())/\(StoryChainRules.maxLineLength.formatted())")
            }
            .font(PaeoniaTypography.caption.monospacedDigit())
            .foregroundStyle(check.isTooLong ? .paeoniaErrorText : .paeoniaTextTertiary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(.storyChainWriteCountA11Y(check.length, StoryChainRules.maxLineLength)))
        }
    }
}

/// These join the page when there is little room above the keyboard.
struct StoryChainWritingOptions: View {
    let viewModel: StoryChainViewModel
    let openDareSheet: () -> Void
    private let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius24, style: .continuous)

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) { chips }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) { chips }
        }
    }

    @ViewBuilder
    private var chips: some View {
        dareControl
        if viewModel.canEndHere { lastLineChip }
    }

    // MARK: The word to give

    @ViewBuilder
    private var dareControl: some View {
        if viewModel.canGiveDare {
            if let dare = viewModel.dareToGive {
                dareChip(dare)
            } else {
                giveWordButton
            }
        }
    }

    private var giveWordButton: some View {
        Button {
            openDareSheet()
        } label: {
            Label {
                Text(.storyChainWriteGiveWordShort)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "plus")
                    .accessibilityHidden(true)
            }
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .padding(.horizontal, PaeoniaSpacing.space12)
            .padding(.vertical, PaeoniaSpacing.space8)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .background(.paeoniaSurfaceSecondary, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityLabel(Text(.storyChainWriteGiveWord(viewModel.partnerName)))
        .accessibilityIdentifier("storyChain.giveWord")
    }

    private func dareChip(_ dare: StoryChainDare) -> some View {
        HStack(spacing: 0) {
            dareChipLabel(dare)
            dareRemoveButton
        }
        .background(.paeoniaSurfaceSecondary, in: shape)
    }

    /// Tapping the word opens the sheet again, to pick another.
    private func dareChipLabel(_ dare: StoryChainDare) -> some View {
        Button {
            openDareSheet()
        } label: {
            Text(verbatim: dare.word.uppercased())
                .fixedSize(horizontal: false, vertical: true)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .padding(.leading, PaeoniaSpacing.space12)
                .padding(.vertical, PaeoniaSpacing.space8)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityLabel(Text(.storyChainWriteDareChip(viewModel.partnerName, dare.word.uppercased())))
        .accessibilityIdentifier("storyChain.dareChip")
    }

    private var dareRemoveButton: some View {
        Button {
            PaeoniaHaptics.selection()
            viewModel.removeDare()
        } label: {
            Image(systemName: "xmark")
                .font(PaeoniaTypography.caption.weight(.bold))
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(.storyChainWriteDareRemoveA11Y))
        .accessibilityIdentifier("storyChain.dareRemove")
    }

    // MARK: Last line

    private var lastLineChip: some View {
        let isOn = Binding(
            get: { viewModel.isLastLine },
            set: { newValue in
                PaeoniaHaptics.selection()
                viewModel.isLastLine = newValue
            }
        )
        return Toggle(isOn: isOn) {
            Label {
                Text(.storyChainWriteLastLineShort)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: viewModel.isLastLine ? "checkmark.circle.fill" : "circle")
                    .accessibilityHidden(true)
            }
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(viewModel.isLastLine ? Color.paeoniaAccentPrimary : Color.paeoniaTextPrimary)
            .padding(.horizontal, PaeoniaSpacing.space12)
            .padding(.vertical, PaeoniaSpacing.space8)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .background(
                viewModel.isLastLine ? Color.paeoniaAccentWell : Color.paeoniaSurfaceSecondary,
                in: shape
            )
            .overlay {
                shape.strokeBorder(
                    viewModel.isLastLine ? Color.paeoniaAccentPrimary : .clear,
                    lineWidth: PaeoniaRadius.strokeEmphasis
                )
                .allowsHitTesting(false)
            }
            .contentShape(shape)
        }
        .toggleStyle(.button)
        .buttonStyle(.paeoniaPressableCard)
        .opacity(viewModel.mustEndHere ? 0.72 : 1)
        // Line 20 always ends the story, so the chip is selected and locked.
        .disabled(viewModel.mustEndHere)
        .accessibilityLabel(Text(.storyChainWriteLastLine))
        .accessibilityIdentifier("storyChain.lastLine")
    }
}

/// Sends the current line with the shared circular action style.
struct StoryChainSendButton: View {
    let viewModel: StoryChainViewModel

    var body: some View {
        Button {
            Task { await viewModel.sendLine() }
        } label: {
            Image(systemName: "arrow.up")
        }
        .buttonStyle(PaeoniaCircularButtonStyle())
        .disabled(!viewModel.lineCheck.canSend)
        .accessibilityLabel(Text(.storyChainWriteSendA11Y(viewModel.partnerName)))
        .accessibilityIdentifier("storyChain.send")
    }
}
