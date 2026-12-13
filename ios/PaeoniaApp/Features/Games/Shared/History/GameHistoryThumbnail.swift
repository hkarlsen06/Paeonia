import SwiftUI

/// One square of a drawing or a folded creature. Keep the grid still during a read.
/// A screen can contain dozens of these, so they share the paper treatment without
/// starting an animation loop for each square.
struct GameHistoryThumbnail: View {
    let mediaAssetID: UUID?
    let drawings: GameHistoryDrawings

    var body: some View {
        Color.paeoniaBackgroundPrimary
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                Picture(mediaAssetID: mediaAssetID, drawings: drawings)
                    .id(mediaAssetID)
            }
    }

    private struct Picture: View {
        let mediaAssetID: UUID?
        let drawings: GameHistoryDrawings

        @State private var image: UIImage?
        @State private var didFail = false

        init(mediaAssetID: UUID?, drawings: GameHistoryDrawings) {
            self.mediaAssetID = mediaAssetID
            self.drawings = drawings
            // Returning from the detail shows a cached picture on the first frame.
            _image = State(initialValue: mediaAssetID.flatMap(GameDrawingThumbnails.cachedImage(for:)))
        }

        var body: some View {
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .accessibilityHidden(true)
                        .transition(.opacity)
                } else if didFail || mediaAssetID == nil {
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
                guard image == nil, let mediaAssetID else { return }
                didFail = false
                let loaded = await drawings.thumbnail(for: mediaAssetID)
                guard !Task.isCancelled else { return }
                image = loaded
                didFail = loaded == nil
            }
        }
    }
}
