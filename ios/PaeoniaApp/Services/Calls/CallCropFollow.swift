import CoreGraphics

/// Whether the frames a feed shows are cut to a shape the sender chose. A change of intent waits for
/// the first frame of another shape than the one on screen, because the frames between the change and
/// that one are of the old shape, and a layout switched at once would stretch the last old picture
/// until the new one came. The shape, not the size, decides: the encoder scales an old cut frame down
/// without making it uncut. Sender and viewer ask the same: the intent travels with the frame shown.
nonisolated struct CallCropFollow: Equatable, Sendable {
    private(set) var shown = false
    private var pending: Pending?

    private struct Pending: Equatable, Sendable {
        var isCrop: Bool
        /// Width over height of the frame on screen when the intent changed.
        var shape: CGFloat
        /// The wait is over, so the next frame applies the intent even in the old shape.
        var isOver = false
    }

    /// The intent changed while frames of `size` show, or none (`size` zero). Returns the new shown
    /// value when it applies at once, which is when no frame shows.
    mutating func request(_ isCrop: Bool, frameSize size: CGSize) -> Bool? {
        guard isCrop != (pending?.isCrop ?? shown) else { return nil }
        guard size.width > 0, size.height > 0 else { return settle(isCrop) }
        pending = Pending(isCrop: isCrop, shape: size.width / size.height)
        return nil
    }

    /// A frame of `size` shows. Returns the new shown value when it is the first of another shape, or
    /// the first after the wait is over.
    mutating func frameShown(size: CGSize) -> Bool? {
        guard let pending, size.height > 0 else { return nil }
        guard pending.isOver || abs(size.width / size.height - pending.shape) > 0.02 else { return nil }
        return settle(pending.isCrop)
    }

    /// The wait is over, such as for a sender whose cut and uncut frames have one shape. The intent
    /// applies with the next frame, never to the one on screen: that one is still of the old kind,
    /// such as through a stall.
    mutating func waitIsOver() {
        pending?.isOver = true
    }

    private mutating func settle(_ isCrop: Bool) -> Bool? {
        pending = nil
        guard isCrop != shown else { return nil }
        shown = isCrop
        return isCrop
    }
}
