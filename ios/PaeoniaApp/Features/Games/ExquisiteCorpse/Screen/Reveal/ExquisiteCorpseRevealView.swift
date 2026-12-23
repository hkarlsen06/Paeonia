import SwiftUI

/// The reveal of a finished figure. The folded paper waits for the four
/// drawings, then opens one fold at a time while each part replays its strokes.
/// After the feet the view pulls back to the whole figure with the petal bloom,
/// the title, the credits and the button.
///
/// `ExquisiteCorpseRevealTimeline` runs the beats and `ExquisiteCorpseFigurePlayer`
/// replays the strokes. This view draws their state and turns touches into moves:
/// a tap shows everything at once, and a hold plays the strokes at 4x. With Reduce
/// Motion everything shows at once, and "Play again" replays the parts one by one.
///
/// Give each figure its own view (`.id(content.figureID)`). The reveal plays once
/// per creature on this phone.
struct ExquisiteCorpseRevealView: View {
    let content: ExquisiteCorpseRevealContent
    /// What this person types to name the creature, when they drew the feet.
    @Binding var nameDraft: String
    let reduceMotion: Bool
    let continuation: GameContinuation?
    let onContinue: () -> Void
    /// Called after the strokes start playing again. The view replays them itself.
    let onPlayAgain: (() -> Void)?

    @State private var timeline: ExquisiteCorpseRevealTimeline
    @State private var player: ExquisiteCorpseFigurePlayer
    /// Measured with the settled text, so the figure gets the height that is left.
    @State private var textHeight: CGFloat = 0
    @State private var isWide = false
    /// The height the reveal had before the name field took focus. The figure is
    /// laid out once and only scaled after that, so while the field has the
    /// keyboard the stage keeps this height and the keyboard covers it.
    @State private var heightWithoutKeyboard: CGFloat = 0
    @FocusState private var isNaming: Bool
    @State private var bloomStart: Date?
    @ScaledMetric(relativeTo: .body) private var captionReserve: CGFloat = 72
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// `timeline` and `player` are for previews and tests, which want to step them.
    init(
        content: ExquisiteCorpseRevealContent,
        nameDraft: Binding<String>,
        reduceMotion: Bool,
        continuation: GameContinuation? = nil,
        onContinue: @escaping () -> Void,
        onSettled: @escaping @MainActor () -> Void = {},
        onPlayAgain: (() -> Void)? = nil,
        timeline: ExquisiteCorpseRevealTimeline? = nil,
        player: ExquisiteCorpseFigurePlayer? = nil
    ) {
        self.content = content
        _nameDraft = nameDraft
        self.reduceMotion = reduceMotion
        self.continuation = continuation
        self.onContinue = onContinue
        self.onPlayAgain = onPlayAgain
        _timeline = State(initialValue: timeline ?? ExquisiteCorpseRevealTimeline(onSettled: onSettled))
        _player = State(initialValue: player ?? ExquisiteCorpseFigurePlayer())
    }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if isWide {
                    wide(proxy)
                } else {
                    narrow(proxy)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                fastForwardGlyph
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if !isNaming { heightWithoutKeyboard = height }
        }
        .partnerOverlayRegion(.writing, isActive: isNaming)
        // A tap or a hold anywhere on the reveal, while there is something to skip or speed up.
        .modifier(GameReplayGesture(
            isEnabled: isInteractive,
            isFastForwarding: player.isFastForwarding,
            setFastForward: player.setFastForward,
            onTap: showEverything
        ))
        .paeoniaBottomBar {
            if !isWide, !dynamicTypeSize.isAccessibilitySize {
                bottomBar
            }
        }
        // The share button waits for the reveal to settle, so the picture in the share
        // screen never gives away the creature before the paper has opened.
        .paeoniaShareToolbar(timeline.isSettled ? content.shareable : nil, identifier: "corpse.reveal.share")
        .onGeometryChange(for: Bool.self) { GameMetrics.isWide($0.size) } action: { isWide = $0 }
        .onChange(of: content.isReady, initial: true) { startIfReady() }
        .onChange(of: reduceMotion) { _, reduced in
            guard reduced, content.isReady else { return }
            bloomStart = nil
            showEverything()
        }
        .onChange(of: timeline.stage) { _, stage in
            if case let .playing(part) = stage {
                player.start(part)
            }
        }
        .onChange(of: timeline.showsBloom) { _, shows in
            if shows, !reduceMotion { bloomStart = .now }
        }
        .onChange(of: timeline.isSettled) { _, isSettled in
            if isSettled {
                AccessibilityNotification.Announcement(readyAnnouncement).post()
            }
        }
        .task(id: bloomStart) {
            // The bloom lasts under a second. Stop its timeline then.
            guard bloomStart != nil else { return }
            try? await Task.sleep(for: .seconds(GamePetalBloom.duration + 0.1))
            guard !Task.isCancelled else { return }
            bloomStart = nil
        }
        .onAppear {
            player.onPartFinished = { [timeline] part in
                timeline.partReplayFinished(part)
            }
        }
        .onDisappear {
            bloomStart = nil
            timeline.stop()
            player.finish()
        }
    }

    // MARK: Layouts

    /// One column that scrolls. The title and the credits take the bottom of the
    /// stage. The whole figure sits above them, and a playing part sits in the
    /// middle of the screen. At accessibility sizes the text makes the stage taller
    /// than the screen.
    private func narrow(_ proxy: GeometryProxy) -> some View {
        let size = proxy.size
        let width = min(proxy.widthInsideMargins, PaeoniaSpacing.readableContentWidth)
        let spacing = PaeoniaSpacing.space16
        let screenHeight = isNaming ? max(size.height, heightWithoutKeyboard) : size.height
        let viewport = max(0, screenHeight - GameMetrics.scrollPadding)
        let height = max(viewport, screenHeight * Self.minOverviewShare + textHeight + spacing)
        return ScrollView {
            VStack(spacing: spacing) {
                stage(
                    width: width,
                    height: height,
                    overviewHeight: height - textHeight - spacing,
                    viewportHeight: viewport
                )
                .overlay(alignment: .bottom) {
                    textBlock
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                        .modifier(RevealEntrance(isShown: timeline.showsTitle, reduceMotion: reduceMotion))
                }
                if dynamicTypeSize.isAccessibilitySize {
                    buttons
                }
            }
            .padding(.top, PaeoniaSpacing.space8)
            .padding(.bottom, PaeoniaSpacing.space16)
            .paeoniaReadableWidth(in: proxy)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .partnerOverlayScrollContent(columnWidth: PaeoniaSpacing.readableContentWidth)
        // The figure stays put while it plays. It scrolls once the reveal has settled.
        .scrollDisabled(!timeline.isSettled)
    }

    /// The unfolding stays centered until the whole creature moves beside its credits.
    private func wide(_ proxy: GeometryProxy) -> some View {
        let size = proxy.size
        let column = GameMetrics.sideColumnWidth(in: proxy)
        let width = min(GameMetrics.maxSquare,
                        max(Self.minWideStage, proxy.widthInsideMargins - column - PaeoniaSpacing.space32))
        let height = max(0, size.height - PaeoniaSpacing.space16)
        let screenHeight = isNaming ? max(size.height, heightWithoutKeyboard) : size.height
        let stageHeight = max(0, screenHeight - PaeoniaSpacing.space16)
        return HStack(spacing: PaeoniaSpacing.space32) {
            stage(width: width, height: stageHeight, overviewHeight: stageHeight, viewportHeight: screenHeight)
                .frame(height: height, alignment: .top)
                .partnerOverlayRegion(.playfield, isActive: timeline.isSettled)
                .offset(x: timeline.isZoomedOut ? 0 : (column + PaeoniaSpacing.space32) / 2)
                .animation(reduceMotion ? nil : PaeoniaMotion.celebrationReveal, value: timeline.isZoomedOut)
            // One scroll view, centered while the details fit. Two copies in a ViewThatFits would
            // swap when the keyboard comes up and take the focus away from the name field.
            ScrollView {
                wideDetails
                    .frame(minHeight: height)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .partnerOverlayScrollContent()
            .frame(width: column, height: height)
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.vertical, PaeoniaSpacing.space8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var wideDetails: some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            textBlock
                .modifier(RevealEntrance(isShown: timeline.showsTitle, reduceMotion: reduceMotion))
            buttons
                .partnerOverlayRegion(.avoid)
        }
        .padding(.vertical, PaeoniaSpacing.space12)
    }

    private var textBlock: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            VStack(spacing: PaeoniaSpacing.space12) {
                ExquisiteCorpseRevealTitle(number: content.number, name: content.name)
                ExquisiteCorpseRevealNaming(
                    naming: content.naming,
                    partnerName: content.partnerName,
                    draft: $nameDraft,
                    isFocused: $isNaming
                )
            }
            ExquisiteCorpseRevealCredits(parts: content.parts)
            ReactionSection(target: .exquisiteCorpseFigure(content.figureID), alignment: .center)
        }
        .partnerOverlayRegion(.avoid, isActive: timeline.showsTitle)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(timeline.showsTitle)
        .accessibilityHidden(!timeline.showsTitle)
    }

    // MARK: Stage

    /// The figure with its light, its petals and the caption of the part that plays.
    private func stage(width: CGFloat, height: CGFloat, overviewHeight: CGFloat, viewportHeight: CGFloat) -> some View {
        ExquisiteCorpseRevealStage(
            content: content,
            timeline: timeline,
            player: player,
            camera: ExquisiteCorpseRevealCamera(
                stage: CGSize(width: width, height: height),
                overviewHeight: overviewHeight,
                viewportHeight: viewportHeight,
                captionHeight: captionReserve
            ),
            bloomStart: bloomStart,
            reduceMotion: reduceMotion,
            canShowAll: isInteractive,
            onShowAll: showEverything,
            onPlayAgain: playAgain
        )
    }
}

// MARK: - Controls

extension ExquisiteCorpseRevealView {
    private var bottomBar: some View {
        buttons
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.vertical, PaeoniaSpacing.space8)
            .paeoniaReadableWidth()
            .background(.paeoniaBackgroundSecondary)
    }

    /// The buttons keep their space from the start, so the figure never moves
    /// when they appear.
    private var buttons: some View {
        let isShown = timeline.showsButtons
        return VStack(spacing: PaeoniaSpacing.space12) {
            Button {
                PaeoniaHaptics.gameContinued()
                onContinue()
            } label: {
                GameContinueLabel(
                    title: content.nextIsMine ? .exquisiteCorpseRevealNextHead : .exquisiteCorpseRevealContinue,
                    partnerName: content.partnerName,
                    continuation: continuation
                )
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            // The partner who drew the feet names the creature before moving on.
            .disabled(!content.naming.allowsContinue(draft: nameDraft))
            .accessibilityIdentifier("corpse.reveal.continue")
            if reduceMotion {
                Button { playAgain() } label: { Text(.exquisiteCorpseRevealReplay) }
                    .buttonStyle(PaeoniaQuietButtonStyle())
                    .accessibilityIdentifier("corpse.reveal.replay")
            }
        }
        .opacity(isShown ? 1 : 0)
        .offset(y: isShown || reduceMotion ? 0 : 18)
        .animation(reduceMotion ? nil : PaeoniaMotion.celebrationReveal, value: isShown)
        .allowsHitTesting(isShown)
        .disabled(!isShown)
        .accessibilityHidden(!isShown)
    }

    @ViewBuilder
    private var fastForwardGlyph: some View {
        if player.isFastForwarding {
            Image(systemName: "forward.fill")
                .font(.title3)
                .foregroundStyle(.paeoniaTextSecondary)
                .padding(PaeoniaSpacing.space12)
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Derived state

    /// A tap or a hold has something to do: the reveal still runs, or a replay does.
    private var isInteractive: Bool {
        timeline.canSkip || player.isPlaying
    }

    private var readyAnnouncement: String {
        guard let name = content.name else {
            return String(localized: .exquisiteCorpseRevealReadyA11Y(content.spokenCredits))
        }
        return String(localized: .exquisiteCorpseRevealReadyNamedA11Y(name, content.spokenCredits))
    }

    // MARK: Moves

    private func startIfReady() {
        guard content.isReady, !timeline.hasBegun else { return }
        player.load(content.drawings)
        if content.startsSettled {
            player.finish()
            timeline.restoreSettled()
            return
        }
        if reduceMotion {
            player.finish()
        }
        timeline.begin(reduceMotion: reduceMotion)
    }

    /// A tap or "Show the whole figure": every part in full and the settled screen.
    private func showEverything() {
        timeline.skip(reduceMotion: reduceMotion)
        player.finish()
    }

    /// "Play again" replays the strokes part by part on the settled screen, with no folds.
    private func playAgain() {
        guard timeline.isSettled, content.isReady else { return }
        player.playInSequence()
        onPlayAgain?()
    }

    // MARK: Constants

    /// The whole figure never gets less than this share of the height, so a tall text block scrolls instead.
    private static let minOverviewShare: CGFloat = 0.6
    private static let minWideStage: CGFloat = 200
}

/// The title and credits come in with a short rise. Reduce Motion fades them only.
private struct RevealEntrance: ViewModifier {
    let isShown: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown || reduceMotion ? 0 : 12)
            .animation(reduceMotion ? nil : PaeoniaMotion.celebrationReveal, value: isShown)
    }
}
