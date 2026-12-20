import SwiftUI

/// The guesser's screen from the first stroke to the result. One view covers
/// watching live, guessing on the replay and the reveal, so the answer slots and
/// the square stay where they are while the result plays.
struct DrawAndGuessGuessView: View {
    @Bindable var viewModel: DrawAndGuessViewModel

    @State private var timeline = DrawAndGuessRevealTimeline()
    @State private var replayFinished = false
    /// The wrong words whose last tile has landed. The shake, the outline, the
    /// haptic and the sound wait for it.
    @State private var landedWrongCount: Int
    @Namespace private var tileNamespace
    @AccessibilityFocusState private var isTitleFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(viewModel: DrawAndGuessViewModel) {
        self.viewModel = viewModel
        _landedWrongCount = State(initialValue: viewModel.wrongGuessCount)
    }

    private var isRevealed: Bool { viewModel.phase == .reveal }
    private var isLive: Bool { viewModel.phase == .watchingLive }
    private var canPlayReplay: Bool {
        viewModel.guessSource == .replay && viewModel.isReplayReady && viewModel.phase.allowsGuessing && !replayFinished
    }
    private var revealProgress: Int {
        [timeline.titleShown, timeline.panelShown, timeline.actionsShown].count { $0 }
    }

    var body: some View {
        // A tap anywhere skips to the settled result. It is a shortcut, and the buttons stay.
        // swiftlint:disable:next accessibility_trait_for_button
        GamePhaseLayout(scrollTrigger: revealProgress, freezesSide: isRevealed) {
            VStack(spacing: PaeoniaSpacing.space8) {
                liveRow
                DrawAndGuessReplayControls(viewModel: viewModel, canPlayReplay: canPlayReplay)
                    .disabled(isRevealed)
            }
            .modifier(GuessingRow(isRevealed: isRevealed, gridCollapsed: timeline.gridCollapsed))
        } square: { side in
            square(side: side)
        } footer: {
            footer
        } bottom: {
            bottom
        }
        .animation(PaeoniaMotion.stateChange, value: viewModel.isPartnerWaitingForMe)
        .simultaneousGesture(TapGesture().onEnded {
            if timeline.titleShown { timeline.skip() }
        })
        .onChange(of: viewModel.phase, initial: true) { _, phase in
            if phase == .reveal {
                beginReveal()
            } else if timeline.hasBegun {
                // A refused correct guess sends the same round back to guessing.
                timeline.reset()
            }
        }
        .onChange(of: timeline.titleShown) { _, shown in
            if shown, UIAccessibility.isVoiceOverRunning { isTitleFocused = true }
        }
        .onChange(of: viewModel.isReplayReady) { _, ready in
            if !ready { replayFinished = false }
        }
        .task(id: pendingWrongGuess) {
            guard let count = pendingWrongGuess, landedWrongCount != count else { return }
            if !reduceMotion { try? await Task.sleep(for: DrawAndGuessViewModel.tileFlight) }
            guard !Task.isCancelled, pendingWrongGuess == count else { return }
            landedWrongCount = count
            PaeoniaHaptics.gameWrongGuess()
            GameSound.wrong.play()
            AccessibilityNotification.Announcement(String(localized: .gamesDrawAndGuessGuessWrong)).post()
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { timeline.stop() }
        }
        .onDisappear { timeline.stop() }
        .keepsScreenAwake(isLive)
        .favoriteToolbarItem(
            viewModel.round.map { .gameRound($0.id) },
            isShown: isRevealed && timeline.actionsShown,
            identifier: "draw.reveal.star"
        )
        .paeoniaShareToolbar(timeline.actionsShown ? viewModel.shareable : nil, identifier: "draw.reveal.share")
    }

    private var pendingWrongGuess: Int? {
        viewModel.isShowingWrongGuess && viewModel.phase.allowsGuessing ? viewModel.wrongGuessCount : nil
    }

    // MARK: Square

    private func square(side: CGFloat) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            GameSquare(
                side: side,
                scale: timeline.canvasShrunk ? 0.8 : 1,
                glow: timeline.glow
            ) {
                ZStack {
                    if !timeline.isSettled {
                        DrawAndGuessReplayCanvas(
                            viewModel: viewModel, side: side, canPlayReplay: canPlayReplay,
                            onFinished: { replayFinished = true }
                        )
                    }
                    if showsRevealDrawing {
                        DrawAndGuessRevealDrawing(viewModel: viewModel, side: side)
                            .transition(.opacity)
                    }
                }
            }
            .modifier(DrawAndGuessReplayAccessibility(
                viewModel: viewModel, isDrawingShown: !showsPlaceholder, canPlayReplay: canPlayReplay
            ))
            if viewModel.settings?.playStyle == .against, !reduceMotion {
                if viewModel.speedBonus != .hidden {
                    // As wide as the straight part of the square's bottom edge, between the corners.
                    DrawAndGuessSpeedBonusLine(viewModel: viewModel, width: side - 2 * PaeoniaRadius.radius28)
                } else {
                    Color.clear.frame(height: 3)
                }
            }
        }
    }

    /// The live canvas or the replay is on screen, as `DrawAndGuessReplayCanvas` decides.
    private var showsReplay: Bool {
        let showsLive = (viewModel.guessSource == .live || isLive) && viewModel.live != nil
        return showsLive || viewModel.isReplayReady
    }

    /// The reveal shows the whole drawing over the replay. With no replay to show,
    /// such as a reveal opened after a relaunch, it takes over right away.
    private var showsRevealDrawing: Bool {
        timeline.finalDrawingShown || (isRevealed && !showsReplay)
    }

    /// The square shows the spinner, or the load error and its retry button,
    /// instead of a drawing.
    private var showsPlaceholder: Bool {
        showsRevealDrawing ? viewModel.finalDrawing == nil : !showsReplay
    }

    // MARK: Footer

    private var footer: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            if let language = viewModel.guessLanguageNotice {
                Label {
                    Text(language.guessNoticeTitle)
                } icon: {
                    Image(systemName: "globe")
                }
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .modifier(GuessingRow(isRevealed: isRevealed, gridCollapsed: timeline.gridCollapsed))
            }
            if let round = viewModel.round, round.drawingMediaAssetID != nil {
                MediaAlternativeReadout(text: round.drawingAccessibilityText, isVoice: false, isDrawing: true)
            }

            // A long answer and its tiles must scroll as one. A pinned grid would cover the
            // last row once the drawing reaches its minimum size. Keep only the actions pinned.
            VStack(spacing: PaeoniaSpacing.space12) {
                slots
                if !timeline.gridCollapsed {
                    DrawAndGuessTileGrid(viewModel: viewModel, namespace: tileNamespace)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                }
            }
            if isRevealed {
                revealSections
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var revealSections: some View {
        if let reveal = viewModel.reveal {
            DrawAndGuessRevealRows(
                viewModel: viewModel, timeline: timeline, reveal: reveal,
                title: reveal.isSolved ? .gamesDrawAndGuessRevealTitle : .gamesDrawAndGuessMissedTitle,
                isFocused: $isTitleFocused, isDrawer: false
            )
        }
    }

    // MARK: Bottom

    @ViewBuilder
    private var bottom: some View {
        if !timeline.gridCollapsed {
            DrawAndGuessGuessActions(viewModel: viewModel, isRevealed: isRevealed)
                .transition(.opacity)
        }
        if isRevealed {
            DrawAndGuessContinueButton(
                viewModel: viewModel, timeline: timeline,
                title: viewModel.isNextTurnMine ? .gamesDrawAndGuessHandoffDraw : .gamesDrawAndGuessHandoffContinue
            )
        }
    }

    // MARK: Reveal

    private func beginReveal() {
        guard let reveal = viewModel.reveal, !timeline.hasBegun else { return }
        let letters = viewModel.slots.slots.count { !$0.isGap }
        timeline.begin(
            DrawAndGuessRevealTimeline.Plan(
                kind: reveal.isSolved ? .solved : .missed,
                letterCount: letters,
                pointsAdded: viewModel.revealScore?.largestGain ?? 0
            ),
            reduceMotion: reduceMotion
        )
        if reveal.isSolved {
            let points = String(localized: .gamesDrawAndGuessPoints(reveal.pointsForMe))
            AccessibilityNotification.Announcement(
                String(localized: .gamesDrawAndGuessRevealA11Y(DrawAndGuessAnswer.display(reveal.word), points))
            ).post()
        }
    }
}

/// Keep the drawing steady when the rows above it fade. Beside the drawing,
/// give that space back to the answer and score as the letter grid leaves.
private struct GuessingRow: ViewModifier {
    let isRevealed: Bool
    let gridCollapsed: Bool
    @Environment(\.isGameSideColumn) private var sideColumn

    func body(content: Content) -> some View {
        if !sideColumn || !gridCollapsed {
            content
                .opacity(isRevealed ? 0 : 1)
                .animation(PaeoniaMotion.stateChange, value: isRevealed)
                .accessibilityHidden(isRevealed)
        }
    }
}

// MARK: - Answer slots

extension DrawAndGuessGuessView {
    private var slots: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if viewModel.round?.difficulty == .custom {
                Label {
                    Text(.gamesDrawAndGuessGuessCustomWord)
                } icon: {
                    Image(systemName: "pencil")
                }
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("draw.guess.customWord")
            }
            answerSlots
        }
    }

    private var answerSlots: some View {
        DrawAndGuessAnswerSlots(
            slots: viewModel.slots,
            timeline: timeline,
            namespace: tileNamespace,
            isRevealed: isRevealed,
            litsGreen: viewModel.reveal?.isSolved == true,
            wrongGuessCount: landedWrongCount,
            isShowingWrongGuess: viewModel.isShowingWrongGuess && landedWrongCount == viewModel.wrongGuessCount,
            removeTile: viewModel.isShowingWrongGuess || viewModel.slots.status == .correct
                ? nil : { viewModel.removeTile(atSlot: $0) }
        )
        .overlay {
            if let start = timeline.bloomStart {
                GamePetalBloom(start: start, seed: viewModel.round?.id.uuidString ?? "")
                    .frame(width: 560, height: 420)
            }
        }
        .zIndex(1)
    }
}

// MARK: - Live row

extension DrawAndGuessGuessView {
    /// The drawer is on their result screen, which shows this screen's letters and replay.
    private var isWatchedGuessing: Bool {
        viewModel.phase == .guessing && viewModel.partnerPresence == .drawing
    }

    private var liveRowText: LocalizedStringResource {
        if isLive {
            return .gamesDrawAndGuessWaitDrawing(viewModel.partnerName)
        }
        if isWatchedGuessing {
            return .gamesDrawAndGuessGuessWatchingYou(viewModel.partnerName)
        }
        return .gamesDrawAndGuessGuessDrawnBy(viewModel.partnerName)
    }

    private var liveRow: some View {
        GameLiveRow {
            GamePresenceLabel(
                player: viewModel.partner,
                text: liveRowText,
                isHere: viewModel.partnerPresence.isHere
            )
        } trailing: {
            if viewModel.speedBonus != .hidden {
                DrawAndGuessSpeedBonusLabel(viewModel: viewModel)
            }
        }
    }
}

/// The drawing is one VoiceOver element with its replay actions. While it loads
/// or cannot load, the spinner, or the error and its retry button, are reachable instead.
private struct DrawAndGuessReplayAccessibility: ViewModifier {
    let viewModel: DrawAndGuessViewModel
    let isDrawingShown: Bool
    let canPlayReplay: Bool

    private var geometryDescription: String {
        let drawing = viewModel.guessSource == .live
            ? viewModel.live?.partnerCanvasDrawing : viewModel.finalDrawing?.drawing
        guard let drawing else { return String(localized: .drawingGeometryMissing) }
        return DrawingGeometryDescription.text(drawing, side: GameCanvas.canonicalSide)
    }

    func body(content: Content) -> some View {
        content
            .drawAndGuessDrawingAccessibility(
                label: canPlayReplay
                    ? Text(.gamesDrawAndGuessGuessReplayLabel(viewModel.partnerName))
                    : Text(.gamesDrawAndGuessGuessDrawnBy(viewModel.partnerName)),
                hint: viewModel.phase.allowsGuessing ? Text(.gamesDrawAndGuessGuessReplayHint) : nil,
                isDrawingShown: isDrawingShown
            )
            .accessibilityValue(Text(geometryDescription))
            .accessibilityActions {
                if isDrawingShown, canPlayReplay {
                    Button {
                        viewModel.setFastForward(!viewModel.isFastForwarding)
                    } label: {
                        Text(.gamesDrawAndGuessGuessReplayFaster)
                    }
                    Button {
                        viewModel.showWholeDrawing()
                    } label: {
                        Text(.gamesDrawAndGuessGuessReplaySkip)
                    }
                }
            }
    }
}
