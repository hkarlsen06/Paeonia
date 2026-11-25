import SwiftUI

/// Where a story viewer grows from: an avatar on Home or a tile in the archive.
struct StoryViewerSource {
    /// In global coordinates.
    let frame: CGRect
    let cornerRadius: CGFloat

    /// Nil for a source not measured yet, which has no size to grow from.
    init?(frame: CGRect, cornerRadius: CGFloat) {
        guard frame.width > 0, frame.height > 0 else { return nil }
        self.frame = frame
        self.cornerRadius = cornerRadius
    }
}

/// Shows or removes a story viewer that has a `source` without the cover's slide, because the
/// viewer runs that move itself. The note screen's cover appears and goes the same way.
func withoutCoverSlide(_ change: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
}

extension StoryViewer {
    private var flightMotion: Animation { PaeoniaMotion.heroMorph }

    /// Grows the story out of its source once the screen has been measured.
    func growFromSource() {
        guard !isOpen, !isClosing, screen.width > 0, screen.height > 0 else { return }
        openedScreen = screen
        // The viewer's first update is heavy. A spring started in it loses its first 0.1 s
        // to that work and jumps, so it starts once that update is on screen.
        DispatchQueue.main.async {
            guard !isOpen, !isClosing else { return }
            withAnimation(flightMotion) { isOpen = true } completion: { isGrowing = false }
        }
    }

    /// Every way out of the story. One that grew from a source shrinks back into it from
    /// wherever a drag left it, and only then goes, so the cover's slide never plays.
    func close() {
        guard content.source != nil, let removeCover, openedScreen == screen, !reduceMotion, !voiceOverEnabled else {
            isClosing = true
            dismiss()
            return
        }
        guard !isClosing else { return }
        isClosing = true
        isReplyFocused = false
        withAnimation(flightMotion) {
            isOpen = false
            dragOffset = 0
        } completion: {
            removeCover()
        }
        // The fade ends with the shrink, so the avatar or tile shows through as the card lands.
        let fade = PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionFast)
            .delay(PaeoniaMotion.motionMorph - PaeoniaMotion.motionFast - 0.06)
        withAnimation(fade) { isLanding = true }
    }
}

/// Puts the story card on its source while it is not open: scaled to fill the source and cut
/// to its shape. Opening and closing animate between that and the full screen.
struct StoryFlight: ViewModifier {
    let source: StoryViewerSource?
    let screen: CGSize
    let isOpen: Bool
    let isLanding: Bool

    private var isMeasured: Bool {
        screen.width > 0 && screen.height > 0
    }

    private var scale: CGFloat {
        guard let source, isMeasured, !isOpen else { return 1 }
        return max(source.frame.width / screen.width, source.frame.height / screen.height)
    }

    private var maskSize: CGSize {
        guard let source, !isOpen else { return screen }
        return CGSize(width: source.frame.width / scale, height: source.frame.height / scale)
    }

    private var maskRadius: CGFloat {
        guard let source, !isOpen else { return PaeoniaRadius.radius24 }
        return source.cornerRadius / scale
    }

    private var offset: CGSize {
        guard let source, isMeasured, !isOpen else { return .zero }
        return CGSize(width: source.frame.midX - screen.width / 2, height: source.frame.midY - screen.height / 2)
    }

    func body(content: Content) -> some View {
        if source == nil {
            content
        } else {
            content
                .mask {
                    RoundedRectangle(cornerRadius: maskRadius, style: .continuous)
                        .frame(width: maskSize.width, height: maskSize.height)
                }
                .scaleEffect(scale)
                .offset(offset)
                // Before the screen is measured there is no size to grow from.
                .opacity(isMeasured && !isLanding ? 1 : 0)
        }
    }
}
