import Observation
import PencilKit
import SwiftUI

/// The state of the "Your mark" sheet: the canvas, the live preview and the save.
/// The canvas is the drawing games' `GameDrawingBoard`, so it has their tools. A mark
/// is stored on a square of `BoardMarkRenderer.canvasSide`, so every phone keeps the
/// same drawing.
@Observable
final class BoardMarkEditorModel {
    enum Failure: Equatable {
        /// The drawing holds more data than the server keeps. The sheet says so inline.
        case tooBig
        /// The save did not go through. The drawing stays, and the sheet shows the
        /// banner and then calls `clearFailure()`.
        case couldNotSave(PaeoniaFailure)
    }

    let board = GameDrawingBoard()
    private(set) var isSaving = false
    private(set) var failure: Failure?
    /// The mark as a template image for the piece previews. Nil while the canvas
    /// is empty, which previews the initial. It trails the drawing by a moment.
    private(set) var previewMark: UIImage?
    /// The person already has a drawn mark, so "Use my initial" has something to remove.
    let hasSavedMark: Bool
    /// The person's initial, shown on the previews while the canvas is empty.
    let initial: String
    /// The color of the person's pieces, which the canvas draws with. The boards tint
    /// the mark, so only its shape is kept.
    let color: Color

    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private let saveMark: (Data?) async throws -> Void

    /// - Parameters:
    ///   - initialMarkData: The saved mark's `PKDrawing` data, or nil without one.
    ///   - initial: The person's initial, for the previews.
    ///   - color: The color of the person's pieces. Ludo lets them pick another one.
    ///   - save: Stores the mark, or clears it when given nil. It throws when the
    ///     mark did not reach the server.
    init(
        initialMarkData: Data?,
        initial: String,
        color: Color = LudoColorPair.standard.mine.color,
        save: @escaping (Data?) async throws -> Void
    ) {
        hasSavedMark = initialMarkData != nil
        self.initial = initial
        self.color = color
        saveMark = save
        board.selectCustomColor(UIColor(color).cgColor)
        if let saved = initialMarkData.flatMap({ try? PKDrawing(data: $0) }) {
            board.restore(canonical: Self.inked(saved, with: UIColor(cgColor: board.selectedCGColor))
                .scaled(fromSide: BoardMarkRenderer.canvasSide, toSide: GameCanvas.canonicalSide))
        }
        board.onUserChange = { [weak self] _ in self?.drawingEdited() }
        schedulePreview(after: .zero)
    }

    var canSave: Bool {
        !board.isEmpty && !isSaving
    }

    /// A mark saved in another color shows in this one, so old and new strokes match
    /// and the paint bucket sees one color.
    private static func inked(_ drawing: PKDrawing, with color: UIColor) -> PKDrawing {
        PKDrawing(strokes: drawing.strokes.map { stroke in
            var stroke = stroke
            stroke.ink = PKInk(stroke.ink.inkType, color: color)
            return stroke
        })
    }

    // MARK: Saving

    /// Saves the drawing as the person's mark. Returns true when it is saved, so
    /// the sheet can close. A drawing over the server's limit is refused, and a
    /// failed save keeps the drawing on the canvas. Both set `failure`.
    func save() async -> Bool {
        guard canSave, board.beginFinishing() else { return false }
        defer { board.endFinishing() }
        isSaving = true
        defer { isSaving = false }
        let drawing = Self.stored(await board.finishedCanonicalDrawing())
        // The eraser can finish taking the last stroke after the button was tapped.
        guard !drawing.strokes.isEmpty else { return false }
        let data = drawing.dataRepresentation()
        guard BoardMarkRenderer.fits(data) else {
            failure = .tooBig
            PaeoniaHaptics.validationError()
            return false
        }
        return await commit(data)
    }

    /// Removes the drawn mark, so the person's initial shows on their pieces
    /// again. Returns true when it is removed.
    func useInitial() async -> Bool {
        guard !isSaving, board.beginFinishing() else { return false }
        defer { board.endFinishing() }
        isSaving = true
        defer { isSaving = false }
        return await commit(nil)
    }

    func clearFailure() {
        failure = nil
    }

    private func commit(_ data: Data?) async -> Bool {
        failure = nil
        do {
            try await saveMark(data)
            PaeoniaHaptics.drawingSent()
            return true
        } catch is CancellationError {
            return false
        } catch {
            failure = .couldNotSave(PaeoniaFailure(error))
            return false
        }
    }

    // MARK: Preview

    /// A drawing at the games' canonical size, scaled to the square a mark is stored on.
    private static func stored(_ canonical: PKDrawing) -> PKDrawing {
        canonical.scaled(fromSide: GameCanvas.canonicalSide, toSide: BoardMarkRenderer.canvasSide)
    }

    private func drawingEdited() {
        if failure == .tooBig {
            failure = nil
        }
        schedulePreview()
    }

    /// Draws the preview image shortly after the last change, off the main actor.
    private func schedulePreview(after delay: Duration = .milliseconds(150)) {
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            guard !board.isEmpty else {
                previewMark = nil
                return
            }
            let image = await BoardMarkRenderer.image(from: Self.stored(board.canonicalDrawing).dataRepresentation())
            guard !Task.isCancelled else { return }
            previewMark = image
        }
    }
}

extension BoardMarkEditorModel {
    /// The sheet for the signed-in person's mark, which every board game shares.
    /// A save goes to the server and then re-reads the marks, so open boards
    /// show the new mark.
    static func live(
        savedMark: RemoteBoardGameMark?,
        initial: String,
        color: Color = LudoColorPair.standard.mine.color,
        userID: UUID?,
        dependencies: GamesDependencies
    ) -> BoardMarkEditorModel {
        let gateway = dependencies.boardGamesGateway
        let cache = dependencies.boardGamesCache
        let existing = savedMark.flatMap { BoardMarkRenderer.data(fromBase64: $0.drawing) }
        return BoardMarkEditorModel(initialMarkData: existing, initial: initial, color: color) { data in
            _ = try await gateway.setMark(data)
            if let userID {
                _ = try? await cache.fetchMarks(from: gateway, ownerUserID: userID)
                LocalStoreChanges.post(.games, ownerUserID: userID)
            }
        }
    }
}
