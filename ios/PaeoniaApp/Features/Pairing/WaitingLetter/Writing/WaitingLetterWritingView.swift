import SwiftUI

/// One unfinished sentence on a sheet of paper, and the envelope it goes into. Whatever is typed is
/// saved at once, so closing loses nothing.
struct WaitingLetterWritingView: View {
    let letter: WaitingLetterModel
    /// Opened from the invite screen, which the last sentence leads back to.
    var returnsToInvite = true
    /// The partner who joined since the paper was opened, by name.
    var joiner: String?
    let onClose: () -> Void

    @State private var pen = WaitingLetterPen()
    @State private var isWriting = false
    @State private var isReading = false
    /// The paper on its way into the envelope.
    @State private var flight: WaitingLetterFlight?
    /// From the tap until the next paper is laid out, a moment after the slip has landed.
    @State private var isPaperAway = false
    @State private var slipLands = false
    @State private var fold = 0.0
    @State private var travel = 0.0
    @State private var paperFrame = CGRect.zero
    @State private var envelopeFrame = CGRect.zero
    /// What the height of the paper follows from.
    @State private var room = Room()
    /// How far in an iPad window's close and resize controls reach. Zero on a full screen.
    @State private var windowControls: CGFloat = 0
    @ScaledMetric(relativeTo: .body) private var envelopeWidth: CGFloat = 190
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    nonisolated private static let page = "waitingLetter.page"
    private static let envelopeID = "waitingLetter.envelope"
    private static let paperHeight: CGFloat = 220

    private struct Room: Equatable {
        /// Between the status bar and the button or the keyboard.
        var visible: CGFloat = 0
        /// The top of the paper on the page.
        var paperTop: CGFloat = 0
        /// The choices under the paper.
        var starts: CGFloat = 0
        /// The envelope with what stands under it.
        var envelope: CGFloat = 0
    }

    /// The slips in the envelope. One on its way there is not in it yet, and the letter can go while it flies.
    private var slips: Int { max(0, letter.sentenceCount - (flight == nil ? 0 : 1)) }
    private var showsFull: Bool { letter.isFull && !isPaperAway }
    /// A pinned button at the largest text sizes would cover the words.
    private var scrollsButton: Bool { dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact }
    /// As tall as there is room for above the keyboard, and without it above the envelope and the line
    /// that says who can read this.
    private var paperHeight: CGFloat {
        guard room.visible > 0, !scrollsButton else { return Self.paperHeight }
        let below = isWriting
            ? PaeoniaSpacing.space12
            : room.starts + room.envelope + PaeoniaSpacing.space20 * 2 + PaeoniaSpacing.space8 * 2
                + PaeoniaSpacing.space4
        return min(Self.paperHeight, max(132, room.visible - room.paperTop - below))
    }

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
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure(\.visible, $0) }
            // Out here, because inside a scroll view the insets can read as zero.
            .onGeometryChange(for: CGFloat.self) { $0.containerCornerInsets.topLeading.width } action: {
                windowControls = $0
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !scrollsButton { pinnedButton { putInEnvelope(scroll) } }
            }
        }
        .background { PaeoniaGlowBackground() }
        .closesOnSwipeRight(perform: close)
        .sheet(isPresented: $isReading) {
            WaitingLetterReadingView(letter: letter)
        }
        .animation(reduceMotion ? PaeoniaMotion.stateChange : PaeoniaMotion.cardReveal, value: showsFull)
        .animation(PaeoniaMotion.keyboard, value: isWriting)
        .animation(reduceMotion ? PaeoniaMotion.stateChange : PaeoniaMotion.cardReveal, value: joiner)
    }

    // MARK: Parts

    private func page(_ putIn: @escaping () -> Void) -> some View {
        VStack(spacing: PaeoniaSpacing.space20) {
            WaitingLetterPaperTop(joiner: joiner, windowControls: windowControls, onClose: close)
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
        showsFull ? .waitingLetterWriteFullTitle : .waitingLetterRowTitle
    }

    /// Said until the first sentence is in the envelope.
    private var message: LocalizedStringResource? {
        if showsFull { return .waitingLetterWriteFullMessage }
        return slips == 0 ? .waitingLetterWriteMessage : nil
    }

    private var writing: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            paper
            VStack(spacing: PaeoniaSpacing.space8) {
                if letter.room <= 40 {
                    Text(.commonCharactersLeft(letter.room))
                        .font(PaeoniaTypography.caption)
                        .monospacedDigit()
                        .foregroundStyle(.paeoniaTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if letter.isUnsaved { WaitingLetterUnsavedNote() }
                starts
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure(\.starts, $0) }
        }
        .opacity(isPaperAway ? 0 : 1)
        .offset(y: isPaperAway ? -PaeoniaMotion.entranceRise : 0)
        .accessibilityHidden(true, isEnabled: isPaperAway)
    }

    private var paper: some View {
        WaitingLetterField(
            beginning: letter.beginning,
            words: letter.unfinished.text,
            label: String(localized: letter.beginning == nil ? placeholderOwn : .waitingLetterWriteFieldLabel),
            placeholder: letter.beginning == nil ? String(localized: placeholderOwn) : "…",
            minHeight: paperHeight,
            pen: pen,
            onWrite: letter.write,
            onFocusChange: { isWriting = $0 }
        )
        .background {
            WaitingLetterPaper()
                .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 6, y: 3)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.page)) } action: {
            paperFrame = $0
            measure(\.paperTop, $0.minY)
        }
    }

    private var placeholderOwn: LocalizedStringResource { .waitingLetterWritePlaceholderOwn }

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
            // Every beginning left would push the end of the sentence off the paper.
            .disabled(letter.anotherStart == nil)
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
                    .offset(y: slipLands ? 3 : 0)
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

            if showsFull, letter.isUnsaved {
                WaitingLetterUnsavedNote()
            } else {
                Text(kept)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measure(\.envelope, $0) }
        // The keyboard covers most of it, and half an envelope looks like a mistake.
        .opacity(isWriting && !scrollsButton ? 0 : 1)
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
        .disabled(!showsFull && (!letter.unfinished.isStarted || isPaperAway))
        .accessibilityIdentifier("waitingLetter.putIn")
    }
}

// MARK: - Actions

private extension WaitingLetterWritingView {
    /// Two layout passes can place a view a hair apart. The paper's height follows from these, so
    /// taking in every such change would lay the page out forever.
    private func measure(_ part: WritableKeyPath<Room, CGFloat>, _ height: CGFloat) {
        if abs(room[keyPath: part] - height) >= 1 { room[keyPath: part] = height }
    }

    func read() {
        guard letter.sentenceCount > 0, !isPaperAway else { return }
        pen.putDown()
        isReading = true
    }

    func close() {
        pen.putDown()
        onClose()
    }

    /// The sentence is saved first, and then the paper folds and falls into the envelope.
    func putInEnvelope(_ scroll: ScrollViewProxy) {
        guard !isPaperAway else { return }
        let paper = paperFrame
        let keyboardWasUp = isWriting
        pen.putDown()
        guard !reduceMotion, paper.height > 0 else {
            guard withAnimation(PaeoniaMotion.stateChange, { letter.putInEnvelope() }) else { return }
            announceSentence()
            PaeoniaHaptics.confirmed()
            return
        }
        let sentence = pen.drawing()
        guard letter.putInEnvelope() else { return }
        announceSentence()
        fold = 0
        travel = 0
        isPaperAway = true
        flight = WaitingLetterFlight(
            sentence: sentence, paper: paper, envelope: envelopeFrame, slip: letter.sentenceCount - 1
        )
        Task { await fly(afterKeyboard: keyboardWasUp, scroll) }
    }

    private func announceSentence() {
        AccessibilityNotification.Announcement(String(localized: .waitingLetterWriteAdded)).post()
    }

    private func fly(afterKeyboard: Bool, _ scroll: ScrollViewProxy) async {
        if afterKeyboard { try? await Task.sleep(for: .seconds(0.3)) }
        withAnimation(PaeoniaMotion.stateChange) { scroll.scrollTo(Self.envelopeID, anchor: .bottom) }
        GameSound.fold.play(in: .app)
        withAnimation(.easeInOut(duration: 0.34)) { fold = 1 }
        try? await Task.sleep(for: .seconds(0.3))
        // The page may have moved when the keyboard went.
        flight = flight.map {
            WaitingLetterFlight(sentence: $0.sentence, paper: $0.paper, envelope: envelopeFrame, slip: $0.slip)
        }
        withAnimation(.spring(duration: 0.42, bounce: 0)) { travel = 1 }
        try? await Task.sleep(for: .seconds(0.4))
        withAnimation(.spring(duration: 0.5, bounce: 0.22)) { flight = nil }
        // The slip reaches the pocket, and the envelope gives a little under it.
        try? await Task.sleep(for: .seconds(0.2))
        PaeoniaHaptics.confirmed()
        withAnimation(PaeoniaMotion.pressDown) { slipLands = true }
        try? await Task.sleep(for: .seconds(0.15))
        withAnimation(PaeoniaMotion.squishRelease) { slipLands = false }
        withAnimation(PaeoniaMotion.stateChange) { isPaperAway = false }
    }
}
