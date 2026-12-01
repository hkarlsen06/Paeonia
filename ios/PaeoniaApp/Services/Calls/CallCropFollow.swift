import CoreGraphics

/// The crop the frames a feed shows are cut to, nil while they are uncut. A change of crop, from one cut to
/// another too, waits for the first frame of another shape than the one on screen, because the frames between
/// the change and that one are of the old crop, and a layout switched at once would stretch the last old picture
/// until the new one came. The shape, not the size, decides: the encoder scales an old cut frame down without
/// making it uncut. Sender and viewer ask the same: the crop travels with the frame shown.
nonisolated struct CallCropFollow: Equatable, Sendable {
    private(set) var shown: CallCameraCrop?
    private var pending: Pending?

    /// The crop the first frame of another shape brings.
    struct Change: Equatable, Sendable {
        let old: CallCameraCrop?
        let new: CallCameraCrop?
    }

    private struct Pending: Equatable, Sendable {
        var crop: CallCameraCrop?
        /// Width over height of the frame on screen when the crop changed.
        var shape: CGFloat
        /// The wait is over, so the next frame applies the crop even in the old shape.
        var isOver = false
    }

    /// The crop the sender cuts to from now on.
    var intended: CallCameraCrop? {
        pending?.crop ?? shown
    }

    /// The sender cuts to `crop` while frames of `size` show, or none (`size` zero). Returns the change when it
    /// applies at once, which is when no frame shows.
    mutating func request(_ crop: CallCameraCrop?, frameSize size: CGSize) -> Change? {
        guard crop != intended else { return nil }
        guard size.width > 0, size.height > 0, crop != shown else { return settle(crop) }
        pending = Pending(crop: crop, shape: size.width / size.height)
        return nil
    }

    /// A frame of `size` shows. Returns the change when it is the first of another shape, or the first after
    /// the wait is over.
    mutating func frameShown(size: CGSize) -> Change? {
        guard let pending, size.height > 0 else { return nil }
        guard pending.isOver || abs(size.width / size.height - pending.shape) > 0.02 else { return nil }
        return settle(pending.crop)
    }

    /// The wait is over, such as for a sender whose two crops have one shape. The crop applies with the next
    /// frame, never to the one on screen: that one is still of the old crop, such as through a stall.
    mutating func waitIsOver() {
        pending?.isOver = true
    }

    private mutating func settle(_ crop: CallCameraCrop?) -> Change? {
        pending = nil
        guard crop != shown else { return nil }
        defer { shown = crop }
        return Change(old: shown, new: crop)
    }
}
