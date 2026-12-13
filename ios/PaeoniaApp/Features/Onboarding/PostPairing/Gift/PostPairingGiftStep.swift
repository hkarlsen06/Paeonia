import SwiftUI

/// The partner's first drawing as a gift. It waits in a sealed envelope until the
/// person taps it. The envelope jumps, the flap folds back, and the drawing slides out
/// and plays back stroke by stroke, the way the partner drew it. Holding anywhere on
/// the screen speeds it up. When the last stroke lands, petals burst and the step
/// offers to draw back, send a message or reply later. Someone who drew before joining
/// has already sent their drawing, so the step says so and offers Continue in its place.
/// A gift opened before an app kill shows the whole drawing at once.
///
/// Under Reduce Motion the envelope fades away and the finished drawing fades in.
struct PostPairingGiftStep: View {
    let model: PostPairingGiftModel
    let partnerName: String
    /// The envelope was tapped. The caller saves that the gift was opened.
    let onOpen: () -> Void
    let onDrawBack: () -> Void
    let onContinue: () -> Void
    let onMessage: () -> Void
    let onReplyLater: () -> Void

    @State private var stage: PostPairingEnvelopeStage
    /// The envelope's idle float, from 0 to 1.
    @State private var float: CGFloat = 0
    @State private var sealBloomStart: Date?
    @State private var finishBloomStart: Date?
    @State private var glow: Double
    @GestureState private var isPressing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    /// The square stops growing here, like the widget canvas, so strokes keep their weight.
    private static let maxSide: CGFloat = 340
    /// How much the square glows once the drawing is done.
    private static let restingGlow = 0.25

    init(
        model: PostPairingGiftModel,
        partnerName: String,
        onOpen: @escaping () -> Void,
        onDrawBack: @escaping () -> Void,
        onContinue: @escaping () -> Void,
        onMessage: @escaping () -> Void,
        onReplyLater: @escaping () -> Void
    ) {
        self.model = model
        self.partnerName = partnerName
        self.onOpen = onOpen
        self.onDrawBack = onDrawBack
        self.onContinue = onContinue
        self.onMessage = onMessage
        self.onReplyLater = onReplyLater
        let isOpen = model.phase == .finished
        _stage = State(initialValue: isOpen ? .cardFull : .sealed)
        _glow = State(initialValue: isOpen ? Self.restingGlow : 0)
    }

    var body: some View {
        OnboardingStepScaffold(
            title: title,
            message: message,
            placement: .standalone,
            primary: primaryAction,
            secondary: offersReply ? OnboardingStepAction(
                title: .onboardingFirstDayGiftLater, identifier: "firstDay.gift.later", action: onReplyLater
            ) : nil
        ) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: Self.maxSide)
                .overlay { GeometryReader { proxy in stageView(side: proxy.size.width) } }
                .frame(maxWidth: .infinity)
        } content: {
            if offersReply {
                Button(action: onMessage) {
                    Label { Text(.chatsCoupleChatEmpty(partnerName)) } icon: { Image(systemName: "bubble.left") }
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .accessibilityIdentifier("firstDay.gift.message")
            }
        }
        .animation(PaeoniaMotion.stateChange, value: model.phase)
        // Hold anywhere to fast-forward. A clear layer over the whole step catches the
        // press while the drawing plays, so the scroll view under it can't delay it.
        // Nothing under it takes taps then.
        .overlay {
            if model.phase == .replaying {
                Color.clear
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($isPressing) { _, state, _ in state = true }
                    )
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: isPressing) { _, pressing in
            holdChanged(pressing)
        }
        .onChange(of: shouldFloat, initial: true) { _, floats in
            let drift = PaeoniaMotion.standardCurve(duration: 2.4).repeatForever(autoreverses: true)
            withAnimation(floats ? drift : (reduceMotion ? nil : PaeoniaMotion.stateChange)) {
                float = floats ? 1 : 0
            }
        }
        .task(id: model.phase) {
            guard !Task.isCancelled, model.phase == .opening else { return }
            await openEnvelope()
        }
        .onChange(of: reduceMotion) { _, enabled in
            if enabled { settle() }
        }
        .onChange(of: model.phase) { _, phase in
            if phase == .finished {
                payoff()
            }
        }
        .onDisappear {
            model.stop()
        }
    }

    private var shouldFloat: Bool {
        model.phase == .wrapped && !reduceMotion && scenePhase == .active
    }

    private var title: LocalizedStringResource {
        model.phase == .finished
            ? .onboardingFirstDayGiftFinishedTitle(partnerName)
            : .onboardingFirstDayGiftTitle(partnerName)
    }

    private var offersReply: Bool {
        model.phase == .finished && !model.drewBeforeJoining
    }

    private var message: LocalizedStringResource? {
        switch model.phase {
        case .wrapped: .onboardingFirstDayGiftOpenHint
        case .opening: nil
        case .replaying: .onboardingFirstDayGiftHoldHint
        case .finished:
            model.drewBeforeJoining ? .onboardingFirstDayGiftSentHint(partnerName) : .onboardingFirstDayGiftReplyHint
        }
    }

    private var primaryAction: OnboardingStepAction? {
        guard model.phase == .finished else {
            return nil
        }
        return model.drewBeforeJoining
            ? OnboardingStepAction(title: .onboardingFirstDayGiftContinueButton, action: onContinue)
            : OnboardingStepAction(title: .onboardingFirstDayGiftDrawBackButton, action: onDrawBack)
    }

    // MARK: Stage

    private func stageView(side: CGFloat) -> some View {
        // `GiftAccessibility` adds the button trait while a tap still opens it,
        // which the rule cannot see.
        // swiftlint:disable:next accessibility_trait_for_button
        ZStack {
            if reduceMotion && model.phase != .wrapped {
                drawing(side: side).transition(.opacity)
            } else {
                PostPairingEnvelope(side: side, stage: stage, float: reduceMotion ? 0 : float) {
                    drawing(side: side)
                }
                .transition(.opacity)
            }
        }
        .overlay {
            if !reduceMotion { blooms }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .modifier(GiftAccessibility(model: model, partnerName: partnerName, open: open))
    }

    private func drawing(side: CGFloat) -> some View {
        GameSquare(side: side, glow: glow) {
            squareContent(side: side)
        }
    }

    private func squareContent(side: CGFloat) -> some View {
        ZStack {
            if model.phase == .replaying || model.phase == .finished {
                GameReplaySurface(frames: model.frames, side: side)
                    .allowsHitTesting(false)
            }
            if model.isFastForwarding {
                Image(systemName: "forward.fill")
                    .font(.title3)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .padding(PaeoniaSpacing.space12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var blooms: some View {
        if let sealBloomStart {
            // From the tip of the envelope's flap.
            GamePetalBloom(
                start: sealBloomStart,
                seed: "firstDay.seal",
                origin: UnitPoint(x: 0.5, y: 0.66),
                intensity: 0.6
            )
        }
        if let finishBloomStart {
            GamePetalBloom(start: finishBloomStart, seed: "firstDay.gift", origin: UnitPoint(x: 0.5, y: 0.5))
                .padding(-PaeoniaSpacing.space40)
        }
    }
}

// MARK: - Envelope and replay

extension PostPairingGiftStep {
    private func open() {
        guard model.beginOpening() else {
            return
        }
        onOpen()
        PaeoniaHaptics.giftUnwrapped()
        GameSound.fold.play(in: .app)
    }

    private func openEnvelope() async {
        if reduceMotion {
            settle()
            return
        }

        guard await playOpening() else { return }
        model.startReplay(showsAtOnce: false)
        AccessibilityNotification.Announcement(
            String(localized: .onboardingFirstDayGiftReplayAccessibility(partnerName))
        ).post()
    }

    private func settle() {
        sealBloomStart = nil
        finishBloomStart = nil
        switch model.phase {
        case .wrapped: break
        case .opening:
            stage = .cardFull
            model.startReplay(showsAtOnce: true)
        case .replaying: model.showWholeDrawing()
        case .finished: glow = Self.restingGlow
        }
    }

    /// The envelope jumps, the flap folds back, and the card slides out and grows.
    /// Returns false if the step went away meanwhile.
    private func playOpening() async -> Bool {
        withAnimation(.spring(duration: 0.3, bounce: 0.4)) {
            stage = .unsealed
        }
        sealBloomStart = Date()
        guard await sleep(0.15) else { return false }

        withAnimation(PaeoniaMotion.envelopeFlap) {
            stage = .flapOpening
        }
        guard await sleep(PaeoniaMotion.flapClearance) else { return false }
        withAnimation(PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionFast)) {
            stage = .cardInside
        }
        guard await sleep(0.2) else { return false }

        GameSound.flip.play(in: .app)
        withAnimation(.spring(duration: 0.55, bounce: 0.22)) {
            stage = .cardOut
        }
        guard await sleep(0.5) else { return false }

        withAnimation(PaeoniaMotion.celebrationReveal) {
            stage = .cardFull
        }
        // The first stroke starts while the card settles, so the empty card never sits still.
        return await sleep(PaeoniaMotion.motionDefault)
    }

    private func payoff() {
        if reduceMotion {
            glow = Self.restingGlow
        } else {
            finishBloomStart = Date()
            withAnimation(PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionFast)) {
                glow = 0.55
            }
            withAnimation(PaeoniaMotion.standardCurve(duration: 1.2).delay(PaeoniaMotion.motionFast)) {
                glow = Self.restingGlow
            }
        }
        AccessibilityNotification.Announcement(
            String(localized: .onboardingFirstDayGiftFinishedTitle(partnerName))
        ).post()
    }

    private func holdChanged(_ isPressing: Bool) {
        guard model.phase == .replaying, model.isFastForwarding != isPressing else {
            return
        }
        if isPressing {
            PaeoniaHaptics.selection()
        }
        model.setFastForward(isPressing)
    }

    /// Sleeps for `seconds`, returning false if the step went away meanwhile.
    private func sleep(_ seconds: TimeInterval) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return !Task.isCancelled && model.phase == .opening && !reduceMotion
    }
}

/// VoiceOver reads the envelope as a button that opens it, and the drawing as what
/// it is, with an action that shows all of it at once. One shape for every phase,
/// so the stage under it keeps its identity and its animations.
private struct GiftAccessibility: ViewModifier {
    let model: PostPairingGiftModel
    let partnerName: String
    let open: () -> Void

    private var isWrapped: Bool { model.phase == .wrapped }
    private var isReplaying: Bool { model.phase == .replaying }

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                isWrapped
                    ? Text(.onboardingFirstDayGiftOpenAccessibility(partnerName))
                    : Text(.onboardingFirstDayGiftReplayAccessibility(partnerName))
            )
            .accessibilityAddTraits(isWrapped ? .isButton : [])
            .accessibilityValue(
                model.phase == .wrapped || model.phase == .opening
                    ? "" : (model.accessibilityText?.trimmedNonEmpty ?? String(localized: .drawingGeometryMissing))
            )
            .accessibilityAction {
                if isWrapped {
                    open()
                }
            }
            .accessibilityActions {
                if isReplaying {
                    Button {
                        model.showWholeDrawing()
                    } label: {
                        Text(.onboardingFirstDayGiftShowWholeAction)
                    }
                }
            }
    }
}

#if DEBUG
#Preview("Gift") {
    PostPairingGiftStep(
        model: PostPairingGiftModel(
            gift: PostPairingGift(drawing: DeveloperPostPairingFixture.heart())
        ),
        partnerName: "Hjalmar",
        onOpen: {},
        onDrawBack: {},
        onContinue: {},
        onMessage: {},
        onReplyLater: {}
    )
    .preferredColorScheme(.dark)
}
#endif
