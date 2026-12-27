import PencilKit
import SwiftUI

/// Draw on the shared widget. The canvas sits on top; the tools, colors, size,
/// and the Send button sit below it, within reach of the thumb. In a window wider
/// than tall, such as an unfolded iPhone Duo, they sit in a column beside it, so
/// the canvas gets the height. Status lives in fixed-height rows, so the canvas
/// never changes size when the status does (a resize would rescale the drawing).
struct WidgetDrawingView: View {
    @State var viewModel: WidgetDrawingViewModel
    private let historyViewModel: WidgetDrawingHistoryViewModel?
    private let historyThumbnailLoader: (any WidgetRevisionThumbnailLoading)?
    private let partnerName: String
    /// Nil leaves the navigation bar to its buttons.
    private let title: LocalizedStringResource?
    let showsHistory: Bool
    private let showsShareButton: Bool
    let firstDrawing: FirstDrawingPurpose?
    private let emptyCanvasHint: LocalizedStringResource?
    /// Runs once a send has saved the drawing and its wave is over, so a flow that moves
    /// on then, such as onboarding, does not change the screen under the wave's picture.
    private let onSentDrawing: (() -> Void)?
    /// Where the canvas square is in the window, whenever it moves.
    private let onCanvasFrameChange: ((CGRect) -> Void)?
    /// False holds the canvas and the tools a little low and out of sight. Turning it
    /// true rises the canvas in, and the tools a moment later.
    private let isRisenIn: Bool
    @State var isHistoryPresented = false
    @State private var isCompositionPresented = false
    @State var isDescriptionPresented = false
    /// The width of the controls column beside the canvas, or nil while they sit below it.
    @State private var sideColumnWidth: CGFloat?
    @State private var sendButtonFrame: CGRect = .zero
    /// The last send played a wave, whose own haptic was the send's.
    @State private var sendWavePlayed = false
    @State private var sendWaveIsPlaying = false
    /// The send finished while its wave still played, so `onSentDrawing` waits for the wave.
    @State private var sentDrawingWaitsForWave = false
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(ReactionStore.self) var reactionStore: ReactionStore?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.screenWave) private var screenWave
    @AccessibilityPresentation(.media) private var showsMedia

    init(
        ownerUserID: UUID? = nil,
        coupleID: UUID? = nil,
        authorName: String? = nil,
        partnerDisplayName: String? = nil,
        viewModel: WidgetDrawingViewModel? = nil,
        historyViewModel: WidgetDrawingHistoryViewModel? = nil,
        historyThumbnailLoader: (any WidgetRevisionThumbnailLoading)? = nil,
        title: LocalizedStringResource? = .widgetDrawingTitle,
        showsHistory: Bool = true,
        showsShareButton: Bool = true,
        firstDrawing: FirstDrawingPurpose? = nil,
        emptyCanvasHint: LocalizedStringResource? = nil,
        isRisenIn: Bool = true,
        onSentDrawing: (() -> Void)? = nil,
        onCanvasFrameChange: ((CGRect) -> Void)? = nil
    ) {
        _viewModel = State(
            initialValue: viewModel ?? WidgetDrawingViewModel(
                ownerUserID: ownerUserID,
                coupleID: coupleID,
                authorName: authorName,
                live: coupleID.map { WidgetLiveDrawing(coupleID: $0, spot: .place(.drawing)) }
            )
        )
        self.historyViewModel = historyViewModel
        self.historyThumbnailLoader = historyThumbnailLoader
        self.title = title
        self.showsHistory = showsHistory
        self.showsShareButton = showsShareButton
        self.firstDrawing = firstDrawing
        self.emptyCanvasHint = emptyCanvasHint
        self.onSentDrawing = onSentDrawing
        self.onCanvasFrameChange = onCanvasFrameChange
        self.isRisenIn = isRisenIn
        partnerName = partnerDisplayName?.trimmedNonEmpty
            ?? WidgetSyncIdentityStore.shared.load().partnerDisplayName?.trimmedNonEmpty
            ?? String(localized: .pairingCelebrationPartnerName)
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView { canvasContent }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .partnerOverlayScrollContent()
            } else if let sideColumnWidth {
                sideBySideContent(columnWidth: sideColumnWidth)
            } else {
                canvasContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.top, PaeoniaSpacing.space8)
        .padding(.bottom, PaeoniaSpacing.space16)
        // A canvas wider than this makes strokes look thin once they shrink onto the widget.
        // Beside the controls, GameMetrics.maxSquare caps the canvas instead.
        .paeoniaReadableWidth(sideColumnWidth == nil ? PaeoniaSpacing.readableContentWidth : .infinity)
        // The same rule as the games' drawing screens, so every canvas moves beside its tools at one window size.
        .onGeometryChange(for: CGFloat?.self) { proxy in
            GameMetrics.isWide(proxy.size) ? GameMetrics.sideColumnWidth(in: proxy) : nil
        } action: { sideColumnWidth = $0 }
        .background(.paeoniaBackgroundSecondary)
        .navigationTitle(title.map { Text($0) } ?? Text(verbatim: ""))
        // The avatar and the buttons need the room. The name stays for VoiceOver and the back button's menu.
        .toolbar(removing: firstDrawing == nil ? .title : nil)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .preferredColorScheme(.dark)
        // Description entry happens in a sheet. Its keyboard must not resize
        // this canvas and rescale the drawing underneath the composer.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .toolbar { toolbarButtons }
        .paeoniaShareToolbar(
            showsShareButton ? viewModel.shareable : nil, keepsPlace: showsShareButton,
            identifier: "widgetDrawing.share")
        .drawingCompositionSheet(
            isPresented: $isCompositionPresented,
            drawing: viewModel.drawing, side: viewModel.currentCanvasSide(), isLocked: false,
            description: Binding(
                get: { viewModel.accessibilityText }, set: { viewModel.updateAccessibilityText($0) }
            )
        ) { viewModel.applyEdit($0) }
        .sheet(isPresented: $isDescriptionPresented) {
            WidgetDrawingDescriptionSheet(text: Binding(
                get: { viewModel.accessibilityText }, set: { viewModel.updateAccessibilityText($0) }
            ))
        }
        .sheet(isPresented: $isHistoryPresented) {
            if let historyViewModel, let historyThumbnailLoader {
                WidgetDrawingHistoryView(
                    viewModel: historyViewModel,
                    thumbnailLoader: historyThumbnailLoader
                )
                .analyticsScreen("drawing_history")
            } else {
                WidgetDrawingHistoryView()
                    .analyticsScreen("drawing_history")
            }
        }
        .task {
            // The person is now looking at the drawing, so drop any lingering
            // "partner updated the widget" alerts from Notification Center.
            await DeliveredNotifications.clear(types: ["widget_updated"])
        }
        // A partner's drawing synced in while this screen was open. With unsent
        // changes on the canvas, the header says so instead of replacing them.
        .onReceive(NotificationCenter.default.publisher(for: .paeoniaWidgetCanvasDidUpdate)) { _ in
            Task {
                await viewModel.reloadSavedDrawingFromSyncIfSafe()
                await DeliveredNotifications.clear(types: ["widget_updated"])
            }
        }
        // A drawing that was waiting for the network went out in the background.
        .onReceive(NotificationCenter.default.publisher(for: .paeoniaWidgetUploadDidFinish)) { _ in
            Task { await viewModel.refreshDelivery() }
        }
        // Catch a sync that landed while we were backgrounded.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                viewModel.startLive()
                Task {
                    await viewModel.loadSavedDrawingIfNeeded()
                    await viewModel.reloadSavedDrawingFromSyncIfSafe()
                    await viewModel.refreshDelivery()
                }
            case .background:
                viewModel.stopLive()
                viewModel.persistDraftIfNeeded()
            default:
                // Control Center or the app switcher. Stay connected, so the
                // partner's changes keep arriving.
                viewModel.persistDraftIfNeeded()
            }
        }
        .onDisappear {
            viewModel.stopLive()
            viewModel.persistDraftIfNeeded()
        }
        .modifier(WidgetDrawingPencilDoubleTap(viewModel: viewModel))
        .onChange(of: viewModel.delivery) { _, delivery in
            switch delivery {
            case .sent:
                if !sendWavePlayed { PaeoniaHaptics.drawingSaved() }
            case .waiting:
                break
            case .sending:
                // Only a send that starts plays the wave. A drawing too big to send
                // fails before this, and its error banner must not sit under a wave.
                sendWavePlayed = screenWave(from: sendButtonFrame, style: .widgetDrawingSend, onEnd: sendWaveEnded)
                sendWaveIsPlaying = sendWavePlayed
            case .idle:
                break
            }
        }
        .onChange(of: viewModel.partnerSentWhileEditing) { _, didSend in
            if didSend {
                PaeoniaHaptics.partnerDrawingReceived()
            }
        }
        .onChange(of: viewModel.saveFailure) { _, failure in
            guard let failure else {
                bannerCenter.dismiss(for: .widgetDrawingSave)
                return
            }
            showBanner(for: failure)
        }
    }

    private func sendWaveEnded() {
        sendWaveIsPlaying = false
        if sentDrawingWaitsForWave {
            sentDrawingWaitsForWave = false
            onSentDrawing?()
        }
    }

    private func showBanner(for failure: WidgetDrawingSaveFailure) {
        switch failure.reason {
        case .couldNotSave:
            bannerCenter.show(
                .error(
                    title: String(localized: .widgetDrawingSaveErrorTitle),
                    message: String(localized: .widgetDrawingSaveErrorMessage)
                ),
                for: .widgetDrawingSave
            )
        case .tooBig:
            bannerCenter.show(
                .error(
                    title: String(localized: .widgetDrawingTooBigTitle),
                    message: String(localized: .widgetDrawingTooBigMessage)
                ),
                for: .widgetDrawingSave
            )
        }
    }

    // MARK: - Canvas

    private var drawingCanvas: some View {
        GeometryReader { proxy in
            // Keyboard and sheet transitions can briefly offer less than zero
            // remaining height. Keep that layout pass out of PencilKit's geometry.
            let side = max(0, min(proxy.size.width, proxy.size.height))

            canvasView
            // PencilKit coordinates, the rasterizer source rect, previews, and
            // widget rendering all use this exact square. Constraining the UIKit
            // view itself avoids recording a wider coordinate space on devices
            // where the remaining vertical space is shorter than screen width.
            .frame(width: side, height: side)
            .overlay { liveOverlay }
            .overlay { emptyCanvasHintView }
            .overlay { WidgetDrawingSizePreview(viewModel: viewModel) }
            .overlay(alignment: .bottom) {
                if !dynamicTypeSize.isAccessibilitySize { WidgetDrawingSetAsideBar(viewModel: viewModel) }
            }
            .background(.paeoniaBackgroundPrimary)
            .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius28, style: .continuous)
                    .strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onCanvasFrameChange?($0) }
            .partnerOverlayRegion(.playfield)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            // The side is known before the saved drawing loads, so a drawing
            // from a phone with another screen size is scaled on the first try.
            .task {
                viewModel.canvasDidLayout(side: side)
                await viewModel.loadSavedDrawingIfNeeded()
                viewModel.startLive()
            }
            .onChange(of: side) { _, newSide in
                viewModel.canvasDidLayout(side: newSide)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("widgetDrawing.canvas")
        .risingIn(isRisenIn, order: 0)
    }

}

private extension WidgetDrawingView {
    // MARK: - Layout

    var canvasContent: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            WidgetDrawingCanvasHeader(viewModel: viewModel, partnerName: partnerName)
                .partnerOverlayRegion(.avoid)

            if dynamicTypeSize.isAccessibilitySize { compositionButton }

            drawingCanvas
                .frame(height: dynamicTypeSize.isAccessibilitySize ? 280 : nil)

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    WidgetDrawingSetAsideBar(viewModel: viewModel)
                }

                toolControls
                    .partnerOverlayRegion(.avoid)

                if !dynamicTypeSize.isAccessibilitySize { compositionButton.partnerOverlayRegion(.avoid) }
                controlsBelowTools
                    .partnerOverlayRegion(.avoid)
            }
            .risingIn(isRisenIn, order: 1)
        }
    }

    func sideBySideContent(columnWidth: CGFloat) -> some View {
        HStack(spacing: PaeoniaSpacing.space32) {
            drawingCanvas
                .frame(maxWidth: GameMetrics.maxSquare, maxHeight: GameMetrics.maxSquare)
            ViewThatFits(in: .vertical) {
                sideColumn
                ScrollView { sideColumn }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
            }
            .frame(width: columnWidth)
            .partnerOverlayRegion(.tools)
        }
    }

    var sideColumn: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            WidgetDrawingCanvasHeader(viewModel: viewModel, partnerName: partnerName)
            toolControls
            compositionButton
            controlsBelowTools
        }
        .risingIn(isRisenIn, order: 1)
    }

    var toolControls: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            WidgetDrawingToolControlsView(viewModel: viewModel)
            WidgetDrawingColorControlsView(viewModel: viewModel)
            WidgetDrawingSizeControlsView(viewModel: viewModel)
        }
    }

    @ViewBuilder
    var controlsBelowTools: some View {
        if showsMedia || viewModel.accessibilityText.unicodeScalars.count > 500 {
            Text(viewModel.accessibilityText.trimmedNonEmpty ?? String(localized: .drawingGeometryMissing))
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("widgetDrawing.description")
            Button { isDescriptionPresented = true } label: {
                Text(.mediaAccessibilityDrawingDescription)
                    .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                    .contentShape(Rectangle())
            }
            .tint(.paeoniaAccentPrimary)
            .accessibilityIdentifier("widgetDrawing.description.edit")
        }

        if viewModel.draftSaveFailed {
            Text(.widgetDrawingDraftSaveFailed)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(.commonTryAgain) { viewModel.retryDraftSave() }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .accessibilityIdentifier("widgetDrawing.draft.retry")
        }
        if viewModel.showsWaiting, firstDrawing == nil {
            Text(.widgetDrawingQueued)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        WidgetDrawingActions(viewModel: viewModel, sendButtonFrame: $sendButtonFrame, purpose: firstDrawing) {
            Task {
                guard await viewModel.save() else { return }
                // Finish the wave on this canvas before handing off to the next screen.
                if sendWaveIsPlaying {
                    sentDrawingWaitsForWave = true
                } else {
                    onSentDrawing?()
                }
            }
        }
    }

    var compositionButton: some View {
        DrawingCompositionButton { isCompositionPresented = true }
    }

    var canvasView: PencilKitCanvasView {
        PencilKitCanvasView(
            drawing: viewModel.drawing,
            drawingRevision: viewModel.drawingRevision,
            tool: viewModel.canvasTool,
            onCanvasReady: viewModel.bindCanvasView,
            onDrawingChange: viewModel.updateDrawing,
            onStrokeInProgressChange: viewModel.setDrawingStrokeInProgress,
            onFill: viewModel.fill,
            onDrawingApplied: viewModel.canvasDidApplyDrawing,
            onFinishRendering: viewModel.refreshDrawingFromCanvas
        )
    }

    @ViewBuilder
    var emptyCanvasHintView: some View {
        if let emptyCanvasHint {
            WidgetDrawingEmptyCanvasHint(hint: emptyCanvasHint) {
                viewModel.drawing.strokes.isEmpty && !viewModel.isDrawingStroke
            }
        }
    }

    /// The partner's strokes while they draw them.
    @ViewBuilder
    var liveOverlay: some View {
        if let live = viewModel.live {
            WidgetLiveOverlayView(live: live)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private extension View {
    /// Fades the view in from a little below when `isRisen` turns true, and back out.
    func risingIn(_ isRisen: Bool, order: Int) -> some View {
        modifier(RisingIn(isRisen: isRisen, order: order))
    }
}

private struct RisingIn: ViewModifier {
    let isRisen: Bool
    let order: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let entrance = PaeoniaMotion.entrance(order: order, reduceMotion: reduceMotion)
        content
            .animation(isRisen ? entrance : PaeoniaMotion.buttonPress) {
                $0.opacity(isRisen ? 1 : 0)
                    .offset(y: isRisen || reduceMotion ? 0 : PaeoniaMotion.entranceRise)
            }
            .allowsHitTesting(isRisen)
            .accessibilityHidden(true, isEnabled: !isRisen)
    }
}

#Preview {
    NavigationStack {
        WidgetDrawingView()
    }
    .environment(PaeoniaBannerCenter())
}
