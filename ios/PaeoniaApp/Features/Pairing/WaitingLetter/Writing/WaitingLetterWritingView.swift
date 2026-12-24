import SwiftUI

/// One unfinished sentence on a sheet of paper, and the envelope it goes into. Whatever is typed is
/// saved at once, so closing loses nothing.
struct WaitingLetterWritingView: View {
    let letter: WaitingLetterModel
    /// Opened from the invite screen, which the last sentence leads back to.
    var returnsToInvite = true
    let onClose: () -> Void

    @State private var words = ""
    @State private var isReading = false
    @State private var flight: WaitingLetterFlight?
    @State private var fold = 0.0
    @State private var travel = 0.0
    @State private var paperFrame = CGRect.zero
    @State private var envelopeFrame = CGRect.zero
    @FocusState private var isWriting: Bool
    @ScaledMetric(relativeTo: .body) private var envelopeWidth: CGFloat = 190
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    nonisolated private static let page = "waitingLetter.page"
    private static let envelopeID = "waitingLetter.envelope"

    /// The slips in the envelope. One on its way there is not in it yet.
    private var slips: Int { letter.sentenceCount - (flight == nil ? 0 : 1) }
    private var showsFull: Bool { letter.isFull && flight == nil }
    /// A pinned button at the largest text sizes would cover the words.
    private var scrollsButton: Bool { dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact }

    var body: some View {
        ScrollViewReader { scroll in
            PaeoniaReadableScroll(maxWidth: PaeoniaSpacing.focusedContentWidth, fillsHeight: true) {
                page { putInEnvelope(scroll) }
                    .coordinateSpace(.named(Self.page))
                    .overlay(alignment: .topLeading) {
                        if let flight {
                            WaitingLetterFlyingPaper(flight: flight, fold: fold, travel: travel)
                                // The slip that falls from here takes its place in the same frame.
                                .transition(.identity)
                        }
                    }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !scrollsButton { pinnedButton { putInEnvelope(scroll) } }
            }
        }
        .background { PaeoniaGlowBackground() }
        .closesOnSwipeRight(perform: close)
        .onChange(of: letter.unfinished.text, initial: true) { _, saved in
            if words != saved { words = saved }
        }
        .onChange(of: words) { _, typed in
            letter.write(typed)
            if letter.unfinished.text != typed { words = letter.unfinished.text }
        }
        .sheet(isPresented: $isReading) {
            WaitingLetterReadingView(letter: letter)
        }
        .animation(reduceMotion ? PaeoniaMotion.stateChange : PaeoniaMotion.cardReveal, value: showsFull)
    }

    // MARK: Parts

    private func page(_ putIn: @escaping () -> Void) -> some View {
        VStack(spacing: PaeoniaSpacing.space20) {
            closeButton
            if showsFull {
                Spacer(minLength: 0)
            }
            header
            if !showsFull {
                writing
                if scrollsButton { primaryButton(putIn) }
            }
            Spacer(minLength: PaeoniaSpacing.space4)
            envelope
            if showsFull, scrollsButton { primaryButton(putIn) }
        }
        .padding(.vertical, PaeoniaSpacing.space8)
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .background(.paeoniaSurfaceSecondary, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.paeoniaPressableCard)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel(Text(.commonClose))
        .accessibilityIdentifier("waitingLetter.close")
    }

    private var header: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .contentTransition(.opacity)
                .accessibilityAddTraits(.isHeader)

            if let message {
                Text(message)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }

    private var title: LocalizedStringResource {
        if showsFull { return .waitingLetterWriteFullTitle }
        return letter.unfinished.start == nil ? .waitingLetterWriteTitleOwn : .waitingLetterWriteTitle
    }

    /// Said until the first sentence is in the envelope.
    private var message: LocalizedStringResource? {
        if showsFull { return .waitingLetterWriteFullMessage }
        return slips == 0 ? .waitingLetterWriteMessage : nil
    }

    private var writing: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            paper
            if letter.room <= 40 {
                Text(.commonCharactersLeft(letter.room))
                    .font(PaeoniaTypography.caption)
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            starts
        }
        .opacity(flight == nil ? 1 : 0)
        .offset(y: flight == nil || reduceMotion ? 0 : -PaeoniaMotion.entranceRise)
        .accessibilityHidden(true, isEnabled: flight != nil)
    }

    private var paper: some View {
        WaitingLetterPaper(beginning: letter.beginning, onTap: { isWriting = true }) {
            PaeoniaMultilineTextField(
                text: $words,
                label: fieldLabel,
                prompt: Text(placeholder).foregroundStyle(Color.paeoniaTextInverse.paeoniaShade(.strong)),
                onReturn: { isWriting = false }
            )
            .lineLimit(1...8)
            .tint(.paeoniaAccentPressed)
            .textInputAutocapitalization(letter.beginning == nil ? .sentences : .never)
            .submitLabel(.done)
            .focused($isWriting)
            .accessibilityIdentifier("waitingLetter.field")
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.page)) } action: { paperFrame = $0 }
    }

    private var fieldLabel: LocalizedStringResource {
        letter.beginning.map { .waitingLetterWriteFieldLabel($0) } ?? .waitingLetterWritePlaceholderOwn
    }

    private var placeholder: LocalizedStringResource {
        letter.beginning == nil ? .waitingLetterWritePlaceholderOwn : .waitingLetterWritePlaceholder
    }

    private var starts: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space4))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return layout {
            Button {
                PaeoniaHaptics.selection()
                withAnimation(PaeoniaMotion.stateChange) { letter.offerAnotherStart() }
            } label: {
                Label {
                    Text(.waitingLetterWriteAnother)
                } icon: {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier("waitingLetter.another")

            if letter.unfinished.start != nil {
                Button {
                    PaeoniaHaptics.selection()
                    withAnimation(PaeoniaMotion.stateChange) { letter.useOwnWords() }
                } label: {
                    Text(.waitingLetterWriteOwn)
                }
                .accessibilityIdentifier("waitingLetter.own")
            }
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
    }

    private var envelope: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Button(action: read) {
                WaitingLetterEnvelope(width: min(envelopeWidth, 240), slips: slips)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.page)) } action: {
                        envelopeFrame = $0
                    }
                    .padding(.top, WaitingLetterEnvelope.rise(in: min(envelopeWidth, 240)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableCard)
            .allowsHitTesting(slips > 0)
            // The button under it says the same in words.
            .accessibilityHidden(true)

            if slips > 0 {
                Button(action: read) {
                    Text(.waitingLetterWriteRead)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .accessibilityIdentifier("waitingLetter.read")
                .transition(.opacity)
            }

            Text(kept)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .id(Self.envelopeID)
    }

    private var kept: LocalizedStringResource {
        // Once somebody has joined it waits for its author and nothing else.
        guard letter.coupleToGive == nil, let date = letter.deletesOn else { return .waitingLetterWriteKept }
        return .waitingLetterWriteKeptUntil(date.formatted(.dateTime.day().month(.wide)))
    }

    /// Stays above the keyboard, so the envelope is in reach while typing.
    private func pinnedButton(_ putIn: @escaping () -> Void) -> some View {
        primaryButton(putIn)
            .padding(.top, PaeoniaSpacing.space12)
            .padding(.bottom, PaeoniaSpacing.space8)
            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            .contentMargins(for: .container, edges: .horizontal)
            .onboardingBottomBarFade()
            .paeoniaBannerBottomEdge()
    }

    private func primaryButton(_ putIn: @escaping () -> Void) -> some View {
        Button(action: showsFull ? close : putIn) {
            Text(showsFull ? (returnsToInvite ? .waitingLetterWriteBack : .commonDone) : .waitingLetterWritePutIn)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .disabled(!showsFull && (!letter.unfinished.isStarted || flight != nil))
        .accessibilityIdentifier("waitingLetter.putIn")
    }
}

// MARK: - Actions

private extension WaitingLetterWritingView {
    func read() {
        guard letter.sentenceCount > 0, flight == nil else { return }
        isWriting = false
        isReading = true
    }

    func close() {
        isWriting = false
        onClose()
    }

    /// The sentence is saved first, and then the paper folds and falls into the envelope.
    func putInEnvelope(_ scroll: ScrollViewProxy) {
        guard flight == nil else { return }
        let leaving = (beginning: letter.beginning, words: words)
        let keyboardWasUp = isWriting
        isWriting = false
        guard letter.putInEnvelope() else { return }
        AccessibilityNotification.Announcement(String(localized: .waitingLetterWriteAdded)).post()
        guard !reduceMotion, paperFrame.height > 0 else {
            PaeoniaHaptics.confirmed()
            return
        }
        fold = 0
        travel = 0
        flight = WaitingLetterFlight(
            beginning: leaving.beginning, words: leaving.words, paper: paperFrame, envelope: envelopeFrame,
            slip: letter.sentenceCount - 1
        )
        Task { await fly(leaving, afterKeyboard: keyboardWasUp, scroll) }
    }

    private func fly(
        _ leaving: (beginning: String?, words: String), afterKeyboard: Bool, _ scroll: ScrollViewProxy
    ) async {
        if afterKeyboard { try? await Task.sleep(for: .seconds(0.3)) }
        withAnimation(PaeoniaMotion.stateChange) { scroll.scrollTo(Self.envelopeID, anchor: .bottom) }
        GameSound.fold.play(in: .app)
        withAnimation(.easeInOut(duration: 0.34)) { fold = 1 }
        try? await Task.sleep(for: .seconds(0.3))
        // The page may have moved when the keyboard went.
        flight = flight.map {
            WaitingLetterFlight(
                beginning: $0.beginning, words: $0.words, paper: $0.paper, envelope: envelopeFrame, slip: $0.slip
            )
        }
        withAnimation(.spring(duration: 0.42, bounce: 0)) { travel = 1 }
        try? await Task.sleep(for: .seconds(0.4))
        PaeoniaHaptics.confirmed()
        withAnimation(.spring(duration: 0.5, bounce: 0.22)) { flight = nil }
    }
}
