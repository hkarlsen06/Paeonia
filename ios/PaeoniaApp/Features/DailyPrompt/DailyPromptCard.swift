import SwiftUI

extension EnvironmentValues {
    /// True while the daily answer flow covers the tabs. The Home card reads it to wait for
    /// the flow to close before it plays the seal moment.
    @Entry var dailyFlowIsPresented = false
}

/// Today's Daily Challenge on the Us tab and the Questions tab.
///
/// Use the final shape as soon as the answer changes. Only the envelope
/// inside the short row waits for the answer flow to close.
struct DailyPromptCard: View {
    let state: DailyChallengeCardState
    /// The partner's display name, used by the "See %@'s answers" CTA so it names the
    /// partner instead of saying "partner".
    var partnerName: String
    /// The partner's profile photo, shown on the locked partner-question rows.
    var partnerPhotoAssetID: UUID?
    var prefersPartnerAnswersWhenComplete = false
    /// Set on Home so a tapped locked row is the source its answer flow zooms out of.
    var zoomNamespace: Namespace.ID?
    var onAnswer: () -> Void = {}
    /// Opens the answer flow of an earlier question shown as a locked row.
    var onOpenPartnerQuestion: (UUID) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dailyFlowIsPresented) private var flowIsPresented
    @Environment(\.dailyPromptIsInline) private var isInline
    /// The short row's envelope while it opens. Nil shows what the state says.
    @State private var compactOpening: DailyPromptEnvelopeOpening?
    @State private var compactSealBreak = 0.0
    /// The partner's answers became readable while the short row was up. The envelope
    /// opens when the card is next seen.
    @State private var opensWhenSeen = false
    /// Whether the last state that was not loading could read the partner's answers.
    /// Nil until one arrives, so a launch into readable answers shows them open at once.
    @State private var wasReadable: Bool?
    @State private var isOnScreen = false
    @State private var momentTask: Task<Void, Never>?

    var body: some View {
        let art = DailyPromptCardArt(state)
        let copy = DailyPromptCardCopy(
            state: state,
            partnerName: partnerName,
            prefersPartnerAnswersWhenComplete: prefersPartnerAnswersWhenComplete
        )
        // One view, not a Group, so the modifiers below apply to the card once instead
        // of to each shape: one envelope follows the spots, and the card stays on screen
        // while it changes shape.
        ZStack(alignment: .top) {
            if isInline {
                // One view for both shapes, so its parts change instead of crossfading.
                DailyPromptInlineCard(
                    state: state,
                    art: art,
                    copy: copy,
                    partnerPhotoAssetID: partnerPhotoAssetID,
                    zoomNamespace: zoomNamespace,
                    onAnswer: onAnswer,
                    onOpenPartnerQuestion: onOpenPartnerQuestion
                )
            } else {
                card(art: art, copy: copy)
            }
        }
        .overlayPreferenceValue(DailyPromptEnvelopeSpots.self) { spots in
            envelope(art: art, spots: spots, isLoading: copy.isLoading)
        }
        // The partner's answer arrives while the question waits on screen, so its title and seal change in
        // view. The short row has its own envelope moment for it.
        .animation(
            reduceMotion || art.shape != .hero ? nil : PaeoniaMotion.meaningfulMoment,
            value: state.hasPartnerAnsweredToday
        )
        .onChange(of: state, initial: true) { _, new in observe(new) }
        .onChange(of: flowIsPresented) { scheduleMomentIfSeen() }
        .onChange(of: scenePhase) { scheduleMomentIfSeen() }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { interruptMoment() }
            scheduleMomentIfSeen()
        }
        .onAppear {
            isOnScreen = true
            scheduleMomentIfSeen()
        }
        .onDisappear {
            isOnScreen = false
            interruptMoment()
        }
    }

    // MARK: Seal moment

    private func observe(_ new: DailyChallengeCardState) {
        guard new.kind != .loading else { return }
        let readable = DailyPromptCardArt.partnerAnswersAreReadable(new)
        if !readable {
            endOpening()
        } else if wasReadable == false {
            opensWhenSeen = true
            compactOpening = .closed
            scheduleMomentIfSeen()
        }
        wasReadable = readable
    }

    private func interruptMoment() {
        if momentTask != nil { endOpening() }
    }

    private func scheduleMomentIfSeen() {
        guard isOnScreen, !flowIsPresented, scenePhase == .active else {
            interruptMoment()
            return
        }
        guard opensWhenSeen else { return }
        opensWhenSeen = false
        guard !reduceMotion else {
            endOpening()
            return
        }
        momentTask = Task {
            PaeoniaHaptics.crossedActionThreshold()
            GameSound.fold.play(in: .app)
            withAnimation(PaeoniaMotion.stateChange) { compactSealBreak = 1 }
            do {
                try await Task.sleep(for: .seconds(PaeoniaMotion.motionDefault))
                withAnimation(PaeoniaMotion.envelopeFlap) { compactOpening = .flapOpening }
                try await Task.sleep(for: .seconds(PaeoniaMotion.flapClearance))
            } catch { return }
            GameSound.flip.play(in: .app)
            withAnimation(PaeoniaMotion.cardReveal) { endOpening() }
        }
    }

    private func endOpening() {
        momentTask?.cancel()
        momentTask = nil
        opensWhenSeen = false
        compactOpening = nil
        compactSealBreak = 0
    }
}

extension DailyPromptCard {
    /// Outside Home's map layout, the picture card or the short row, each a card of its own.
    @ViewBuilder
    fileprivate func card(art: DailyPromptCardArt, copy: DailyPromptCardCopy) -> some View {
        switch art.shape {
        case .hero:
            DailyPromptHeroCard(
                state: state,
                art: art,
                copy: copy,
                partnerPhotoAssetID: partnerPhotoAssetID,
                sealBreak: 0,
                envelopeOpening: .closed,
                zoomNamespace: zoomNamespace,
                onAnswer: onAnswer,
                onOpenPartnerQuestion: onOpenPartnerQuestion
            )
            .transition(.opacity)
        case .compact:
            DailyPromptCompactCard(
                state: state,
                copy: copy,
                partnerPhotoAssetID: partnerPhotoAssetID,
                zoomNamespace: zoomNamespace,
                onAnswer: onAnswer,
                onOpenPartnerQuestion: onOpenPartnerQuestion
            )
            // No scale, so the words stay beside the envelope drawn over the spot.
            .transition(.opacity)
        }
    }

    /// One view for both shapes, so the envelope moves and shrinks into the short row, or
    /// grows out of it on a new day, instead of crossfading. It follows the shown shape's
    /// `DailyPromptEnvelopeSpot`. The picture card draws its own envelope in its scene, so
    /// there this one stays hidden until the card shrinks. It then covers the picture's
    /// envelope at once and shrinks while the picture fades out under it.
    ///
    /// The spots come from the same layout pass, so the envelope is drawn on a spot or not at all.
    /// It never takes the size of the whole card while it waits for one.
    fileprivate func envelope(art: DailyPromptCardArt, spots: DailyPromptEnvelopeSpots.Value, isLoading: Bool)
        -> some View {
        GeometryReader { proxy in
            if let spot = spots[art.shape] {
                envelope(art: art, in: proxy[spot], isLoading: isLoading)
            }
        }
    }

    private func envelope(art: DailyPromptCardArt, in spot: CGRect, isLoading: Bool) -> some View {
        let isHero = art.shape == .hero
        let drawnWidth = Self.envelopeDrawnWidth
        let pictureDrawsItsOwn = isHero && !isInline
        // Drawn at one size and scaled, so it shrinks as one picture. Drawn at each
        // size, its layers come apart on the way, and the letter shows through the pocket.
        return DailyPromptSealedEnvelope(
            width: drawnWidth,
            seal: art.seal,
            sealBreak: isHero ? 0 : compactSealBreak,
            opening: isHero ? .closed : compactOpening ?? (art.isEnvelopeOpen ? .letterOut : .closed)
        )
        .scaleEffect(spot.width / drawnWidth, anchor: .topLeading)
        .shadow(color: isHero && isInline ? .paeoniaShadow.paeoniaShade(.soft) : .clear, radius: 14, y: 8)
        .frame(width: spot.width, height: spot.height, alignment: .topLeading)
        .offset(x: spot.minX, y: spot.minY)
        // With Reduce Motion each shape has its own envelope, and they crossfade.
        .id(reduceMotion ? art.shape : .hero)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(nil) { $0.opacity(pictureDrawsItsOwn ? 0 : 1) }
        // Not part of the loading look, since the day may turn out done and swap to the
        // short row. It arrives as a new view at the loaded shape's spot, like the words
        // beside it. A hidden envelope that stayed would grow or shrink from the loading
        // spot, a size nobody saw it at.
        .paeoniaLoadingReveal(isLoading)
    }

    /// Larger than any spot, so the envelope is only ever scaled down.
    fileprivate static let envelopeDrawnWidth: CGFloat = 240
}
