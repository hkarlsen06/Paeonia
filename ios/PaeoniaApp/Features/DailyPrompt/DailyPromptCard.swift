import SwiftUI

extension EnvironmentValues {
    /// True while the daily answer flow covers the tabs. The Home card reads it to wait for
    /// the flow to close before it plays the seal moment.
    @Entry var dailyFlowIsPresented = false
}

/// Today's Daily Challenge on the Us tab and the Questions tab.
///
/// While there is something to do (and while the questions load) it is the picture card
/// with the sealed envelope (`DailyPromptHeroCard`). Once today's question is answered the
/// note for the partner's answer lies there (`DailyPromptNote`). The envelope holds the
/// partner's answers, so it opens only once they can be read. When the last answer comes in
/// and the partner has answered, the seal breaks, the envelope opens and the note comes out
/// of it (`playMoment`). Where the question has no card (`DailyPromptInlineCard`), the
/// envelope first moves to the middle. Otherwise the picture gives way to the note's empty place, and the
/// note lands there when the partner answers (`landNote`). If the card is out of sight then,
/// such as when the flow closes onto the Questions tab, the moment plays when it is next
/// seen. Until then the picture stays.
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
    }

    /// How long the seal moment takes after the answer flow closes, from the wait for the
    /// zoom back to the card settling. The notification ask waits this long, so it doesn't
    /// slide up over the moment.
    static let momentLength = Duration.milliseconds(2_550)

    /// How far the shadows of the envelope and the note reach outside the question without a card.
    static let glow = PaeoniaSpacing.space40

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dailyFlowIsPresented) private var flowIsPresented
    @Environment(\.dailyPromptIsInline) private var isInline
    @State private var hold = DailyPromptCardHold()
    @State private var phase = MomentPhase.idle
    /// Without a card the envelope first moves to the middle, where the note beside it was in the way.
    @State private var envelopeIsAlone = false
    @State private var sealBreak = 0.0
    @State private var envelopeOpening = DailyPromptEnvelopeOpening.closed
    /// In `DailyNoteSpace`.
    @State private var envelopeFrame: CGRect?
    /// The letter the note comes out as. Nil when the note takes its place without the moment.
    @State private var letter: CGRect?
    /// The partner's answers became readable while the note's place was empty. The note
    /// lands when the card is next seen.
    @State private var noteIsOnItsWay = false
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
        // of to each shape, and the card stays on screen while it changes shape.
        ZStack(alignment: .top) {
            if isInline {
                // One view for both shapes, so its parts change instead of crossfading.
                DailyPromptInlineCard(
                    state: state,
                    art: art,
                    copy: copy,
                    people: people,
                    envelopeIsAlone: envelopeIsAlone,
                    sealBreak: sealBreak,
                    envelopeOpening: envelopeOpening,
                    noteIsOnItsWay: awaitsNote,
                    letter: letter,
                    zoomNamespace: zoomNamespace,
                    onAnswer: onAnswer,
                    onOpenPartnerQuestion: onOpenPartnerQuestion
                )
            } else {
                card(art: art, copy: copy)
            }
        }
        .environment(\.dailyLetterHasLeft, letter != nil)
        .coordinateSpace(.named(DailyNoteSpace.name))
        .onPreferenceChange(DailyEnvelopeFrame.self) { envelopeFrame = $0 }
        // The partner's answer arrives while the question waits on screen, so its title and seal change in
        // view. The note lands by itself.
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

    /// True from the first frame with the partner's answer, before `noteReadability` has noted it, so the
    /// page doesn't make room for the note and take it back.
    private var awaitsNote: Bool {
        noteIsOnItsWay || (wasReadable == false && DailyPromptCardArt.partnerAnswersAreReadable(state))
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
            noteIsOnItsWay = false
            letter = nil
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

    /// The partner answered after this person's part was done, so the note lands once the card
    /// is seen. After the picture card's moment it is there already.
    private func noteReadability(_ new: DailyChallengeCardState) {
        guard new.kind != .loading else { return }
        let isReadable = DailyPromptCardArt.partnerAnswersAreReadable(new)
        if wasReadable == false, isReadable, !hold.isHolding(for: new) {
            noteIsOnItsWay = true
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
        guard phase == .waiting || (phase == .idle && noteIsOnItsWay) else { return }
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
                landNote()
            }
        }
    }

    /// This person's part is done. With the partner's answers readable, the seal breaks
    /// with a crack and a tap, the flap folds back and the letter rises. Then the letter
    /// leaves the envelope as the note. With no answer from the partner yet, the picture
    /// gives way to the note's empty place. With Reduce Motion nothing moves: the seal is
    /// gone at once and the card crossfades. The sound goes quiet with the silent switch.
    /// The tap stays.
    private func playMoment() async {
        phase = .breaking
        if isInline, !reduceMotion, DailyPromptCardArt.partnerAnswersAreReadable(state) {
            withAnimation(PaeoniaMotion.stateChange) { envelopeIsAlone = true }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
        }
        PaeoniaHaptics.crossedActionThreshold()
        GameSound.fold.play(in: .app)
        if !DailyPromptCardArt.partnerAnswersAreReadable(state) {
            try? await Task.sleep(for: .milliseconds(150))
        } else if reduceMotion {
            sealBreak = 1
            try? await Task.sleep(for: .milliseconds(150))
        } else {
            withAnimation(PaeoniaMotion.easeOut(duration: 0.4)) { sealBreak = 1 }
            guard await openEnvelope() else { return }
        }
        guard !Task.isCancelled else { return }
        let collapse = reduceMotion
            ? PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionFast)
            : PaeoniaMotion.heroMorph
        withAnimation(collapse) {
            if envelopeOpening == .letterOut { letter = envelopeFrame.map(DailyPromptEnvelope.risenLetter) }
            endMoment()
        }
    }

    /// Folds the flap back once the seal is off, then lifts the letter so it shows for a
    /// beat before it leaves. Returns false if the moment was cancelled.
    private func openEnvelope() async -> Bool {
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return false }
        withAnimation(PaeoniaMotion.envelopeFlap) { envelopeOpening = .flapOpening }
        try? await Task.sleep(for: .seconds(PaeoniaMotion.flapClearance))
        guard !Task.isCancelled else { return false }
        GameSound.flip.play(in: .app)
        withAnimation(.spring(duration: 0.45, bounce: 0.25)) { envelopeOpening = .letterOut }
        try? await Task.sleep(for: .milliseconds(600))
        return !Task.isCancelled
    }

    /// The partner's answer came in after this person's, so the note lands in its place with the
    /// sound of paper and a tap.
    private func landNote() {
        PaeoniaHaptics.crossedActionThreshold()
        GameSound.fold.play(in: .app)
        withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.cardReveal) { noteIsOnItsWay = false }
    }

    /// Shows the card's real state.
    private func endMoment() {
        momentTask?.cancel()
        momentTask = nil
        hold.release()
        phase = .idle
        envelopeIsAlone = false
        sealBreak = 0
    }
}

extension DailyPromptCard {
    /// Beside the map on a wide iPad: the picture card, or the note.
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
        case .note:
            DailyPromptNote(
                state: state,
                copy: copy,
                people: people,
                isOnItsWay: awaitsNote,
                letter: letter,
                zoomNamespace: zoomNamespace,
                onAnswer: onAnswer,
                onOpenPartnerQuestion: onOpenPartnerQuestion
            )
            .transition(letter == nil ? .opacity : .dailyNoteFromEnvelope)
            .zIndex(1)
        }
    }
}
