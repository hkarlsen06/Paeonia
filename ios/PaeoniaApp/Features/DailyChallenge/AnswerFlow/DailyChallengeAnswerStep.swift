import SwiftUI

/// Keeps the composer filled while its saved answer opens in the conversation.
struct DailyAnswerStepVisualHold: Equatable {
    let questionID: UUID
    let text: String
    let partnerChoiceUserID: UUID?
    let composeKind: DailyChallengeAnswerKind?
    let mediaData: Data?
    let voiceDurationMs: Int?
    let optionChoice: DailyAnswerOption?

    @MainActor
    init(question: DailyChallengeQuestion, viewModel: DailyChallengeViewModel) {
        questionID = question.id
        text = viewModel.draftText(for: question.id)
        partnerChoiceUserID = viewModel.partnerChoiceSelection(for: question.id)
        composeKind = viewModel.composeKind(for: question)
        mediaData = viewModel.stagedMediaData(for: question.id)
        voiceDurationMs = viewModel.stagedVoiceDurationMs(for: question.id)
        optionChoice = viewModel.optionChoiceSelection(for: question.id)
    }
}

/// The prompt and one answer composer, shared by daily and topic questions.
struct DailyChallengeAnswerStep: View {
    let question: DailyChallengeQuestion
    let viewModel: DailyChallengeViewModel
    let header: DailyAnswerFlowHeader
    var isFocused: FocusState<Bool>.Binding
    var visualHold: DailyAnswerStepVisualHold?
    var eyebrow: String?
    var isSubmitting = false
    var isSubmitDisabled = false
    var onSubmit: () -> Void = {}

    @State var isKeyboardPresented = false
    @State private var position = ScrollPosition(edge: .top)
    @State private var keepsSendVisible = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AccessibilityPresentation(.media) var showsMediaAlternatives
    @ScaledMetric(relativeTo: .title) private var questionSize: CGFloat = 32
    @ScaledMetric(relativeTo: .title2) private var compactQuestionSize: CGFloat = 24

    private var keyboardAnimation: Animation? { reduceMotion ? nil : PaeoniaMotion.keyboard }

    private var hasAttachment: Bool {
        if let visualHold { return visualHold.mediaData != nil }
        return viewModel.answerDrafts[question.id]?.media != nil
    }

    var body: some View {
        GeometryReader { viewport in
            ScrollView { answer(height: viewport.size.height) }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .scrollBounceBehavior(.basedOnSize)
            .partnerOverlayScrollContent()
            .scrollPosition($position)
            // Follow Send as the field wraps, until the reader scrolls away.
            .defaultScrollAnchor(keepsSendVisible ? .bottom : nil, for: .sizeChanges)
            .onChange(of: dynamicTypeSize) { _, size in
                guard size.isAccessibilitySize, keepsSendVisible, isFocused.wrappedValue else { return }
                position.scrollTo(edge: .bottom)
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .interacting {
                    keepsSendVisible = false
                } else if phase == .idle, position.isPositionedByUser {
                    let geometry = context.geometry
                    keepsSendVisible = geometry.visibleRect.maxY >= geometry.contentSize.height - 1
                }
            }
            .onChange(of: isFocused.wrappedValue) { _, focused in
                // A second scroll request at the bottom can move the answer
                // a keyboard's height before the keyboard starts moving.
                guard focused, !keepsSendVisible else { return }
                keepsSendVisible = true
                if dynamicTypeSize.isAccessibilitySize {
                    withAnimation(keyboardAnimation) { position.scrollTo(edge: .bottom) }
                }
            }
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.top, PaeoniaSpacing.space16)
        .padding(.bottom, PaeoniaSpacing.space12)
        .animation(reduceMotion ? nil : PaeoniaMotion.panelSlide, value: hasAttachment)
        .partnerOverlayRegion(.writing)
        .onAppear { isKeyboardPresented = isFocused.wrappedValue }
        .onDisappear { viewModel.flushDraftPersistence() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { viewModel.flushDraftPersistence() }
        }
        // A sent answer keeps the layout it was sent from, so the composer does not
        // jump into the keyboard-hidden layout while the flow closes. The keyboard
        // compacts the layout, not focus, which changes before the keyboard starts
        // to move.
        .onDockedKeyboardChange { docked in
            guard visualHold == nil else { return }
            withAnimation(keyboardAnimation) { isKeyboardPresented = docked }
        }
        // Leaving the field restores the layout even when no keyboard notification
        // says so.
        .onChange(of: isFocused.wrappedValue) { _, focused in
            guard visualHold == nil, !focused else { return }
            withAnimation(keyboardAnimation) { isKeyboardPresented = false }
        }
        .onChange(of: visualHold == nil) { _, released in
            if released { isKeyboardPresented = isFocused.wrappedValue }
        }
    }

    /// Keep the same composer when text size changes mid-draft.
    /// At regular sizes only the prompt needs to scroll. At larger
    /// sizes the whole answer can grow past the keyboard.
    private func answer(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            if dynamicTypeSize.isAccessibilitySize {
                header.sentLabel.partnerOverlayRegion(.avoid)
                questionHeader(size: questionSize)
            } else {
                questionContent
            }
            composer
                .fixedSize(horizontal: false, vertical: true)
                .partnerOverlayRegion(.avoid)
                .paeoniaBannerBottomEdge(isActive: !dynamicTypeSize.isAccessibilitySize)
        }
        .frame(height: dynamicTypeSize.isAccessibilitySize ? nil : height)
    }

    private var questionContent: some View {
        // Keep the same text view as the keyboard changes the available height.
        // A long prompt can scroll without swapping the ongoing font animation.
        ScrollView {
            questionHeader(size: isKeyboardPresented ? compactQuestionSize : questionSize)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .partnerOverlayScrollContent()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .partnerOverlayRegion(.openSpace)
        .dismissesKeyboardOnTap { isFocused.wrappedValue = false }
    }

    private func questionHeader(size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Group {
                if let eyebrow {
                    Text(verbatim: eyebrow)
                } else {
                    Text(.homeDailyPromptEyebrow)
                }
            }
            .paeoniaEyebrowStyle()
            Text(verbatim: question.prompt)
                .modifier(DailyQuestionPromptFont(size: size))
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .dailyRevealMorphPart(.question, fontSize: size)
                .accessibilityIdentifier("daily.answer.question")
            header.movedStatus
        }
        .partnerOverlayRegion(.avoid)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            composerContent
                .padding(PaeoniaSpacing.space16)
                // A row that comes in with the keyboard moves with the card, instead of waiting where it ends.
                .geometryGroup()
                .environment(\.dailyAnswerComposerColors, .composer)
                .background(.paeoniaSurfacePrimary, in: shape)
                .overlay {
                    shape
                        .strokeBorder(Color.paeoniaAccentWell, lineWidth: PaeoniaRadius.strokeHairline)
                }
                .tint(.paeoniaAccentPrimary)

            if !isKeyboardPresented {
                Text(.dailyChallengeComposerSharingNote)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(maxWidth: .infinity)
                    .transition(.dailyComposerFold)
            }
        }
    }

    private var composerContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            if !question.usesCombinedCompose && question.composableAnswerKinds.count > 1 {
                DailyAnswerKindPicker(
                    kinds: question.composableAnswerKinds,
                    selection: composeKind,
                    onSelect: setComposeKind
                )
            }
            if question.usesCombinedCompose {
                combinedComposer
            } else {
                kindComposer
            }
            composerFooter
        }
    }

    private var composerFooter: some View {
        HStack {
            if isKeyboardPresented {
                Button {
                    isFocused.wrappedValue = false
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                        .font(.title3.weight(.medium))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.paeoniaPressableIcon)
                .foregroundStyle(DailyAnswerComposerColors.composer.secondary)
                .accessibilityLabel(Text(.commonHideKeyboard))
                .transition(.dailyComposerFold)
            }
            Spacer(minLength: PaeoniaSpacing.space8)
            DailyAnswerComposerSendButton(
                title: .dailyChallengeSubmitButton,
                isBusy: isSubmitting,
                isDisabled: isSubmitDisabled || isRecording,
                onSend: onSubmit
            )
        }
    }

    var isRecording: Bool {
        viewModel.recordingQuestionID == question.id
    }

    var composeKind: DailyChallengeAnswerKind? {
        visualHold?.composeKind ?? viewModel.composeKind(for: question)
    }

    var partnerChoiceSelection: UUID? {
        visualHold?.partnerChoiceUserID ?? viewModel.partnerChoiceSelection(for: question.id)
    }

    var optionChoiceSelection: DailyAnswerOption? {
        visualHold?.optionChoice ?? viewModel.optionChoiceSelection(for: question.id)
    }

    var stagedMediaData: Data? {
        visualHold?.mediaData ?? viewModel.stagedMediaData(for: question.id)
    }

    var voiceDurationMs: Int? {
        visualHold?.voiceDurationMs ?? viewModel.stagedVoiceDurationMs(for: question.id)
    }

    func setOptionChoice(_ option: DailyAnswerOption?) {
        guard visualHold == nil else { return }
        viewModel.setOptionChoice(option, for: question.id)
    }

    func setPartnerChoice(_ userID: UUID?) {
        guard visualHold == nil else { return }
        viewModel.setPartnerChoice(userID, for: question.id)
    }

    func setComposeKind(_ kind: DailyChallengeAnswerKind) {
        guard visualHold == nil else { return }
        if kind != .text { isFocused.wrappedValue = false }
        viewModel.setComposeKind(kind, for: question.id)
    }

    func stagePhoto(_ imageData: Data) {
        guard visualHold == nil else { return }
        Task { await viewModel.stagePhoto(imageData, for: question.id) }
    }

    func stageVoice(url: URL, durationMs: Int) {
        guard visualHold == nil else { return }
        viewModel.stageVoice(url: url, durationMs: durationMs, for: question.id)
    }

    func removeStagedMedia() {
        guard visualHold == nil else { return }
        viewModel.removeStagedMedia(for: question.id)
    }

    var draftBinding: Binding<String> {
        Binding(
            get: { visualHold?.text ?? viewModel.draftText(for: question.id) },
            set: {
                guard visualHold == nil else { return }
                viewModel.setDraftText($0, for: question.id)
            }
        )
    }
}

/// Sets the prompt's font through its animatable size, so the text resizes with the
/// keyboard frame by frame.
private struct DailyQuestionPromptFont: ViewModifier, Animatable {
    var size: CGFloat

    var animatableData: CGFloat {
        get { size }
        set { size = newValue }
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: .medium, design: .serif))
    }
}
