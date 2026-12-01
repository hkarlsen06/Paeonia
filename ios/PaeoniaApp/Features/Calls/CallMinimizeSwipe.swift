import CoreGraphics

/// When a drag down the call screen shrinks the call. It takes a deliberate pull: far, or a fast throw that is
/// already well on its way, and mostly straight down, because a drag that wanders across the picture is
/// someone moving something else (the developer, 2026-12-01).
nonisolated enum CallMinimizeSwipe {
    /// How far a finger moves before the screen follows it.
    static let start: CGFloat = 30
    /// How far a drag goes before letting go shrinks the screen.
    static let distance: CGFloat = 180

    static func minimizes(translation: CGSize, predicted: CGSize) -> Bool {
        guard translation.height > 2 * abs(translation.width) else { return false }
        return translation.height > distance
            || (translation.height > distance / 2 && predicted.height > distance * 2)
    }
}
