import SwiftUI

/// The reveal of a round: both cards flip, the outcome lands, and the title and
/// buttons follow. It owns the timeline and starts it when the screen opens.
///
/// - A round the person has not seen plays the whole reveal.
/// - A game whose ending the person has seen opens settled, with the trail of
///   earlier rounds above the cards.
/// - "Count it" on a near miss turns the reveal into a meld in place.
/// - A miss shows no title or buttons. A moment after the line draws, the round
///   moves on by itself and the screen flies both words into the next round, so
///   nothing on the reveal is lost. VoiceOver keeps the title and "Next round".
struct MindMeldRevealView: View {
    @Bindable var viewModel: MindMeldViewModel

    @State private var timeline = MindMeldRevealTimeline()
    /// Only a reveal that played for this person is announced to VoiceOver.
    @State private var announces = false
    @State private var lastAnnounced: MindMeldRevealOutcome?
    @State private var isWide = false
    /// The earlier rounds show only when the screen opens on a finished game, so
    /// the cards do not move when the ending is marked as seen.
    @State private var showsTrail: Bool
    @AccessibilityFocusState private var isTitleFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityPresentation(.controls) private var showsControls
    @State private var isRequestingRematch = false

    private static let cardWidth: CGFloat = 160
    private static let wideCardWidth: CGFloat = 220
    /// How long the two words of a miss stay on the cards before the round moves on.
    private static let missHold: TimeInterval = 1.4

    init(viewModel: MindMeldViewModel) {
        self.viewModel = viewModel
        _showsTrail = State(initialValue: viewModel.phase == .over)
    }

    var body: some View {
        // A tap anywhere skips to the settled result. It is a shortcut, and the buttons stay.
        // swiftlint:disable:next accessibility_trait_for_button
        GameFocusedLayout(contentWidth: PaeoniaSpacing.readableContentWidth) {
            VStack(spacing: PaeoniaSpacing.space32) {
                earlierRounds
                stage
                result
            }
            .frame(maxWidth: .infinity)
            .padding(.top, PaeoniaSpacing.space24)
        } bottom: {
            actions
        }
        .simultaneousGesture(TapGesture().onEnded {
            if timeline.canSkip { timeline.skip() }
        })
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width >= PaeoniaSpacing.readableContentWidth
        } action: { isWide = $0 }
        .onChange(of: viewModel.phase, initial: true) {
            beginIfNeeded()
        }
        .onChange(of: viewModel.revealOutcome) { old, new in
            guard timeline.hasBegun else {
                beginIfNeeded()
                return
            }
            // A partner counted the near miss, or this person did.
            if old == .near, new == .meld {
                announces = true
                timeline.meldFromNear(reduceMotion: reduceMotion)
            }
        }
        .onChange(of: shownOutcome) { _, outcome in
            guard announces, let outcome, outcome != lastAnnounced else { return }
            lastAnnounced = outcome
            announce(outcome)
        }
        .onChange(of: timeline.titleShown) { _, shown in
            guard shown else { return }
            viewModel.revealSettled()
            if UIAccessibility.isVoiceOverRunning { isTitleFocused = true }
        }
        .task(id: autoAdvances) {
            guard autoAdvances else { return }
            try? await Task.sleep(for: .seconds(Self.missHold))
            guard !Task.isCancelled else { return }
            continueToNextRound()
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { timeline.stop() }
        }
        .onDisappear { timeline.stop() }
        .accessibilityIdentifier("mindMeld.reveal")
    }

    // MARK: Timeline

    private func beginIfNeeded() {
        guard !timeline.hasBegun, let outcome = viewModel.revealOutcome else { return }
        let plan = MindMeldRevealPlan(outcome: outcome)
        switch viewModel.phase {
        case .reveal:
            announces = true
            timeline.begin(plan, reduceMotion: reduceMotion)
        case .over:
            timeline.showSettled(plan)
        default:
            break
        }
    }

    /// The outcome the cards show right now, or nil before the verdict. The text
    /// and the buttons follow the cards, so a counted near miss does not show the
    /// meld's title before the cards have merged.
    private var shownOutcome: MindMeldRevealOutcome? {
        if timeline.merged { return .meld }
        if timeline.leaning { return .near }
        if timeline.linkDrawn { return viewModel.revealOutcome }
        return nil
    }

    private func announce(_ outcome: MindMeldRevealOutcome) {
        let mine = viewModel.round?.myWord ?? ""
        let theirs = viewModel.round?.partnerWord ?? ""
        let text = outcome == .meld
            ? String(localized: .mindMeldRevealMeldAnnouncement(mine))
            : String(localized: .mindMeldRevealMissAnnouncement(mine, viewModel.partnerName, theirs))
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: Stage

    private var stage: some View {
        MindMeldRevealStage(
            me: (name: viewModel.me.name, photoAssetID: viewModel.me.photoAssetID),
            partner: (name: viewModel.partner.name, photoAssetID: viewModel.partner.photoAssetID),
            myWord: viewModel.round?.myWord ?? "",
            partnerWord: viewModel.round?.partnerWord ?? "",
            myCardFlipped: timeline.myCardFlipped,
            partnerCardFlipped: timeline.partnerCardFlipped,
            pulse: timeline.pulse,
            merged: timeline.merged,
            joined: timeline.joined,
            leaning: timeline.leaning,
            linkDrawn: timeline.linkDrawn,
            glow: timeline.glow,
            bloomStart: timeline.bloomStart,
            seed: viewModel.round?.id.uuidString ?? "",
            cardMaxWidth: isWide ? Self.wideCardWidth : Self.cardWidth,
            roundID: viewModel.round?.id
        )
    }

    /// The rounds before the last one, for a game that was over when the screen opened.
    @ViewBuilder
    private var earlierRounds: some View {
        let earlier = viewModel.resolution.trail.dropLast().map {
            (mine: $0.mine, theirs: $0.theirs, isMeld: false, isCounted: false)
        }
        if showsTrail, !earlier.isEmpty {
            MindMeldTrailView(pairs: earlier)
                .transition(.opacity)
        }
    }

    // MARK: Result

    private var result: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if timeline.titleShown, let outcome = shownOutcome, !autoAdvances {
                MindMeldRevealTitle(
                    title: title(for: outcome),
                    lines: lines(for: outcome),
                    isFocused: $isTitleFocused
                )
                .transition(reduceMotion ? .opacity : .paeoniaRise)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func lines(for outcome: MindMeldRevealOutcome) -> [MindMeldRevealTitle.Line] {
        let mine = (viewModel.round?.myWord ?? "").localizedUppercase
        let theirs = (viewModel.round?.partnerWord ?? "").localizedUppercase
        switch outcome {
        case .meld:
            return meldLines
        case .near:
            return [.init(text: Text(.mindMeldRevealNearLine(mine, theirs)))]
        case .miss:
            return [.init(text: Text(.mindMeldRevealMissLine(mine, theirs)))]
        case .gotAway:
            return [.init(text: Text(.mindMeldRevealGotAwayLine))]
        }
    }

    /// How many rounds it took, the partner's say when they counted a near miss,
    /// and a first meld or a record. The meld count is already in the toolbar,
    /// and an ordinary meld needs no numbers.
    private var meldLines: [MindMeldRevealTitle.Line] {
        let rounds = viewModel.resolution.roundNumber
        var lines = [MindMeldRevealTitle.Line(
            text: Text(rounds == 1 ? .mindMeldRevealMeldFirstTry : .mindMeldRevealMeldRounds(rounds))
        )]
        if let countedBy = viewModel.round?.countedByUserID, countedBy != viewModel.currentUserID {
            lines.append(.init(text: Text(.mindMeldRevealMeldCounted(viewModel.partnerName))))
        }
        if timeline.statsShown, let milestone {
            lines.append(.init(text: Text(milestone), isAccent: true))
        }
        return lines
    }

    /// Nothing until the server has numbered the meld.
    private var milestone: LocalizedStringResource? {
        guard let game = viewModel.game, game.state == .melded, let number = game.meldNumber else { return nil }
        if game.isRecord { return .mindMeldRevealMeldRecord }
        if number == 1 { return .mindMeldRevealMeldFirst }
        return nil
    }

    // MARK: Actions

    /// A miss in a game still in play moves on by itself once the cards show it.
    /// Keep the title and button steady while someone reads or scans the choices.
    private var autoAdvances: Bool {
        viewModel.phase == .reveal
            && shownOutcome == .miss
            && !showsControls
    }

    /// The bar keeps its place before the buttons appear, so the cards above do not move.
    @ViewBuilder
    private var actions: some View {
        if let outcome = shownOutcome ?? viewModel.revealOutcome {
            VStack(spacing: PaeoniaSpacing.space12) {
                switch outcome {
                case .miss:
                    if !autoAdvances { nextRoundButton }
                case .near:
                    if viewModel.game?.isFinished == true { playAgainButton } else { nextRoundButton }
                    if viewModel.resolution.canCount { countItButton }
                    if viewModel.game?.isFinished == true { GamePlaySomethingElseButton() }
                case .meld, .gotAway:
                    playAgainButton
                    GamePlaySomethingElseButton()
                }
            }
            .opacity(timeline.actionsShown ? 1 : 0)
            .offset(y: timeline.actionsShown || reduceMotion ? 0 : PaeoniaSpacing.space12)
            .allowsHitTesting(timeline.actionsShown)
            .accessibilityHidden(true, isEnabled: !timeline.actionsShown)
        }
    }

    private var nextRoundButton: some View {
        Button {
            continueToNextRound()
        } label: {
            continueLabel(.mindMeldRevealNext)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .accessibilityIdentifier("mindMeld.nextRound")
    }

    private func continueLabel(_ title: LocalizedStringResource) -> some View {
        GameContinueLabel(title: title, partnerName: viewModel.partnerName, continuation: viewModel.continuation)
    }

    private func continueToNextRound() {
        guard viewModel.phase == .reveal else { return }
        PaeoniaHaptics.gameContinued()
        viewModel.continueFromReveal()
    }

    private var playAgainButton: some View {
        let isBusy = isRequestingRematch || viewModel.isStartingGame
        return Button {
            // Marking the previous round seen can suspend before the new game starts.
            guard !isRequestingRematch, !viewModel.isStartingGame else { return }
            isRequestingRematch = true
            PaeoniaHaptics.gameContinued()
            Task {
                await viewModel.playAgain()
                isRequestingRematch = false
            }
        } label: {
            continueLabel(.mindMeldRevealPlayAgain)
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isBusy))
        .disabled(isBusy)
        .accessibilityIdentifier("mindMeld.playAgain")
    }

    private var countItButton: some View {
        Button {
            PaeoniaHaptics.selection()
            viewModel.countIt()
        } label: {
            Text(.mindMeldRevealNearCount)
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .accessibilityIdentifier("mindMeld.countIt")
    }
}

private extension MindMeldRevealView {
    func title(for outcome: MindMeldRevealOutcome) -> LocalizedStringResource {
        switch outcome {
        case .meld: .mindMeldRevealMeldTitle
        case .near: .mindMeldRevealNearTitle
        case .miss: .mindMeldRevealMissTitle
        case .gotAway: .mindMeldRevealGotAwayTitle
        }
    }
}

// MARK: - Title

/// "You melded!" with a line or two under it.
private struct MindMeldRevealTitle: View {
    struct Line {
        let text: Text
        /// The line stands out, such as a new record.
        var isAccent = false
    }

    let title: LocalizedStringResource
    let lines: [Line]
    var isFocused: AccessibilityFocusState<Bool>.Binding
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            Text(title)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                line.text
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(line.isAccent ? .paeoniaCelebration : .paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: PaeoniaSpacing.space8)))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityFocused(isFocused)
        .accessibilityIdentifier("mindMeld.reveal.title")
    }
}
