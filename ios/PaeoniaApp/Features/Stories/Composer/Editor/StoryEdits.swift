import PencilKit
import SwiftUI

/// What the person changed on a taken or picked photo or video before sharing it. The frame is
/// the part of the media the crop keeps, and the words and the drawing sit on it, so what the
/// editor shows is what the render draws.
struct StoryEdits: Equatable {
    /// The part of the source media kept, in 0...1 of its width and height. Nil keeps all of it.
    var crop: CGRect?
    var texts: [StoryTextItem] = []
    /// In points of `frameSize`.
    var drawing = PKDrawing()
    /// The frame's size on screen. The drawing's points and the words' layout are at this size.
    var frameSize: CGSize = .zero
    /// Video only. The shared video has no sound.
    var isMuted = false

    /// Words or a drawing to draw over the media.
    var hasOverlay: Bool {
        texts.contains { !$0.isBlank } || !drawing.strokes.isEmpty
    }

    /// The media is shared exactly as the composer holds it.
    var isEmpty: Bool {
        crop == nil && !hasOverlay && !isMuted
    }

    /// The same edits on a frame shown at `newSize`. The words are placed in shares of the frame,
    /// so only the drawing scales.
    func resized(to newSize: CGSize) -> StoryEdits {
        var edits = self
        if frameSize.width > 0, newSize.width > 0 {
            edits.drawing = drawing.scaled(fromSide: frameSize.width, toSide: newSize.width)
        }
        edits.frameSize = newSize
        return edits
    }

    /// Keeps the words and the drawing on the same part of the picture when the kept part
    /// changes to `newCrop`, shown at `newSize`. Words that end up outside stay, cut off like
    /// the drawing.
    func cropped(to newCrop: CGRect?, frameSize newSize: CGSize) -> StoryEdits {
        let old = crop ?? StoryEditorLayout.whole
        let new = newCrop ?? StoryEditorLayout.whole
        var edits = self
        edits.crop = newCrop
        edits.frameSize = newSize
        edits.texts = texts.map { item in
            var item = item
            item.center = CGPoint(
                x: (old.minX + item.center.x * old.width - new.minX) / new.width,
                y: (old.minY + item.center.y * old.height - new.minY) / new.height
            )
            // A band stays across the middle.
            if item.style.isBand { item.center.x = 0.5 }
            // Not clamped: a crop and its undo must bring the words back as they were.
            item.size *= old.width / new.width
            return item
        }
        if frameSize.width > 0, frameSize.height > 0 {
            edits.drawing = drawing.transformed(using: Self.transform(from: old, frameSize, to: new, newSize))
        }
        return edits
    }

    /// Moves a point on a frame showing the `old` part of the source at `oldSize` to the same
    /// spot of the picture on a frame showing the `new` part at `newSize`.
    static func transform(from old: CGRect, _ oldSize: CGSize, to new: CGRect, _ newSize: CGSize) -> CGAffineTransform {
        CGAffineTransform(
            a: old.width / new.width * newSize.width / oldSize.width, b: 0,
            c: 0, d: old.height / new.height * newSize.height / oldSize.height,
            tx: (old.minX - new.minX) / new.width * newSize.width,
            ty: (old.minY - new.minY) / new.height * newSize.height
        )
    }
}

/// Words placed on a story.
struct StoryTextItem: Identifiable, Equatable {
    let id: UUID
    var text: String
    var color: CGColor
    /// Font size as a share of the frame's width.
    var size: CGFloat
    /// Center in 0...1 of the frame.
    var center: CGPoint
    /// A band across the frame, a box behind each line, or nothing.
    var style: StoryTextStyle = .plain
    /// How far the words are turned about their center, clockwise.
    var rotation: Angle = .zero

    static let sizes: ClosedRange<CGFloat> = 0.03...0.16
    /// About 18 points on a phone, close to the caption size other story apps start at.
    static let defaultSize: CGFloat = 0.045
    /// Lines wrap at this share of the frame's width. A frame that fills the screen loses at
    /// most a quarter of its width (`StoryMediaFit`), so centered words stay on screen.
    static let maxWidth: CGFloat = 0.75

    var isBlank: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var box: StoryTextFill? {
        if case let .box(fill) = style { fill } else { nil }
    }
}

/// What sits behind a story's words. Words started with a tap get the band.
enum StoryTextStyle: Equatable {
    /// Across the whole frame. Words on it stay in the middle, level, and move only up and down.
    case band(StoryTextFill)
    /// Behind each line.
    case box(StoryTextFill)
    case plain

    enum Kind: CaseIterable {
        case plain, band, box
    }

    /// The app's plum, not the black other story apps use.
    static let defaultBand = StoryTextStyle.band(
        StoryTextFill(color: UIColor(PaeoniaPalette.plum).cgColor, opacity: 0.7)
    )

    var kind: Kind {
        switch self {
        case .band: .band
        case .box: .box
        case .plain: .plain
        }
    }

    var fill: StoryTextFill? {
        switch self {
        case let .band(fill), let .box(fill): fill
        case .plain: nil
        }
    }

    var isBand: Bool {
        kind == .band
    }

    /// The same style in `fill`.
    func filled(_ fill: StoryTextFill) -> StoryTextStyle {
        switch self {
        case .band: .band(fill)
        case .box: .box(fill)
        case .plain: .plain
        }
    }
}

/// The color behind a story's words, on a band or a box. A box's lines join into one shape,
/// so it is as see-through where two lines meet as anywhere else.
struct StoryTextFill: Equatable {
    var color: CGColor
    var opacity: CGFloat

    static let opacities: ClosedRange<CGFloat> = 0.2...1

    init(color: CGColor, opacity: CGFloat) {
        self.color = color
        self.opacity = opacity
    }

    /// Black behind light words and white behind dark ones.
    init(behind textColor: CGColor) {
        let rgb = UIColor(cgColor: textColor)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        rgb.getRed(&red, green: &green, blue: &blue, alpha: nil)
        let isLight = 0.299 * red + 0.587 * green + 0.114 * blue > 0.5
        color = isLight ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1) : StoryEditorColors.white
        opacity = 0.6
    }
}

/// Which part of the words being typed the color row and the slider change. The background
/// part shows the three styles.
enum StoryTextPart: Equatable {
    case words
    case background
}

/// What the editor is doing. It decides which controls show and which gestures work.
enum StoryEditorMode: Equatable {
    case idle
    case editingText(UUID)
    case drawing
    case cropping
}

/// Where the editor shows the media on a screen. The frame fills the screen or fits inside it,
/// as the viewer shows a story (`StoryMediaFit`).
nonisolated struct StoryEditorLayout: Equatable {
    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// The whole source on screen. Its `crop` part covers `frame`.
    let source: CGRect
    /// The kept part on screen.
    let frame: CGRect

    /// `mayFill` lets media close to the screen's shape fill it (`StoryMediaFit`), as the
    /// story viewer shows it. Otherwise the whole kept part shows.
    init(sourceSize: CGSize, crop: CGRect?, screen: CGSize, mayFill: Bool) {
        let kept = crop ?? Self.whole
        let frameSize = CGSize(width: sourceSize.width * kept.width, height: sourceSize.height * kept.height)
        frame = mayFill && StoryMediaFit.fills(frameSize, in: screen)
            ? Self.filled(frameSize, in: CGRect(origin: .zero, size: screen))
            : Self.fitted(frameSize, in: CGRect(origin: .zero, size: screen))
        let width = frame.width / kept.width
        let height = frame.height / kept.height
        source = CGRect(
            x: frame.minX - kept.minX * width, y: frame.minY - kept.minY * height, width: width, height: height
        )
    }

    /// The part of the frame the screen shows, in 0...1 of the frame.
    func visiblePart(of screen: CGSize) -> CGRect {
        let visible = frame.intersection(CGRect(origin: .zero, size: screen))
        guard !visible.isNull, frame.width > 0, frame.height > 0 else { return Self.whole }
        return CGRect(
            x: (visible.minX - frame.minX) / frame.width, y: (visible.minY - frame.minY) / frame.height,
            width: visible.width / frame.width, height: visible.height / frame.height
        )
    }

    static func fitted(_ size: CGSize, in area: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return area }
        let scale = min(area.width / size.width, area.height / size.height)
        return centered(CGSize(width: size.width * scale, height: size.height * scale), in: area)
    }

    private static func filled(_ size: CGSize, in area: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return area }
        let scale = max(area.width / size.width, area.height / size.height)
        return centered(CGSize(width: size.width * scale, height: size.height * scale), in: area)
    }

    private static func centered(_ size: CGSize, in area: CGRect) -> CGRect {
        CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
    }
}
