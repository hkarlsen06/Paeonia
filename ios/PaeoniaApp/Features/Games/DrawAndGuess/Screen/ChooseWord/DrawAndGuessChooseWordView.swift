import SwiftUI

/// Pick what to draw: one of three words, or a word of your own. The round starts
/// when the player taps Start, so picking a row is only a selection.
struct DrawAndGuessChooseWordView: View {
    @Bindable var viewModel: DrawAndGuessViewModel

    /// The words on screen. The screen keeps showing them while it fades out after
    /// a pick, when the view model has already cleared its own list.
    @State private var shownChoices: [DrawAndGuessWordChoice]
    @State private var selected: DrawAndGuessDifficulty?
    @State private var isWritingOwn = false
    @State private var isStarting = false
    @State private var showsTooShort = false
    @FocusState private var isFieldFocused: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(viewModel: DrawAndGuessViewModel) {
        self.viewModel = viewModel
        _shownChoices = State(initialValue: viewModel.choices)
    }

    private var canStart: Bool {
        isWritingOwn ? viewModel.customWordValidation.word != nil : selected != nil
    }

    /// Keeps Start tappable when a custom word is still too short so tapping it can
    /// explain the minimum length instead of staying silently disabled.
    private var isStartEnabled: Bool {
        if isWritingOwn, case .invalid(.tooShort) = viewModel.customWordValidation {
            return true
        }
        return canStart
    }

    var body: some View {
        GameFocusedLayout(barRidesKeyboard: true) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                DrawAndGuessScoreHeader(viewModel: viewModel)
                if !(isWritingOwn && verticalSizeClass == .compact) {
                    heading
                }
                if viewModel.choicesUnavailable, !isWritingOwn {
                    offline
                } else {
                    rows
                        .partnerOverlayRegion(.avoid)
                        .disabled(isStarting)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isWritingOwn)
        } bottom: {
            Button {
                start()
            } label: {
                Text(.gamesDrawAndGuessChooseStart)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isStarting))
            .paeoniaMarginOffset()
            .disabled(!isStartEnabled || isStarting)
            .accessibilityIdentifier("draw.choose.start")
        }
        .partnerOverlayRegion(.writing, isActive: isWritingOwn)
        .onChange(of: viewModel.choices) { _, new in
            if !new.isEmpty { shownChoices = new }
        }
        .onChange(of: viewModel.customWordValidation) { old, new in
            if case .invalid(let failure) = new, failure != .tooShort, new != old {
                PaeoniaHaptics.validationError()
                let message = String(localized: DrawAndGuessOwnWordField.message(for: failure))
                AccessibilityNotification.Announcement(message).post()
            }
            if case .valid = new { showsTooShort = false }
        }
    }

    // MARK: Heading

    private var heading: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            Text(.gamesDrawAndGuessChooseTitle)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(viewModel.isFirstTurn
                ? .gamesDrawAndGuessChooseSubtitleFirst(viewModel.partnerName)
                : .gamesDrawAndGuessChooseSubtitle(viewModel.partnerName))
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
        }
    }

    /// Without a failed read, nothing says the connection is to blame.
    private var offline: some View {
        PaeoniaLoadFailureView(
            failure: viewModel.refreshFailure ?? .other,
            offlineTitle: .gamesDrawAndGuessChooseOfflineTitle,
            offlineMessage: .gamesDrawAndGuessChooseOfflineMessage,
            failedMessage: .gamesDrawAndGuessChooseFailedMessage
        ) {
            Button {
                Task { await viewModel.refresh() }
            } label: {
                Text(.commonTryAgain)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
    }

    // MARK: Rows

    @ViewBuilder
    private var rows: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            if !isWritingOwn {
                ForEach(shownChoices) { choice in
                    DrawAndGuessWordRow(choice: choice, isSelected: selected == choice.difficulty) {
                        guard selected != choice.difficulty else { return }
                        PaeoniaHaptics.selection()
                        withAnimation(PaeoniaMotion.buttonPress) { selected = choice.difficulty }
                    }
                    .transition(.opacity)
                }
                .paeoniaMarginOffset()
            }
            if isWritingOwn {
                DrawAndGuessOwnWordField(
                    viewModel: viewModel,
                    showsTooShort: $showsTooShort,
                    isWritingOwn: $isWritingOwn,
                    isFieldFocused: $isFieldFocused
                )
            } else {
                DrawAndGuessOwnWordRow {
                    PaeoniaHaptics.selection()
                    selected = nil
                    isWritingOwn = true
                    isFieldFocused = true
                }
                .paeoniaMarginOffset()
            }
        }
    }

    // MARK: Start

    private func start() {
        if isWritingOwn, case .invalid(.tooShort) = viewModel.customWordValidation {
            showsTooShort = true
            PaeoniaHaptics.validationError()
            let message = String(localized: DrawAndGuessOwnWordField.message(for: .tooShort))
            AccessibilityNotification.Announcement(message).post()
            return
        }
        guard canStart, !isStarting else { return }
        PaeoniaHaptics.drawingSent()
        isStarting = true
        isFieldFocused = false
        Task {
            if isWritingOwn {
                await viewModel.chooseCustomWord()
            } else if let choice = viewModel.choices.first(where: { $0.difficulty == selected }) {
                await viewModel.chooseWord(choice)
            }
            isStarting = false
        }
    }
}

/// One of the three words: the word, how hard it is and what it is worth.
struct DrawAndGuessWordRow: View {
    let choice: DrawAndGuessWordChoice
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            rowContent
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.gamesDrawAndGuessChooseRowA11Y(
            DrawAndGuessAnswer.display(choice.word),
            String(localized: choice.difficulty.title),
            String(localized: .gamesDrawAndGuessPoints(choice.points))
        )))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("draw.choice.\(choice.difficulty.rawValue)")
    }

    private var rowContent: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                Text(DrawAndGuessAnswer.display(choice.word))
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(.gamesDrawAndGuessChooseRowDetail(
                    String(localized: choice.difficulty.title),
                    String(localized: .gamesDrawAndGuessPoints(choice.points))
                ))
                .font(PaeoniaTypography.caption)
                .monospacedDigit()
                .foregroundStyle(.paeoniaTextSecondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            ZStack(alignment: .trailing) {
                if !dynamicTypeSize.isAccessibilitySize {
                    pips.opacity(isSelected ? 0 : 1)
                }
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .accessibilityHidden(true)
                    .opacity(isSelected ? 1 : 0)
                    .scaleEffect(isSelected || reduceMotion ? 1 : 0.9)
            }
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .gameRowSurface(
            fill: .paeoniaSurfaceSecondary,
            border: isSelected ? .paeoniaAccentPrimary : .clear,
            borderWidth: PaeoniaRadius.strokeEmphasis
        )
    }

    /// One, two or three flowers, as many as the word is worth.
    private var pips: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            ForEach(0..<max(1, min(choice.points, 3)), id: \.self) { _ in
                Image(systemName: "camera.macro")
                    .foregroundStyle(.paeoniaOrnament)
            }
        }
        .font(.subheadline)
        .accessibilityHidden(true)
    }
}

extension DrawAndGuessDifficulty {
    var title: LocalizedStringResource {
        switch self {
        case .easy: .gamesDrawAndGuessDifficultyEasy
        case .medium: .gamesDrawAndGuessDifficultyMedium
        case .hard: .gamesDrawAndGuessDifficultyHard
        case .custom: .gamesDrawAndGuessDifficultyCustom
        }
    }
}
