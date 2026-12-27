import SwiftUI

/// The "Your mark" sheet. The person draws a small mark once, and the boards
/// print it on every piece they play. It is the drawing games' canvas and tools
/// without the colors, because each board tints the mark itself. The sheet mounts
/// its own banner, because it covers the app's.
struct BoardMarkEditorView: View {
    /// The sheet is a step on the way into the first board game. Leaving it opens
    /// the game, so it offers the initial instead of Cancel.
    let isBeforeFirstGame: Bool

    @State private var model: BoardMarkEditorModel
    @State private var isCompositionPresented = false
    @State private var isCanvasMounted = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    /// The sheet keeps the first model it gets, so a parent that builds a new model
    /// whenever it redraws cannot reset the canvas while the person draws.
    init(model: BoardMarkEditorModel, isBeforeFirstGame: Bool = false) {
        self.isBeforeFirstGame = isBeforeFirstGame
        _model = State(initialValue: model)
    }

    private var board: GameDrawingBoard { model.board }

    var body: some View {
        NavigationStack {
            layout
                .paeoniaScreenBackground(.paeoniaBackgroundSecondary)
                .navigationTitle(Text(.boardGamesMarkTitle))
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.paeoniaBackgroundSecondary, for: .navigationBar)
                // The sheet scrolls on short screens such as an iPad form sheet, so both
                // bars are opaque. Otherwise the content shows through them.
                .toolbarBackgroundVisibility(.visible, for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
                .toolbar {
                    if !isBeforeFirstGame { cancelButton }
                }
                .gameClearDrawingToolbar(board: board, identifier: "boardGames.mark.clear")
                .toolbar { PresenceToolbarItem() }
        }
        .drawingCompositionSheet(
            isPresented: $isCompositionPresented,
            drawing: board.drawing, side: board.canvasSide,
            isLocked: board.canvasSide <= 0 || model.isSaving, fixedInkColor: UIColor(cgColor: board.selectedCGColor)
        ) { board.applyEdit($0) }
        .modifier(WidgetDrawingPencilDoubleTap(viewModel: board))
        // The sheet covers the app's banner, so it mounts its own copy.
        // Otherwise a failed save would look like nothing happened.
        .paeoniaBanner(bannerCenter)
        .presentationBackground(.paeoniaBackgroundSecondary)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(model.isSaving)
        .onChange(of: model.failure) { _, failure in
            failureChanged(failure)
        }
    }

    private var layout: some View {
        GamePhaseLayout {
            VStack(spacing: PaeoniaSpacing.space12) {
                BoardMarkPreviews(style: previewStyle)
                // Large text does not fit on the canvas, and native creation stays before
                // the gesture canvas, where a swipe draws instead of scrolling.
                if dynamicTypeSize.isAccessibilitySize {
                    Text(.boardGamesMarkIntro)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    DrawingCompositionButton { isCompositionPresented = true }
                        .disabled(model.isSaving)
                }
            }
        } square: { side in
            canvas(side: side)
                .overlay { emptyCanvasHint }
        } footer: {
            GameDrawingTools(
                board: board,
                tools: [.pen, .fill, .eraser],
                showsColors: false,
                showsComposition: !dynamicTypeSize.isAccessibilitySize
            ) {
                isCompositionPresented = true
            }
            if model.failure == .tooBig {
                Text(.boardGamesMarkTooBig)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaErrorText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } bottom: {
            bottomButtons
        }
    }

    /// A sheet lays out at two or three sizes in its first moments, and PencilKit can
    /// keep showing a saved mark at the first of them. The empty square holds the place
    /// until the size is final, so the canvas gets the mark once, at the right size.
    private func canvas(side: CGFloat) -> some View {
        ZStack {
            if isCanvasMounted {
                GameDrawingCanvas(
                    board: board,
                    side: side,
                    onCanvasReady: board.bindCanvasView,
                    identifier: "boardGames.mark.canvas"
                )
            } else {
                GameSquare(side: side) { Color.clear }
            }
        }
        .task(id: side) {
            guard !isCanvasMounted else { return }
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            board.canvasDidLayout(side: side)
            isCanvasMounted = true
        }
    }

    @ViewBuilder
    private var emptyCanvasHint: some View {
        if !dynamicTypeSize.isAccessibilitySize {
            WidgetDrawingEmptyCanvasHint(hint: .boardGamesMarkIntro) {
                board.isEmpty && !board.isStrokeInProgress
            }
        }
    }

    private var cancelButton: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button {
                dismiss()
            } label: {
                Text(.commonCancel)
            }
            .disabled(model.isSaving)
            .accessibilityIdentifier("boardGames.mark.cancel")
            .tint(.paeoniaTextPrimary)
        }
    }

    private var previewStyle: BoardPieceStyle {
        BoardPieceStyle(color: model.color, mark: model.previewMark, initial: model.initial, owner: .one)
    }

    // MARK: Buttons

    private var bottomButtons: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Button {
                Task { if await model.save() { close() } }
            } label: {
                Text(.boardGamesMarkSave)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: model.isSaving))
            .disabled(!model.canSave)
            .accessibilityIdentifier("boardGames.mark.save")

            if isBeforeFirstGame {
                // The pieces already show the initial, so there is nothing to save.
                useInitialButton { dismiss() }
                    .accessibilityIdentifier("boardGames.mark.cancel")
            } else if model.hasSavedMark {
                useInitialButton {
                    Task { if await model.useInitial() { close() } }
                }
                .accessibilityIdentifier("boardGames.mark.useInitial")
            }
        }
    }

    private func useInitialButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(.boardGamesMarkUseInitial)
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .disabled(model.isSaving)
    }

    private func close() {
        bannerCenter.dismiss(for: .boardMark)
        dismiss()
    }

    // MARK: Failures

    /// A failed save goes to the banner, which the model then forgets. The
    /// too-big line shows inline, so VoiceOver gets it read out here.
    private func failureChanged(_ failure: BoardMarkEditorModel.Failure?) {
        switch failure {
        case .couldNotSave(let reason):
            let message: LocalizedStringResource = reason == .offline
                ? .boardGamesMarkSaveError
                : .boardGamesMarkSaveFailed
            bannerCenter.show(.error(message: String(localized: message), timing: .forFailure(reason)), for: .boardMark)
            model.clearFailure()
        case .tooBig:
            AccessibilityNotification.Announcement(String(localized: .boardGamesMarkTooBig)).post()
        case nil:
            break
        }
    }
}

/// The mark on a Four in a Row disc, a Dots and Boxes box and an Ultimate
/// Tic-Tac-Toe cell, drawn the way the boards draw them. It repeats what the
/// canvas shows, so VoiceOver skips it.
private struct BoardMarkPreviews: View {
    let style: BoardPieceStyle

    private let side: CGFloat = 56

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space16) {
            ConnectFourDiscView(style: style, diameter: side)
            tile(tint: .paeoniaTextPrimary, fill: style.color.paeoniaShade(.medium))
            tile(tint: style.color, fill: .paeoniaSurfacePrimary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityHidden(true)
    }

    private func tile(tint: Color, fill: Color) -> some View {
        BoardMarkView(style: style, tint: tint)
            .padding(side * 0.16)
            .frame(width: side, height: side)
            .background(fill, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
    }
}

#Preview {
    BoardMarkEditorView(model: BoardMarkEditorModel(initialMarkData: nil, initial: "H", save: { _ in }))
        .environment(PaeoniaBannerCenter())
}
