import SwiftUI
import UIKit

/// The picture a game card's palette comes from: the game's illustrated scene, or the
/// couple's latest content on a hub tile.
enum GameHubPaletteSource: Equatable {
    case illustration(GameKind)
    case content(GameChatPreview)
}

/// The palettes made so far this session, so a card that scrolls back into view gets its
/// colors at once, without reading its picture again. Views read it through Observation,
/// so a card updates when its palette is ready.
@Observable
final class GameHubPalettes {
    static let shared = GameHubPalettes()

    private var illustrations: [GameKind: GameHubPalette] = [:]
    /// The newest last. A preview is only `Equatable`, and a hub has at most one per game.
    private var contents: [(preview: GameChatPreview, palette: GameHubPalette)] = []
    @ObservationIgnored private var inFlight: [(source: GameHubPaletteSource, task: Task<Void, Never>)] = []
    private static let contentLimit = 32

    subscript(source: GameHubPaletteSource) -> GameHubPalette? {
        switch source {
        case .illustration(let kind): illustrations[kind]
        case .content(let preview): contents.last { $0.preview == preview }?.palette
        }
    }

    /// Reads the picture once and keeps its palette. `render` draws the card's picture as
    /// it shows, for every picture that is drawn in code. Concurrent requests for the same
    /// source coalesce so scrolling never runs duplicate `ImageRenderer` snapshots.
    func load(_ source: GameHubPaletteSource, drawings: GameHistoryDrawings?, render: () -> CGImage?) async {
        guard self[source] == nil else { return }
        if let existing = inFlight.first(where: { $0.source == source })?.task {
            await existing.value
            return
        }
        // Snapshot the SwiftUI view on the caller's MainActor before hopping off-main.
        let images = await Self.images(of: source, drawings: drawings, render: render)
        guard !images.isEmpty, !Task.isCancelled, self[source] == nil else { return }
        let task = Task { @MainActor in
            let palette = await Self.palette(of: images)
            switch source {
            case .illustration(let kind):
                self.illustrations[kind] = palette
            case .content(let preview):
                self.contents.append((preview, palette))
                if self.contents.count > Self.contentLimit { self.contents.removeFirst() }
            }
        }
        inFlight.append((source, task))
        await task.value
        inFlight.removeAll { $0.source == source }
    }

    @concurrent private static func palette(of images: [CGImage]) async -> GameHubPalette {
        GameHubPalette(images: images)
    }

    /// Drawings load on their own, so their palette comes from the loaded images.
    private static func images(
        of source: GameHubPaletteSource, drawings: GameHistoryDrawings?, render: () -> CGImage?
    ) async -> [CGImage] {
        if case .content(.spot(let preview)) = source {
            // The rendered picture shows the map only once its still is made.
            _ = await GuessMySpotPreviewMaps.shared.load(preview)
        }
        return switch source {
        case .content(.drawing(let item)): await Self.drawings([item], from: drawings)
        case .content(.creature(let parts)): await Self.drawings(parts, from: drawings)
        case .illustration, .content: render().map { [$0] } ?? []
        }
    }

    private static func drawings(
        _ items: [GameDrawingReference], from drawings: GameHistoryDrawings?
    ) async -> [CGImage] {
        guard let drawings else { return [] }
        var images: [CGImage] = []
        for item in items {
            if let image = await drawings.thumbnail(for: item.assetID, use: item.use)?.cgImage {
                images.append(image)
            }
        }
        return images
    }

    /// `view` drawn 96 pixels wide, enough to read its colors.
    static func render(_ view: some View, width: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 96 / width
        return renderer.cgImage
    }
}
