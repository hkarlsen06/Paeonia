import CoreGraphics

/// Whether a photo or video fills its frame or fits whole inside it, as a story and a
/// memory's photos show. One close to the frame's shape, such as a phone camera's 9:16 in
/// a tall frame, fills it and loses a little at its edges, so no blurred strip shows around
/// it. One of another shape, such as a landscape photo, fits whole.
nonisolated enum MediaFit {
    /// Filling may cut off at most this share of the media's width or height. Just over a quarter,
    /// which is what 9:16 loses in a 3:4 frame, so a photo or frame a pixel off its shape still fills.
    static let maxCrop: CGFloat = 0.26

    static func fills(_ media: CGSize, in frame: CGSize) -> Bool {
        guard media.width > 0, media.height > 0, frame.width > 0, frame.height > 0 else { return false }
        let mediaAspect = media.width / media.height
        let frameAspect = frame.width / frame.height
        return min(mediaAspect, frameAspect) / max(mediaAspect, frameAspect) >= 1 - maxCrop
    }
}
