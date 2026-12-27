import SwiftUI

/// Opens the detail of one creature. The view model is made once per visit, so
/// the unfolding keeps its place when the stack redraws this screen.
struct ExquisiteCorpseHistoryDetailHost: View {
    private enum Load {
        case loading
        case loaded(ExquisiteCorpseHistoryDetailViewModel)
        case failed(PaeoniaFailure)
    }

    let history: ExquisiteCorpseHistoryViewModel
    let figureID: UUID
    @State private var load: Load

    /// A creature that is already on the phone opens at once. Any other, such as a saved
    /// creature opened right after a launch, is read first.
    init(history: ExquisiteCorpseHistoryViewModel, figureID: UUID) {
        self.history = history
        self.figureID = figureID
        _load = State(initialValue: history.makeDetail(figureID: figureID).map(Load.loaded) ?? .loading)
    }

    var body: some View {
        // The background sits under both states, so the crossfade between them does not dip.
        ZStack {
            state
        }
        .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
    }

    @ViewBuilder private var state: some View {
        switch load {
        case let .loaded(viewModel):
            ExquisiteCorpseHistoryDetailScreen(viewModel: viewModel)
        case .loading:
            placeholder {
                GameLoadingIndicator()
                    .controlSize(.large)
            }
            .task { await loadFigure() }
        case let .failed(failure):
            placeholder {
                PaeoniaLoadFailureView(
                    failure: failure,
                    offlineTitle: .gamesDrawAndGuessChooseOfflineTitle,
                    offlineMessage: .exquisiteCorpseHistoryOfflineMessage,
                    failedMessage: .exquisiteCorpseHistoryFailedMessage
                ) {
                    Button {
                        show(.loading)
                    } label: {
                        Text(.commonTryAgain)
                    }
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
                }
                .contentMargins(for: .container, edges: .horizontal)
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            }
        }
    }

    private func placeholder(@ViewBuilder content: () -> some View) -> some View {
        PaeoniaScreenScroll { content() }
            .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .preferredColorScheme(.dark)
    }

    private func loadFigure() async {
        do {
            if let figure = try await history.loadFigure(id: figureID) {
                show(.loaded(history.makeDetail(figure: figure)))
            } else if !Task.isCancelled {
                // The couple has no such creature, which no connection would fix.
                show(.failed(.other))
            }
        } catch {
            if !Task.isCancelled {
                show(.failed(PaeoniaFailure(error)))
            }
        }
    }

    /// Crossfades from the spinner or the failure to what comes next.
    private func show(_ next: Load) {
        withAnimation(PaeoniaMotion.stateChange) { load = next }
    }
}

/// A finished creature: the folded paper opens once at the pace of the reveal,
/// then shows the name and number, the date, who drew each part, and the star toggle.
struct ExquisiteCorpseHistoryDetailScreen: View {
    let viewModel: ExquisiteCorpseHistoryDetailViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The details and the note about stars, measured, so the figure gets the
    /// height that is left under them.
    @State private var textHeight: CGFloat = 0

    /// The figure never grows past this, so strokes keep their weight.
    private static let maxSide: CGFloat = 320
    private static let minSide: CGFloat = 96
    private static let replayRowHeight: CGFloat = 44

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: PaeoniaSpacing.space16) {
                    if viewModel.drawingState == .failed {
                        // Retry uses the full column. The four-part figure can be only 96 pt wide.
                        GameDrawingPlaceholder(loadFailed: true) {
                            Task { await viewModel.load(showsAtOnce: reduceMotion) }
                        }
                    } else {
                        figure(side: side(in: proxy))
                        replayRow
                    }
                    details
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                }
                .padding(.vertical, PaeoniaSpacing.space16)
                .paeoniaReadableWidth(in: proxy)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
            .gameScrollFade()
        }
        .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .preferredColorScheme(.dark)
        .favoriteToolbarItem(.corpseFigure(viewModel.figure.id), identifier: "corpse.history.star")
        .paeoniaShareToolbar(viewModel.content.shareable, keepsPlace: true, identifier: "corpse.history.share")
        .task { await viewModel.load(showsAtOnce: reduceMotion) }
        .onChange(of: reduceMotion) { _, reduced in viewModel.setReduceMotion(reduced) }
        .onChange(of: viewModel.timeline.stage) { _, stage in
            viewModel.timelineStageChanged(to: stage)
        }
        .onDisappear { viewModel.stop() }
        .accessibilityIdentifier("corpse.history.detail")
        .gameConversationToolbar(.exquisiteCorpse(viewModel.figure.id), result: .exquisiteCorpse(viewModel.figure))
    }

    // MARK: - Figure

    /// The side of one part: as wide as the space allows, and no taller than a
    /// quarter of the height left under the text, so the whole creature is in view.
    /// A tall text block (large text sizes) makes the screen scroll instead.
    private func side(in proxy: GeometryProxy) -> CGFloat {
        let width = proxy.widthInsideMargins
        // Two gaps between the three rows, the padding above and below, the replay
        // button and the figure's margin.
        let chrome = PaeoniaSpacing.space16 * 4 + Self.replayRowHeight + ExquisiteCorpseRevealCamera.margin * 2
        let fitting = (proxy.size.height - textHeight - chrome) / CGFloat(ExquisiteCorpsePartKind.allCases.count)
        return max(Self.minSide, min(Self.maxSide, width, fitting))
    }

    private func figure(side: CGFloat) -> some View {
        let height = side * CGFloat(ExquisiteCorpsePartKind.allCases.count) + ExquisiteCorpseRevealCamera.margin * 2
        let camera = ExquisiteCorpseRevealCamera(
            stage: CGSize(width: side, height: height),
            overviewHeight: height,
            viewportHeight: height,
            captionHeight: 0
        )
        // VoiceOver has "Show the whole figure" as an action on the figure instead of a tap.
        // swiftlint:disable:next accessibility_trait_for_button
        return ZStack {
            ExquisiteCorpseRevealFigure(
                player: viewModel.player,
                camera: camera,
                shot: .overview,
                openParts: viewModel.timeline.openParts,
                isLoaded: viewModel.drawingState == .ready,
                isWaiting: viewModel.drawingState == .loading,
                reduceMotion: reduceMotion,
                cameraAnimation: nil
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(figureLabel)
            .accessibilityValue(Text(viewModel.content.parts.compactMap { part in
                part.drawing.map { DrawingGeometryDescription.text($0, side: GameCanvas.canonicalSide) }
            }.joined(separator: "\n")))
            .accessibilityAddTraits(.isImage)
            .accessibilityActions {
                if viewModel.drawingState == .ready {
                    Button { viewModel.showWholeFigure() } label: { Text(.exquisiteCorpseRevealShowAll) }
                    Button { viewModel.replay() } label: { Text(.exquisiteCorpseRevealReplay) }
                }
            }
            .accessibilityIdentifier("corpse.history.figure")
        }
        .frame(width: side, height: height)
        .contentShape(Rectangle())
        .onTapGesture { viewModel.showWholeFigure() }
    }

    private var figureLabel: Text {
        viewModel.drawingState == .loading
            ? Text(.gamesDrawingLoading)
            : viewModel.content.figureAccessibilityLabel
    }

    // MARK: - Below the figure

    private var replayRow: some View {
        Button {
            viewModel.replay()
        } label: {
            Label {
                Text(.exquisiteCorpseRevealReplay)
            } icon: {
                Image(systemName: "arrow.counterclockwise")
            }
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .disabled(viewModel.drawingState != .ready)
        .accessibilityIdentifier("corpse.history.replay")
    }

    private var details: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            VStack(spacing: PaeoniaSpacing.space4) {
                Group {
                    if let name = viewModel.content.name {
                        Text(verbatim: name)
                    } else {
                        Text(.exquisiteCorpseRevealNumber(viewModel.content.number))
                    }
                }
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
                Group {
                    if viewModel.content.name != nil {
                        Text(.exquisiteCorpseRevealNumber(viewModel.content.number))
                    }
                    Text(verbatim: viewModel.dateText)
                }
                .font(PaeoniaTypography.caption)
                .monospacedDigit()
                .foregroundStyle(.paeoniaTextSecondary)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            ExquisiteCorpseRevealCredits(parts: viewModel.content.parts)
            ReactionSection(target: .exquisiteCorpseFigure(viewModel.figure.id), alignment: .center)
        }
    }
}
