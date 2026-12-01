import CoreGraphics
import Foundation

/// Frames of a partner's camera lane that come cut to this screen's strip before the stage has made room
/// for them. Video comes over the media path, which is faster than the relay, so a lane the partner cuts as
/// their back camera starts reaches this phone before the `camera` message that slides the stage, and a cut
/// picture zoomed into a tile still laid out uncut. The lane keeps its last uncut frame until the slide that
/// the message starts has given the tile the strip's shape, where the uncut frame filled into it shows what
/// the cut one does. With no message, the cut frames show after `deadline`, so nothing freezes for good.
nonisolated struct CallEarlyCut: Equatable, Sendable {
    static let deadline: TimeInterval = 0.4
    /// How long the slide takes to give the tile the strip's shape (`PaeoniaMotion.callSlide`).
    static let slide: TimeInterval = 0.35

    private var cutHeardAt: TimeInterval?
    private var heldSince: TimeInterval?
    private var showsCut = false

    /// Whether a frame of `size` is cut to `strip`, the shape this screen asked the partner for.
    static func isCut(_ size: CGSize, to strip: CGFloat?) -> Bool {
        guard let strip, size.width > 0, size.height > 0 else { return false }
        return abs(size.width / size.height - strip) < 0.02
    }

    /// A frame came at `now`, cut to the strip or not. Returns whether it shows.
    mutating func frame(isCut: Bool, at now: TimeInterval) -> Bool {
        let held = heldSince ?? now
        let waits = isCut && !showsCut && now < (cutHeardAt.map { $0 + Self.slide } ?? held + Self.deadline)
        guard waits else {
            heldSince = nil
            showsCut = isCut
            return true
        }
        heldSince = held
        return false
    }

    /// The partner's `camera` message at `now` says whether their pictures are cut.
    mutating func hear(isCropped: Bool, at now: TimeInterval) {
        cutHeardAt = isCropped ? cutHeardAt ?? now : nil
    }

    /// When a held frame may show if no newer frame comes first, or nil while none is held.
    var release: TimeInterval? {
        guard let heldSince else { return nil }
        return cutHeardAt.map { $0 + Self.slide } ?? heldSince + Self.deadline
    }
}
