import SwiftUI

/// A short story with real keys: you seal a letter to your partner, Paeonia tries to
/// open it, then your partner does. Sealing really encrypts the bundled note and photo
/// with temporary keys, and each key really tries to open them. Paeonia's attempt uses
/// a key that isn't the couple's. Leaving or backgrounding drops the keys.
struct EncryptionIllustrationView: View {
    fileprivate enum Stage: Equatable {
        case note
        case sealed
        case rejected
        case opened
        case failed
    }

    @Environment(\.scenePhase) private var scenePhase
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

    /// As on the other encryption steps: at large text, in landscape or with
    /// VoiceOver, everything scrolls with the story instead of resting on it.
    private var scrollsActions: Bool {
        usesVoiceOver || dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    private var showsWire: Bool { example != nil && stage != .note && stage != .failed }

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
        .contentMargins(for: .container, edges: .horizontal)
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
                    controls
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
                controls
                    .launchEntrance(order: 1)
                wire
            }
        }
        .padding(.vertical, PaeoniaSpacing.space20)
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
    private var next: Next {
        switch stage {
        case .note: Next(title: .encryptionIllustrationSeal, symbol: "lock.fill", id: "seal", action: seal)
        case .sealed:
            Next(title: .encryptionIllustrationDifferentKey, symbol: "eye", id: "differentKey") { tryKey(.different) }
        case .rejected:
            Next(title: .encryptionIllustrationOpen, symbol: "key.horizontal.fill", id: "open") { tryKey(.matching) }
        case .opened:
            Next(title: .encryptionIllustrationRestart, symbol: "arrow.counterclockwise", id: "restart", action: reset)
        case .failed: Next(title: .commonTryAgain, id: "retry", action: reset)
        }
    }

    /// One button that changes with the story, so VoiceOver stays on it between steps.
    private var controls: some View {
        let next = next
        return Button(action: next.action) {
            if let symbol = next.symbol {
                Label { Text(next.title) } icon: { Image(systemName: symbol) }
            } else {
                Text(next.title)
            }
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .accessibilityIdentifier("encryption.illustration." + next.id)
        .disabled(story != nil)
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
            await step(.linear(duration: 0.7), after: 0) { $0.scramble = 1 }
            await step(PaeoniaMotion.envelopeFlap, after: 0.55) { $0.letterInside = true }
            await step(nil, after: 0.3) { $0.flapBehind = false }
            await step(PaeoniaMotion.envelopeFlap, after: 0) { $0.flapOpen = false }
            await step(.spring(duration: 0.4, bounce: 0.35), after: 0.3) { $0.sealOn = true }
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
                await sleep(0.3)
                feel(PaeoniaHaptics.gameWrongGuess)
                move(to: .rejected, announcing: .encryptionIllustrationRejected)
            }
            return
        }
        run {
            await step(PaeoniaMotion.stateChange, after: reduceMotion ? 0 : 0.5) { $0.sealBroken = true }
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
