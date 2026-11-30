import CoreGraphics

/// Whether the frames a feed shows are cut to a shape the sender chose. A change of intent waits for
/// the first frame of another size than the one on screen, because the frames between the change and
/// that one are of the old shape, and a layout switched at once would stretch the last old picture
/// until the new one came. Sender and viewer ask the same: the intent travels with the frame shown.
nonisolated struct CallCropFollow: Equatable, Sendable {
    private(set) var shown = false
    private var pending: Pending?

    private struct Pending: Equatable, Sendable {
        var isCrop: Bool
        var size: CGSize
    }

    /// The intent changed while frames of `size` show, or none (`size` zero). Returns the new shown
    /// value when it applies at once, which is when no frame shows.
    mutating func request(_ isCrop: Bool, frameSize size: CGSize) -> Bool? {
        guard isCrop != (pending?.isCrop ?? shown) else { return nil }
        guard size != .zero else { return settle(isCrop) }
        pending = Pending(isCrop: isCrop, size: size)
        return nil
    }

    /// A frame of `size` shows. Returns the new shown value when it is the first of another shape.
    mutating func frameShown(size: CGSize) -> Bool? {
        guard let pending, size != pending.size else { return nil }
        return settle(pending.isCrop)
    }

    /// The wait is over, such as when a camera whose uncut and cut frames are the same size never
    /// changes shape. Returns the new shown value when one was waiting.
    mutating func giveUpWaiting() -> Bool? {
        pending.flatMap { settle($0.isCrop) }
    }

    private mutating func settle(_ isCrop: Bool) -> Bool? {
        pending = nil
        guard isCrop != shown else { return nil }
        shown = isCrop
        return isCrop
    }
}
