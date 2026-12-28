import SwiftUI
import UIKit

/// One moment, from Save until the memory's screen stands on its own.
@Observable
final class MemoryMomentRun {
    /// The form as it looked when the memory was saved, for the page that turns.
    struct Picture {
        let image: Image
        let corner: CGFloat
    }

    let memory: MemorySnapshot
    let style: MemoryMomentStyle
    let reduceMotion: Bool
    /// The memory's first pictures, the one its screen opens on first. Empty when it has none.
    let photos: [UIImage]
    /// The form, in the window's coordinates.
    let formFrame: CGRect
    let formPicture: Picture?
    /// Seconds count from here. Nil until the memory's screen has been laid out under the form.
    var start: Date?
    /// The photo, or the words of a memory without one, have arrived on the memory's screen.
    var hasArrived: Bool

    /// Where the memory's screen has its photo and its words, in the window's coordinates.
    var photoFrame = CGRect.zero
    var headerFrame = CGRect.zero
    var noteFrame = CGRect.zero

    init(
        memory: MemorySnapshot, style: MemoryMomentStyle, reduceMotion: Bool, photos: [UIImage], formFrame: CGRect,
        formPicture: Picture?
    ) {
        self.memory = memory
        self.style = style
        self.reduceMotion = reduceMotion
        self.photos = photos
        self.formFrame = formFrame
        self.formPicture = formPicture
        // The page turns over to a screen that is already whole.
        hasArrived = style == .page && !reduceMotion
    }

    var hasPhoto: Bool { !photos.isEmpty }

    /// Nothing is drawn over the memory's screen, so its bar can be used all along.
    var leavesBarFree: Bool { style == .develop || reduceMotion }

    /// The header and the note. A long note is cut a little below the screen, so a sheet with it that is laid down
    /// smaller still reaches the bottom.
    var wordsFrame: CGRect {
        let all = headerFrame.union(noteFrame)
        guard let window = PaeoniaAppWindow.window?.bounds, all.minY < window.maxY else { return all }
        let height = min(all.height, window.maxY + window.height * 0.15 - all.minY)
        return CGRect(x: all.minX, y: all.minY, width: all.width, height: height)
    }

    /// Before the moment starts this is -1.
    func time(at date: Date) -> TimeInterval {
        start.map { date.timeIntervalSince($0) } ?? -1
    }
}
