import SwiftUI

extension EnvironmentValues {
    /// True while the daily answer flow covers the tabs. The Home card reads it to wait for
    /// the flow to close before it plays the seal moment.
    @Entry var dailyFlowIsPresented = false
}

/// Today's Daily Challenge on the Us tab and the Questions tab.
///
/// While there is something to do (and while the questions load) it is the picture card
/// with the sealed envelope (`DailyPromptHeroCard`). Once today's question is answered it is
/// a short card (`DailyPromptCompactCard`). The envelope holds the partner's answers, so it
/// opens only once they can be read. When the last answer comes in and the partner has
/// answered, the seal breaks, the envelope opens and the card shrinks. Otherwise the card
/// shrinks with the envelope still sealed, and it opens on the short card when the partner
/// answers (see `playMoment` and `playOpening`). If the card is out of sight then,
/// such as when the flow closes onto the Questions tab, the moment plays when it is next
/// seen. Until then the picture card stays, but its words and button already show the
/// answer.
///
/// The card is the source the answering flow zooms out of; its parent marks it with
/// `.matchedTransitionSource`, so the card itself appears to grow into the full-screen
/// flow when tapped.
struct DailyPromptCard: View {
    let state: DailyChallengeCardState
    /// The partner's display name, so the card names the partner instead of saying "partner".
    var partnerName: String
    /// The partner's profile photo, beside their words and on the locked partner-question rows.
    var partnerPhotoAssetID: UUID?
    /// This person's display name and photo, beside their own words.
    var ownName = String(localized: .chatsCoupleChatYou)
    var ownPhotoAssetID: UUID?
    var prefersPartnerAnswersWhenComplete = false
    /// Set on Home so a tapped locked row is the source its answer flow zooms out of.
    var zoomNamespace: Namespace.ID?
    var onAnswer: () -> Void = {}
    /// Opens the answer flow of an earlier question shown as a locked row.
    var onOpenPartnerQuestion: (UUID) -> Void = { _ in }

    private enum MomentPhase {
        case idle
        /// The card is complete but still looks active. It waits until it is in sight
        /// with the flow closed.
        case waiting
        /// The picture card's moment is playing.
        case breaking
        /// The short card's envelope is opening.
        case opening
    }

    /// How long the seal moment takes after the answer flow closes, from the wait for the
    /// zoom back to the card settling. The notification ask waits this long, so it doesn't
    /// slide up over the moment.
    static let momentLength = Duration.milliseconds(2_250)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dailyFlowIsPresented) private var flowIsPresented
    @Environment(\.dailyPromptIsInline) private var isInline
    @State private var hold = DailyPromptCardHold()
    @State private var phase = MomentPhase.idle
    @State private var sealBreak = 0.0
    @State private var envelopeOpening = DailyPromptEnvelopeOpening.closed
    /// The short card's envelope while it opens. Nil shows what the state says.
    @State private var compactOpening: DailyPromptEnvelopeOpening?
    @State private var compactSealBreak = 0.0
    /// The partner's answers became readable while the short card was up. The envelope
    /// opens when the card is next seen.
    @State private var opensWhenSeen = false
    /// Whether the last state that was not loading could read the partner's answers.
    /// Nil until one arrives, so a launch into readable answers shows them open at once.
    @State private var wasReadable: Bool?
    @State private var isOnScreen = false
    @State private var momentTask: Task<Void, Never>?

    var body: some View {
        // While the moment is pending the card draws its last active picture.
        let art = hold.art(for: state)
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
                    people: people,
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
        // view. The short card has its own envelope moment for it.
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

    private var people: DailyPromptPeople {
        DailyPromptPeople(
            me: LineAuthor(isCurrentUser: true, name: ownName, photoAssetID: ownPhotoAssetID),
            partner: LineAuthor(isCurrentUser: false, name: partnerName, photoAssetID: partnerPhotoAssetID)
        )
    }

    // MARK: Seal moment

    private func observe(_ new: DailyChallengeCardState) {
        hold.observe(new)
        if case .active = new.kind {
            envelopeOpening = .closed
            if phase == .opening {
                endOpening()
            }
            opensWhenSeen = false
            compactOpening = nil
        }
        noteReadability(new)
        if hold.isHolding(for: new) {
            if phase == .idle {
                beginMoment()
            }
        } else if phase == .waiting || phase == .breaking {
            // The day changed before the moment played. Ending it clears the hold, so
            // the new day's state is noted again.
            endMoment()
            hold.observe(new)
        }
    }

    /// The partner answered after this person's part was done, so the short card's sealed
    /// envelope opens once the card is seen. The picture card's moment opens it by itself.
    private func noteReadability(_ new: DailyChallengeCardState) {
        guard new.kind != .loading else { return }
        let isReadable = DailyPromptCardArt.partnerAnswersAreReadable(new)
        if wasReadable == false, isReadable, !hold.isHolding(for: new) {
            opensWhenSeen = true
            compactOpening = .closed
            scheduleMomentIfSeen()
        }
        wasReadable = isReadable
    }

    /// The last answer came in. The answer flow is usually still open, and it often closes
    /// onto the Questions tab, so the card keeps its sealed look until the person sees it.
    private func beginMoment() {
        phase = .waiting
        scheduleMomentIfSeen()
    }

    /// An opening that already started settles quietly. A pending one waits
    /// for the card to return, without playing a sound behind another screen.
    private func interruptMoment() {
        switch phase {
        case .breaking: endMoment()
        case .opening: endOpening()
        case .idle, .waiting:
            momentTask?.cancel()
            momentTask = nil
        }
    }

    private func scheduleMomentIfSeen() {
        guard isOnScreen, !flowIsPresented, scenePhase == .active else {
            interruptMoment()
            return
        }
        guard phase == .waiting || (phase == .idle && opensWhenSeen) else { return }
        scheduleMoment()
    }

    /// Waits for the flow's zoom back or the tab switch to land on the card, so the person
    /// sees the seal break.
    private func scheduleMoment() {
        momentTask?.cancel()
        momentTask = Task {
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            if phase == .waiting {
                await playMoment()
            } else {
                await playOpening()
            }
        }
    }

    /// This person's part is done. With the partner's answers readable, the seal breaks
    /// with a crack and a tap, the flap folds back and the letter rises. Then the card
    /// shrinks to the short card, sealed if the partner has not answered yet. With Reduce
    /// Motion nothing moves: the seal is gone at once and the card crossfades. The sound
    /// goes quiet with the silent switch. The tap stays.
    private func playMoment() async {
        phase = .breaking
        PaeoniaHaptics.crossedActionThreshold()
        GameSound.fold.play(in: .app)
        if !DailyPromptCardArt.partnerAnswersAreReadable(state) {
            try? await Task.sleep(for: .milliseconds(150))
        } else if reduceMotion {
            sealBreak = 1
            try? await Task.sleep(for: .milliseconds(150))
        } else {
            withAnimation(PaeoniaMotion.easeOut(duration: 0.4)) { sealBreak = 1 }
            guard await openEnvelope(pause: .milliseconds(600), show: { envelopeOpening = $0 }) else { return }
        }
        guard !Task.isCancelled else { return }
        let collapse = reduceMotion
            ? PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionFast)
            : PaeoniaMotion.heroMorph
        withAnimation(collapse) { endMoment() }
    }

    /// Folds the flap back once the seal is off, then lifts the letter so it shows for a
    /// beat before the card shrinks. Returns false if the moment was cancelled.
    private func openEnvelope(pause: Duration, show: (DailyPromptEnvelopeOpening) -> Void) async -> Bool {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return false }
        withAnimation(PaeoniaMotion.envelopeFlap) { show(.flapOpening) }
        try? await Task.sleep(for: .seconds(PaeoniaMotion.flapClearance))
        guard !Task.isCancelled else { return false }
        GameSound.flip.play(in: .app)
        withAnimation(.spring(duration: 0.45, bounce: 0.25)) { show(.letterOut) }
        try? await Task.sleep(for: pause)
        return !Task.isCancelled
    }

    /// The partner's answers came in after the card shrank. The short card's seal breaks,
    /// its flap folds back and the letter rises.
    private func playOpening() async {
        phase = .opening
        opensWhenSeen = false
        PaeoniaHaptics.crossedActionThreshold()
        GameSound.fold.play(in: .app)
        guard !reduceMotion else {
            endOpening()
            return
        }
        withAnimation(PaeoniaMotion.easeOut(duration: 0.4)) { compactSealBreak = 1 }
        guard await openEnvelope(pause: .milliseconds(450), show: { compactOpening = $0 }) else { return }
        endOpening()
    }

    /// Hands the short card's envelope back to the state, which has it open.
    private func endOpening() {
        momentTask?.cancel()
        momentTask = nil
        phase = .idle
        opensWhenSeen = false
        compactOpening = nil
        compactSealBreak = 0
    }

    /// Shows the card's real state.
    private func endMoment() {
        momentTask?.cancel()
        momentTask = nil
        hold.release()
        phase = .idle
        sealBreak = 0
    }
}

extension DailyPromptCard {
    /// Outside Home's map layout, the picture card or the short card, each a card of its own.
    @ViewBuilder
    fileprivate func card(art: DailyPromptCardArt, copy: DailyPromptCardCopy) -> some View {
        switch art.shape {
        case .hero:
            DailyPromptHeroCard(
                state: state,
                art: art,
                copy: copy,
                partnerPhotoAssetID: partnerPhotoAssetID,
                sealBreak: sealBreak,
                envelopeOpening: envelopeOpening,
                zoomNamespace: zoomNamespace,
                onAnswer: onAnswer,
                onOpenPartnerQuestion: onOpenPartnerQuestion
            )
            .transition(.opacity)
        case .compact:
            DailyPromptCompactCard(
                state: state,
                copy: copy,
                people: people,
                zoomNamespace: zoomNamespace,
                onAnswer: onAnswer,
                onOpenPartnerQuestion: onOpenPartnerQuestion
            )
            // No scale, so the words stay beside the envelope drawn over the spot.
            .transition(.opacity)
        }
    }

    /// One view for both shapes, so the envelope moves and shrinks into the short card, or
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
        let opening = isHero ? envelopeOpening : compactOpening ?? (art.isEnvelopeOpen ? .letterOut : .closed)
        // The short card centers all of the drawing on its spot, also the flap that stands above
        // the envelope once it is open. The envelope makes room for it as the flap folds back.
        let openFlap = isHero || opening == .closed ? 0 : spot.height * PaeoniaEnvelopeLayer.openFlapHeight
        // Drawn at one size and scaled, so it shrinks as one picture. Drawn at each
        // size, its layers come apart on the way, and the letter shows through the pocket.
        return DailyPromptSealedEnvelope(
            width: drawnWidth,
            seal: art.seal,
            sealBreak: isHero ? sealBreak : compactSealBreak,
            opening: opening
        )
        .scaleEffect(spot.width / drawnWidth, anchor: .topLeading)
        .shadow(color: isHero && isInline ? .paeoniaShadow.paeoniaShade(.soft) : .clear, radius: 14, y: 8)
        .frame(width: spot.width, height: spot.height, alignment: .topLeading)
        .offset(x: spot.minX, y: spot.minY + openFlap / 2)
        // With Reduce Motion each shape has its own envelope, and they crossfade.
        .id(reduceMotion ? art.shape : .hero)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(nil) { $0.opacity(pictureDrawsItsOwn ? 0 : 1) }
        // Not part of the loading look, since the day may turn out done and swap to the
        // short card. It arrives as a new view at the loaded shape's spot, like the words
        // beside it. A hidden envelope that stayed would grow or shrink from the loading
        // spot, a size nobody saw it at.
        .paeoniaLoadingReveal(isLoading)
    }

    /// Larger than any spot, so the envelope is only ever scaled down.
    fileprivate static let envelopeDrawnWidth: CGFloat = 240
}
