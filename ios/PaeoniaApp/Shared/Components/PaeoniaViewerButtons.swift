import SwiftUI

enum PaeoniaViewerStyle {
    /// Behind the full-screen viewer's buttons, which float over the photo or video.
    static let controlBackground = Color.black.opacity(0.75)
}

struct PaeoniaViewerCloseButton: View {
    let accessibilityIdentifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 30))
                .foregroundStyle(Color.white.opacity(0.88))
                .frame(width: 44, height: 44)
                .background(Circle().fill(PaeoniaViewerStyle.controlBackground))
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(.commonClose))
        .accessibilityIdentifier(accessibilityIdentifier)
        .keyboardShortcut(.cancelAction)
    }
}

/// Spins while saving and turns into a check once the item is in Photos, like Tidex's gallery.
struct PaeoniaViewerSaveButton: View {
    let isSaving: Bool
    let isSaved: Bool
    let accessibilityIdentifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isSaving {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: isSaved ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: isSaved)
                }
            }
            .frame(width: 44, height: 44)
            .background(Circle().fill(PaeoniaViewerStyle.controlBackground))
        }
        .buttonStyle(.paeoniaPressableIcon)
        .disabled(isSaving || isSaved)
        .accessibilityLabel(Text(isSaved ? .imageViewerSaved : .imageViewerSave))
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Comes over a video without controls when iOS has paused it, and plays it on from there.
struct VideoPlayOnButton: View {
    /// Nil while the video is not meant to play.
    let standstill: VideoStandstill?
    let action: () -> Void

    private var isShown: Bool { standstill?.isStill == true }

    var body: some View {
        ZStack {
            if isShown {
                Button(action: action) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                }
                // The tint keeps the white readable on a light picture.
                .buttonStyle(PaeoniaGlassCircleButtonStyle(
                    face: 72, glass: .regular.tint(Color.paeoniaBackgroundSecondary.paeoniaShade(.strong))
                ))
                .accessibilityLabel(Text(.videoViewerPlay))
                .accessibilityIdentifier("video.playOn")
                .transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.stateChange, value: isShown)
    }
}
