import CoreGraphics
import Foundation

/// Frames of a partner's camera lane that come cut to this screen's strip before the stage has laid the lane
/// out in the strip. Video comes over the media path, which is faster than the relay, so a lane the partner
/// cuts as their back camera starts, or as they swap, reaches this phone before the `camera` message that
/// slides the stage, and a cut picture zoomed into a tile still laid out uncut. The lane keeps its last
/// uncut frame until the slide that lays it out in the strip is over, where the uncut frame filled into it
/// shows what the cut one does. With no such slide, the cut frames show after `deadline`, so nothing freezes
/// for good. A lane the stage already slid into the strip, as when this person flips to both cameras, waits
/// only for what is left of that slide. Before the message only a frame's shape can say it was cut, so a
/// strip in a shape a camera sends uncut says nothing (`isCut`).
nonisolated struct CallEarlyCut: Equatable, Sendable {
    static let deadline: TimeInterval = 0.4
    /// How long the slide takes to give the tile the strip's shape (`PaeoniaMotion.callSlide`). A held
    /// frame shows then, so its reframe (`CallReframe`) eases in with the end of the slide, not after it.
    static let slide = PaeoniaMotion.callSlideShaped
    /// The shapes a camera sends uncut, upright and on its side: 16:9, and 4:3 while it captures small.
    private static let uncutShapes: [CGFloat] = [9 / 16, 16 / 9, 3 / 4, 4 / 3]

    /// When the stage began to lay the lane out in the strip, or nil while it lays it out another way.
    private var stripSince: TimeInterval?
    private var heldSince: TimeInterval?
    private var showsCut = false

    /// Whether a frame of `size` is cut to `strip`, the shape this screen asked the partner for.
    static func isCut(_ size: CGSize, to strip: CGFloat?) -> Bool {
        guard let strip, size.width > 0, size.height > 0,
              !uncutShapes.contains(where: { abs($0 - strip) < 0.02 })
        else { return false }
        return abs(size.width / size.height - strip) < 0.02
    }

    /// A frame came at `now`, cut to the strip or not. Returns whether it shows.
    mutating func frame(isCut: Bool, at now: TimeInterval) -> Bool {
        let held = heldSince ?? now
        let waits = isCut && !showsCut && now < (stripSince.map { $0 + Self.slide } ?? held + Self.deadline)
        guard waits else {
            heldSince = nil
            showsCut = isCut
            return true
        }
        heldSince = held
        return false
    }

    /// The stage lays the lane out in the strip from `now`, or no longer does. Each change into the strip
    /// starts a slide of its own.
    mutating func layOut(inStrip: Bool, at now: TimeInterval) {
        stripSince = inStrip ? stripSince ?? now : nil
    }

    /// The lane starts a new run, or forgets its frames, so nothing is held and nothing cut shows yet.
    mutating func forget() {
        heldSince = nil
        showsCut = false
    }

    /// When a held frame may show if no newer frame comes first, or nil while none is held.
    var release: TimeInterval? {
        guard let heldSince else { return nil }
        return stripSince.map { $0 + Self.slide } ?? heldSince + Self.deadline
    }
}
