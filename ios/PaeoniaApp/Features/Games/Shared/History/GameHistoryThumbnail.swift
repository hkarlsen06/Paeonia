import SwiftUI

/// One square of a drawing or a folded creature. Keep the grid still during a read.
/// A screen can contain dozens of these, so they share the paper treatment without
/// starting an animation loop for each square.
struct GameHistoryThumbnail: View {
    let item: GameDrawingReference?
    let drawings: GameHistoryDrawings

    var body: some View {
        Color.paeoniaBackgroundPrimary
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                Picture(item: item, drawings: drawings)
                    .id(item)
            }
    }

    private struct Picture: View {
        let item: GameDrawingReference?
        let drawings: GameHistoryDrawings

        @State private var image: UIImage?
        @State private var didFail = false

        init(item: GameDrawingReference?, drawings: GameHistoryDrawings) {
            self.item = item
            self.drawings = drawings
            // Returning from the detail shows a cached picture on the first frame.
            let key = item.flatMap { drawings.transfer.cacheID(for: $0.assetID, use: $0.use) }
            _image = State(initialValue: key.flatMap(GameDrawingThumbnails.cachedImage(for:)))
        }

        var body: some View {
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .accessibilityHidden(true)
                        .transition(.opacity)
                } else if didFail || item == nil {
                    Image(systemName: "photo")
                        .font(.body)
                        .foregroundStyle(.paeoniaTextTertiary)
                        .accessibilityHidden(true)
                } else {
                    LinearGradient(
                        colors: [.paeoniaTextPrimary.paeoniaShade(.faint), .clear],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                }
            }
            .animation(PaeoniaMotion.buttonPress, value: image != nil || didFail)
            .task {
                guard image == nil, let item else { return }
                didFail = false
                let loaded = await drawings.thumbnail(for: item.assetID, use: item.use)
                guard !Task.isCancelled else { return }
                image = loaded
                didFail = loaded == nil
            }
        }
    }
}

/// The filled star on a finished creation this person starred, in the corner of its picture. It is the
/// size of the reaction mark (`ReactionBadge.Style.photo`) on the corner below, so the two share a centre line.
struct GameHistoryStarMark: View {
    var body: some View {
        Image(systemName: "star.fill")
            .font(.caption.weight(.bold))
            .foregroundStyle(.paeoniaCelebration)
            .frame(minWidth: 32, minHeight: 32)
            .background(.black.opacity(0.6), in: Circle())
            .padding(PaeoniaSpacing.space8)
            .accessibilityHidden(true)
    }
}
