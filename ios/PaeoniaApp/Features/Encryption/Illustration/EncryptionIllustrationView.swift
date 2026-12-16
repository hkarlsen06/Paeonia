import SwiftUI

/// A short story with real keys: you seal a letter to your partner, Paeonia tries to
/// open it, then your partner does. Sealing really encrypts the bundled note and photo
/// with temporary keys, and each key really tries to open them. Paeonia's attempt uses
/// a key that isn't the couple's. Leaving or backgrounding drops the keys.
struct EncryptionIllustrationView: View {
    private enum ControlFocus: Hashable {
        case next
        case reserved
    }

    fileprivate enum Stage: Equatable, CaseIterable {
        case note
        case sealed
        case rejected
        case opened
        case failed
    }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var usesVoiceOver
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var sample: EncryptionIllustration.Bundled?
    @State private var example: EncryptionIllustration?
    @State private var stage = Stage.note
    @State private var pose = EncryptionLetterPose()
    /// The steps that are playing. Buttons wait for them, and leaving cancels them.
    @State private var story: Task<Void, Never>?
    /// The scroll's height between the bars, and the story line's height. Together
    /// they leave the envelope its room, so the page fits without scrolling.
    @State private var visibleHeight: CGFloat = 0
    @State private var lineHeight: CGFloat = 0
    /// Only the live button takes focus. The copies that keep the bar's room never do.
    @AccessibilityFocusState private var focus: ControlFocus?

    /// As on the other encryption steps: at large text, in landscape or with
    /// VoiceOver, everything scrolls with the story instead of resting on it.
    private var scrollsActions: Bool {
        usesVoiceOver || dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    private var showsWire: Bool { example != nil && stage != .note && stage != .failed }

    /// Side by side, "Start over" would wrap from this size on a small phone.
    private var stacksButtons: Bool { scrollsActions || dynamicTypeSize >= .xLarge }

    /// The envelope shrinks to what the line and the bar leave. Below 200 points it
    /// would be too small to read, so the page scrolls instead.
    private var sceneRoom: CGFloat {
        guard !scrollsActions, visibleHeight > 0 else { return .infinity }
        let rest = lineHeight + PaeoniaSpacing.space16 + PaeoniaSpacing.space20 * 2
        return max(visibleHeight - rest, 200)
    }

    var body: some View {
        ScrollView {
            content
        }
        .scrollBounceBehavior(.basedOnSize)
        .paeoniaBottomBar {
            if !scrollsActions {
                VStack(spacing: PaeoniaSpacing.space16) {
                    // What Paeonia would see rests above the button. Its room is kept
                    // from the start, so the letter and its line never move.
                    ZStack(alignment: .bottom) {
                        EncryptionIllustrationWire(example: nil)
                            .hidden()
                            .accessibilityHidden(true)
                        wire
                    }
                    // The buttons keep the room of their tallest step, two at the end.
                    ZStack(alignment: .bottom) {
                        ForEach(Stage.allCases, id: \.self) { stage in
                            controls(for: stage, isLive: false)
                        }
                        .hidden()
                        .accessibilityHidden(true)
                        controls(for: stage)
                    }
                }
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                .padding(.horizontal, PaeoniaSpacing.space16)
                .padding(.vertical, PaeoniaSpacing.space12)
                .onboardingBottomBarFade()
                .launchEntrance(order: 1)
            }
        }
        .screenEntranceGroup()
        .paeoniaScreenBackground()
        .navigationTitle(Text(.encryptionIllustrationTitle))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: load)
        .onChange(of: scenePhase) {
            if scenePhase == .background { reset() }
        }
        .onDisappear(perform: reset)
    }

    private var content: some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            VStack(spacing: PaeoniaSpacing.space16) {
                if let sample {
                    EncryptionLetterScene(
                        pose: pose, note: sample.sample.note, photo: sample.image,
                        noteCipher: example?.noteExcerpt ?? "",
                        photoCipher: example?.photoCipher ?? Data(), maxHeight: sceneRoom
                    )
                }
                EncryptionIllustrationStatus(status: status)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { lineHeight = $0 }
            }
            .launchEntrance(order: 0)

            if scrollsActions {
                controls(for: stage)
                    .launchEntrance(order: 1)
                wire
            }
        }
        .padding(.vertical, PaeoniaSpacing.space20)
        .contentMargins(for: .container, edges: .horizontal)
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        .background {
            // The scroll's visible height, between the navigation bar and the button's bar.
            Color.clear
                .containerRelativeFrame(.vertical)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
        }
    }

    @ViewBuilder
    private var wire: some View {
        if let example, showsWire {
            EncryptionIllustrationWire(example: example)
                .transition(.paeoniaPhase(reduceMotion: reduceMotion))
        }
    }

    private var status: EncryptionIllustrationStatus.Status {
        switch stage {
        case .note: .letter
        case .sealed: .waiting
        case .rejected: .rejected
        case .opened: .opened
        case .failed: .failed
        }
    }

    private struct Next {
        let title: LocalizedStringResource
        var symbol: String?
        let id: String
        let action: () -> Void
    }

    /// One step at a time, so the story reads in order: Paeonia first, then the partner.
    private func next(for stage: Stage) -> Next {
        switch stage {
        case .note: Next(title: .encryptionIllustrationSeal, symbol: "lock.fill", id: "seal", action: seal)
        case .sealed:
            Next(title: .encryptionIllustrationDifferentKey, symbol: "eye", id: "differentKey") { tryKey(.different) }
        case .rejected:
            Next(title: .encryptionIllustrationOpen, symbol: "key.horizontal.fill", id: "open") { tryKey(.matching) }
        case .opened: Next(title: .encryptionIllustrationDone, id: "done") { dismiss() }
        case .failed: Next(title: .commonTryAgain, id: "retry", action: reset)
        }
    }

    /// One button that changes with the story, so VoiceOver stays on it between steps.
    /// At the end, starting over joins it: beside it, or below it where they stack.
    private func controls(for stage: Stage, isLive: Bool = true) -> some View {
        let next = next(for: stage)
        let opened = stage == .opened
        let layout = stacksButtons
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        return layout {
            if opened && !stacksButtons { restart }
            Button(action: next.action) {
                if let symbol = next.symbol {
                    Label { Text(next.title) } icon: { Image(systemName: symbol) }
                } else {
                    Text(next.title)
                }
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .accessibilityIdentifier(isLive ? "encryption.illustration." + next.id : "")
            .accessibilityFocused($focus, equals: isLive ? .next : .reserved)
            if opened && stacksButtons { restart }
        }
        .disabled(story != nil)
    }

    private var restart: some View {
        Button {
            reset()
            // Starting over removes this button, so VoiceOver moves on to the next step.
            focus = .next
        } label: {
            Label { Text(.encryptionIllustrationRestart) } icon: { Image(systemName: "arrow.counterclockwise") }
        }
        .buttonStyle(PaeoniaSecondaryButtonStyle())
        .accessibilityIdentifier("encryption.illustration.restart")
        .transition(.paeoniaPhase(reduceMotion: reduceMotion))
    }
}

private extension EncryptionIllustrationView {
    func load() {
        guard sample == nil else { return }
        do {
            sample = try EncryptionIllustration.bundledSample(locale: locale)
        } catch {
            fail()
        }
    }

    /// Encrypts only now, when the person asks, so the ciphertext on the paper is
    /// what this tap made.
    func seal() {
        guard let sample, scenePhase == .active else { return }
        do {
            example = try EncryptionIllustration(sample: sample.sample, metadata: sample.metadata)
        } catch {
            fail()
            return
        }
        run {
            // The scrambled letter holds still for a moment, so it can be read as code.
            await step(.linear(duration: 0.9), after: 0) { $0.scramble = 1 }
            await step(PaeoniaMotion.envelopeFlap, after: 0.9 + 1.4) { $0.letterInside = true }
            await step(nil, after: 0.3) { $0.flapBehind = false }
            await step(PaeoniaMotion.envelopeClose, after: 0) { $0.flapOpen = false }
            await step(.spring(duration: 0.4, bounce: 0.35), after: 0.55) { $0.sealOn = true }
            feel(PaeoniaHaptics.sealPressed)
            move(to: .sealed, announcing: .encryptionIllustrationWaiting)
        }
    }

    func tryKey(_ key: EncryptionIllustration.Key) {
        guard scenePhase == .active, let example else { return }
        let outcome: EncryptionIllustration.Outcome
        do {
            outcome = try example.open(example.packet, using: key)
        } catch {
            fail()
            return
        }
        pose.attempts += 1
        pose.lastKeyMatched = outcome != .rejected
        guard case .opened = outcome else {
            run {
                // When the key reaches the seal.
                await sleep(0.4)
                feel(PaeoniaHaptics.gameWrongGuess)
                move(to: .rejected, announcing: .encryptionIllustrationRejected)
            }
            return
        }
        run {
            // Once the key has turned in the seal.
            await step(PaeoniaMotion.stateChange, after: 0.9) { $0.sealBroken = true }
            feel(PaeoniaHaptics.cardOpened)
            await step(PaeoniaMotion.envelopeFlap, after: 0.15) { $0.flapOpen = true }
            await step(nil, after: PaeoniaMotion.flapClearance) { $0.flapBehind = true }
            await step(.spring(duration: 0.5, bounce: 0.2), after: 0) { $0.letterInside = false }
            await step(.linear(duration: 0.8), after: 0.3) { $0.scramble = 0 }
            await sleep(0.8)
            feel(PaeoniaHaptics.confirmed)
            move(to: .opened, announcing: .encryptionIllustrationOpened)
        }
    }

    /// Drops both keys and puts the note back out, unsealed.
    func reset() {
        stopStory()
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { pose.unseal() }
        if sample == nil { load() }
        stage = sample == nil ? .failed : .note
    }

    func fail() {
        stopStory()
        stage = .failed
        announce(.encryptionIllustrationFailed)
    }

    func stopStory() {
        story?.cancel()
        story = nil
        example?.clear()
        example = nil
    }

    func move(to next: Stage, announcing message: LocalizedStringResource) {
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { stage = next }
        announce(message)
    }

    /// One step of the story. Under Reduce Motion every step lands at once.
    func step(
        _ animation: Animation?, after delay: TimeInterval, change: (inout EncryptionLetterPose) -> Void
    ) async {
        await sleep(delay)
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : animation) { change(&pose) }
    }

    /// A step's haptic, unless leaving has stopped the story.
    func feel(_ haptic: () -> Void) {
        guard !Task.isCancelled else { return }
        haptic()
    }

    func sleep(_ seconds: TimeInterval) async {
        guard !reduceMotion, seconds > 0 else { return }
        try? await Task.sleep(for: .seconds(seconds))
    }

    func run(_ steps: @escaping @MainActor () async -> Void) {
        story?.cancel()
        story = Task { @MainActor in
            await steps()
            if !Task.isCancelled { story = nil }
        }
    }

    func announce(_ message: LocalizedStringResource) {
        var text = message
        text.locale = locale
        AccessibilityNotification.Announcement(String(localized: text)).post()
    }
}
