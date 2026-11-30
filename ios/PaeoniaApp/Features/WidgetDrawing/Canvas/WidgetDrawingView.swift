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
    /// The "Not sent yet" pill above the canvas.
    private let showsSendStatus: Bool
    private let emptyCanvasHint: LocalizedStringResource?
    /// Runs once a send has saved the drawing and its wave is over, so a flow that moves
    /// on then, such as onboarding, does not change the screen under the wave's picture.
    private let onSentDrawing: (() -> Void)?
    /// Where the canvas square is in the window, whenever it moves.
    private let onCanvasFrameChange: ((CGRect) -> Void)?
    /// False holds the canvas and the tools a little low and out of sight. Turning it
    /// true rises the canvas in, and the tools a moment later.
    private let isRisenIn: Bool
    @State private var isCanvasRisen: Bool
    @State private var areToolsRisen: Bool
    @State var isHistoryPresented = false
    @State private var isCompositionPresented = false
    @State private var isDescriptionPresented = false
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
        viewModel: WidgetDrawingViewModel? = nil,
        historyViewModel: WidgetDrawingHistoryViewModel? = nil,
        historyThumbnailLoader: (any WidgetRevisionThumbnailLoading)? = nil,
        title: LocalizedStringResource? = .widgetDrawingTitle,
        showsHistory: Bool = true,
        showsShareButton: Bool = true,
        showsSendStatus: Bool = true,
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
        self.showsSendStatus = showsSendStatus
        self.emptyCanvasHint = emptyCanvasHint
        self.onSentDrawing = onSentDrawing
        self.onCanvasFrameChange = onCanvasFrameChange
        self.isRisenIn = isRisenIn
        _isCanvasRisen = State(initialValue: isRisenIn)
        _areToolsRisen = State(initialValue: isRisenIn)
        partnerName = WidgetSyncIdentityStore.shared.load().partnerDisplayName?.trimmedNonEmpty
            ?? String(localized: .pairingCelebrationPartnerName)
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ScrollView { canvasContent }
                    .scrollBounceBehavior(.basedOnSize)
            } else if let sideColumnWidth {
                sideBySideContent(columnWidth: sideColumnWidth)
            } else {
                canvasContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .padding(.top, PaeoniaSpacing.space8)
        .padding(.bottom, PaeoniaSpacing.space16)
        // A canvas wider than this makes strokes look thin once they shrink onto the widget.
        // Beside the controls, GameMetrics.maxSquare caps the canvas instead.
        .paeoniaReadableWidth(sideColumnWidth == nil ? PaeoniaSpacing.readableContentWidth : .infinity)
        // The same rule as the games' drawing screens, so every canvas moves beside its tools at one window size.
        .onGeometryChange(for: CGFloat?.self) { proxy in
            GameMetrics.isWide(proxy.size) ? GameMetrics.sideColumnWidth(in: proxy.size) : nil
        } action: { sideColumnWidth = $0 }
        .background(.paeoniaBackgroundSecondary)
        .paeoniaFittingNavigationTitle(title.map { Text($0) } ?? Text(verbatim: ""))
        .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .preferredColorScheme(.dark)
        // Description entry happens in a sheet. Its keyboard must not resize
        // this canvas and rescale the drawing underneath the composer.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .toolbar { toolbarButtons }
        .paeoniaShareToolbar(showsShareButton ? viewModel.shareable : nil, identifier: "widgetDrawing.share")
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
                if !sendWavePlayed { PaeoniaHaptics.drawingSent() }
            case .sending:
                // Only a send that starts plays the wave. A drawing too big to send
                // fails before this, and its error banner must not sit under a wave.
                sendWavePlayed = screenWave(from: sendButtonFrame, style: .widgetDrawingSend, onEnd: sendWaveEnded)
                sendWaveIsPlaying = sendWavePlayed
            case .idle:
                break
            }
        }
        .onChange(of: isRisenIn) { _, isRisenIn in
            let rise = PaeoniaMotion.easeOut(duration: 0.7)
            withAnimation(rise) {
                isCanvasRisen = isRisenIn
            }
            // The tools follow the canvas.
            withAnimation(rise.delay(0.1)) {
                areToolsRisen = isRisenIn
            }
        }
        .onChange(of: viewModel.partnerSentWhileEditing) { _, didSend in
            if didSend {
                PaeoniaHaptics.partnerDrawingReceived()
            }
        }
        .onChange(of: viewModel.saveFailure) { _, failure in
            guard let failure else {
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
                )
            )
        case .tooBig:
            bannerCenter.show(
                .error(
                    title: String(localized: .widgetDrawingTooBigTitle),
                    message: String(localized: .widgetDrawingTooBigMessage)
                )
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
                    .stroke(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onCanvasFrameChange?($0) }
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
        .risingIn(isCanvasRisen)
    }

}

private extension WidgetDrawingView {
    // MARK: - Layout

    var canvasContent: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            WidgetDrawingCanvasHeader(viewModel: viewModel, partnerName: partnerName, showsSendStatus: showsSendStatus)

            if dynamicTypeSize.isAccessibilitySize { compositionButton }

            drawingCanvas
                .frame(height: dynamicTypeSize.isAccessibilitySize ? 280 : nil)

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    WidgetDrawingSetAsideBar(viewModel: viewModel)
                }

                toolControls

                if !dynamicTypeSize.isAccessibilitySize { compositionButton }
                controlsBelowTools
            }
            .risingIn(areToolsRisen)
        }
    }

    func sideBySideContent(columnWidth: CGFloat) -> some View {
        HStack(spacing: PaeoniaSpacing.space32) {
            drawingCanvas
                .frame(maxWidth: GameMetrics.maxSquare, maxHeight: GameMetrics.maxSquare)
            ViewThatFits(in: .vertical) {
                sideColumn
                ScrollView { sideColumn }
                    .scrollBounceBehavior(.basedOnSize)
            }
            .frame(width: columnWidth)
        }
    }

    var sideColumn: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            WidgetDrawingCanvasHeader(viewModel: viewModel, partnerName: partnerName, showsSendStatus: showsSendStatus)
            toolControls
            compositionButton
            controlsBelowTools
        }
        .risingIn(areToolsRisen)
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
        bottomActions
    }

    var compositionButton: some View {
        DrawingCompositionButton { isCompositionPresented = true }
    }

    // MARK: - Actions

    var bottomActions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        return layout {
            Button {
                // No confirmation: undo takes a clear back.
                viewModel.clearCanvas()
                PaeoniaHaptics.destructiveActionConfirmed()
            } label: {
                Text(.widgetDrawingClearButton)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .disabled(!viewModel.canClear)

            Button {
                Task {
                    // A wave starts while the send is under way, so by the time it is done
                    // either the wave plays or none will.
                    if await viewModel.save() {
                        if sendWaveIsPlaying {
                            sentDrawingWaitsForWave = true
                        } else {
                            onSentDrawing?()
                        }
                    }
                }
            } label: {
                sendButtonLabel
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .disabled(!viewModel.canSave)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { sendButtonFrame = $0 }
            .accessibilityIdentifier("widgetDrawing.send")
            // The label crossfades between states instead of swapping in one frame. The wave's
            // picture is taken as the send starts, so Sent must be on screen at once.
            .animation(sendButtonTakenOverByWave ? nil : PaeoniaMotion.stateChange, value: sendButtonLook)
        }
    }

    var sendButtonLook: SendButtonLook {
        let label: SendButtonLabel
        // Unsent changes always offer Send, even while an older send is still
        // uploading; the newer drawing replaces it.
        if viewModel.canSave {
            label = .send
        } else {
            switch viewModel.delivery {
            case .sending: label = screenWave.isAvailable ? .sent : .sending
            case .sent: label = .sent
            case .waiting, .idle: label = .send
            }
        }
        return SendButtonLook(label: label, isEnabled: viewModel.canSave)
    }

    var sendButtonTakenOverByWave: Bool {
        viewModel.delivery == .sending && sendButtonLook.label == .sent
    }

    @ViewBuilder
    var sendButtonLabel: some View {
        switch sendButtonLook.label {
        case .send:
            Text(.widgetDrawingSaveButton)
        case .sending:
            HStack(spacing: PaeoniaSpacing.space8) {
                ProgressView()
                    .tint(.paeoniaTextInverse)
                Text(.widgetDrawingSaving)
            }
        case .sent:
            Label {
                Text(.widgetDrawingSaved)
            } icon: {
                Image(systemName: "checkmark")
                    .accessibilityHidden(true)
            }
        }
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
            WidgetDrawingEmptyCanvasHint(hint: emptyCanvasHint, viewModel: viewModel)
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

private enum SendButtonLabel { case send, sending, sent }

private struct SendButtonLook: Equatable {
    let label: SendButtonLabel
    let isEnabled: Bool
}

private extension View {
    /// Fades the view in from a little below when `isRisen` turns true, and back out.
    func risingIn(_ isRisen: Bool) -> some View {
        modifier(RisingIn(isRisen: isRisen))
    }
}

private struct RisingIn: ViewModifier {
    let isRisen: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isRisen ? 1 : 0)
            .offset(y: isRisen || reduceMotion ? 0 : PaeoniaSpacing.space40)
    }
}

#Preview {
    NavigationStack {
        WidgetDrawingView()
    }
    .environment(PaeoniaBannerCenter())
}
