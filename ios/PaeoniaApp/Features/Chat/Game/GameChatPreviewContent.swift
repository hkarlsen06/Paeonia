import SwiftUI

/// A game's latest public content (`GameChatPreview`) in a 240-point square. The chat
/// thumbnail and the hub's tiles both draw it, scaled to their size, on their own background. `fallback` shows
/// while a drawing loads or when it can't.
struct GameChatPreviewContent<Fallback: View>: View {
    let preview: GameChatPreview
    let drawings: GameHistoryDrawings?
    /// Whose Games store a drawing's download is written to, so a finished download reloads.
    let ownerUserID: UUID?
    let participants: GameParticipants
    @ViewBuilder let fallback: () -> Fallback

    var body: some View {
        content
            .frame(width: GameChatPreview.side, height: GameChatPreview.side)
    }

    @ViewBuilder private var content: some View {
        switch preview {
        case .board(let board):
            GameChatBoardThumbnail(kind: board.kind, moves: board.moves, me: board.me, colors: board.colors)
                .environment(\.gameBoardShowsControls, false)
                .padding(PaeoniaSpacing.space16)
        case .drawing(let item):
            drawing([item])
        case .creature(let parts):
            drawing(parts)
        case .spot(let preview):
            GuessMySpotPreviewMap(preview: preview)
        case .words(let mine, let theirs):
            VStack(spacing: PaeoniaSpacing.space12) {
                word(mine, color: .boardGameMine).rotationEffect(.degrees(-5))
                word(theirs, color: .boardGamePartner).rotationEffect(.degrees(5))
            }.padding(PaeoniaSpacing.space24)
        case .story(let text):
            Text(verbatim: text)
                .font(.system(size: 25, design: .serif))
                .foregroundStyle(.paeoniaTextPrimary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(PaeoniaSpacing.space24)
                .clipped()
        case .piccante(let game):
            PiccanteBox(
                game: game, shownBites: game.bites.count, revealsChilis: game.phase == .finished,
                selected: nil, partnerSelected: nil, pendingTile: nil,
                player: {
                    let mine = $0 == ownerUserID
                    let name = mine ? participants.currentName : participants.partnerName
                    return BoardGamePlayerInfo(
                        name: name,
                        photoAssetID: mine ? participants.currentPhotoAssetID : participants.partnerPhotoAssetID,
                        style: BoardPieceStyle(
                            color: mine ? .boardGameMine : .boardGamePartner, mark: nil,
                            initial: BoardPieceStyle.initial(of: name), owner: mine ? .one : .two))
                }, select: { _ in }, showsOwnChili: false
            )
            .padding(PaeoniaSpacing.space16)
        case .scale(let spot, let guess):
            ConsensioScale(
                subject: "", leftEnd: "", rightEnd: "",
                pins: [
                    .init(id: "spot", position: spot, style: styles.one),
                    .init(id: "guess", position: guess, style: styles.two),
                ], thread: .init(from: guess, to: spot, progress: 1)
            )
            .padding(PaeoniaSpacing.space16)
        }
    }

    private func drawing(_ items: [GameDrawingReference]) -> some View {
        GameChatDrawingThumbnail(items: items, drawings: drawings, ownerUserID: ownerUserID) {
            fallback().transaction { $0.disablesAnimations = true }
        }
    }

    private func word(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .font(.system(size: 28, weight: .semibold, design: .rounded))
            .lineLimit(1).minimumScaleFactor(0.5)
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(maxWidth: .infinity)
            .padding(PaeoniaSpacing.space12)
            .background(color.paeoniaShade(.soft), in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12))
    }

    private var styles: BoardPieceStyles { GameChatBoardThumbnail.styles(me: .one) }
}

private struct GameChatDrawingThumbnail<Fallback: View>: View {
    let items: [GameDrawingReference]
    let drawings: GameHistoryDrawings?
    let ownerUserID: UUID?
    @ViewBuilder let fallback: () -> Fallback
    @Environment(\.scenePhase) private var scenePhase
    /// Kept while the view is off screen, so the drawing is there when it comes back.
    @State private var loaded: (items: [GameDrawingReference], images: [UIImage])?

    private struct LoadKey: Hashable {
        let items: [GameDrawingReference]
        let isActive: Bool
    }

    private var images: [UIImage]? {
        guard let loaded, loaded.items == items, !loaded.images.isEmpty else { return nil }
        return loaded.images
    }

    var body: some View {
        Color.clear.overlay {
            if let images {
                VStack(spacing: 0) {
                    ForEach(images.indices, id: \.self) { index in
                        Image(uiImage: images[index]).resizable().scaledToFit()
                            .frame(height: GameChatPreview.side / CGFloat(images.count))
                            .accessibilityHidden(true)
                    }
                }
            } else {
                fallback()
            }
        }
        .clipped()
        .task(id: LoadKey(items: items, isActive: scenePhase == .active)) {
            let changes = LocalStoreChanges.changes(in: .games)
            if images == nil { await load() }
            for await change in changes where change.ownerUserID == ownerUserID {
                if images == nil { await load() }
            }
        }
    }

    private func load() async {
        var loaded: [UIImage] = []
        for item in items {
            guard let image = await drawings?.thumbnail(for: item.assetID, use: item.use),
                  !Task.isCancelled else { return }
            loaded.append(image)
        }
        guard !Task.isCancelled else { return }
        self.loaded = (items, loaded)
    }
}
