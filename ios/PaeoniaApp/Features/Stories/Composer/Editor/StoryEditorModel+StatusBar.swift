import AVFoundation
import UIKit

/// Whether the status bar's text is dark or white over the picture in the editor.
extension StoryEditorModel {
    /// What the picture behind the status bar depends on.
    struct StatusBarMeasurement: Equatable {
        let edits: StoryEdits
        let screen: CGSize
        let isShown: Bool
    }

    /// False while words are typed, which dims the picture, and while it is cropped on black.
    var showsPictureBehindStatusBar: Bool { mode == .idle || mode == .drawing }

    /// True on an unfolded iPhone Duo. Its clock stands beside the picture, and the words being typed belong on
    /// the picture. A picture as wide as the screen lies under the clock, so there the words keep clear of it.
    var hasRoomBesidePicture: Bool { layout.frame.width < screen.width }

    var statusBarMeasurement: StatusBarMeasurement {
        StatusBarMeasurement(edits: edits, screen: screen, isShown: mode == .idle)
    }

    func measureStatusBar() async {
        // Words on the move change it on every frame, so it waits until they rest.
        if !isUntouched { try? await Task.sleep(for: .milliseconds(200)) }
        guard !Task.isCancelled, mode == .idle, screen.width > 0, let strip = StatusBarText.frame,
              let picture = await composer.stillPicture(), !Task.isCancelled
        else { return }
        let layout = layout
        let overlay = try? StoryRender.overlay(
            edits, pixelSize: CGSize(width: 200, height: 200 * layout.frame.height / max(layout.frame.width, 1))
        )
        guard let brightness = PictureBrightness.of(
            picture, at: layout.source, visible: layout.frame, overlay: overlay, strip: strip
        ) else { return }
        composer.editorMeasured(brightness)
    }
}

extension StoryComposerModel {
    /// The photo, or a video's first picture.
    func stillPicture() async -> CGImage? {
        switch media {
        case let .photoOnItsWay(still):
            // Upright, which the camera's own frame is not.
            let size = CGSize(width: 320, height: 320 * still.size.height / max(still.size.width, 1))
            return UIGraphicsImageRenderer(size: size).image { _ in still.draw(in: CGRect(origin: .zero, size: size)) }
                .cgImage
        case let .photo(_, preview): return preview.cgImage
        case let .video(video):
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video.prepared.fileURL))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 320)
            return try? await generator.image(at: .zero).image
        case nil: return nil
        }
    }
}
