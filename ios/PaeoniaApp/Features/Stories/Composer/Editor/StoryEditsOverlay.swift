import SwiftUI

/// The words and the drawing over a story's frame, laid out at `edits.frameSize`. The editor
/// shows it, and the render draws it into the shared photo or video. The drawing lies over the
/// words, as it does while the person draws.
struct StoryEditsOverlay<Label: View>: View {
    let edits: StoryEdits
    let drawingImage: UIImage?
    @ViewBuilder let label: (StoryTextItem) -> Label

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(edits.texts) { item in
                label(item)
                    .rotationEffect(item.rotation)
                    // A band spans the frame, so it sits in its middle whatever the words' center says.
                    .position(
                        x: (item.style.isBand ? 0.5 : item.center.x) * edits.frameSize.width,
                        y: item.center.y * edits.frameSize.height
                    )
            }
            if let drawingImage {
                Image(uiImage: drawingImage)
                    .resizable()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: edits.frameSize.width, height: edits.frameSize.height, alignment: .topLeading)
        .clipped()
    }
}

/// Words on a story: semibold type in their color, centered, on their band or box, or with a
/// soft shadow so white reads on a bright photo. `inset` widens where a finger can grab them
/// without changing how they wrap.
struct StoryTextLabel: View {
    let item: StoryTextItem
    let frameWidth: CGFloat
    var inset: CGFloat = 0

    var body: some View {
        let pointSize = item.size * frameWidth
        let padding = StoryTextBoxRenderer.padding(pointSize: pointSize)
        let isPlain = item.style == .plain
        let band: StoryTextFill? = if case let .band(fill) = item.style { fill } else { nil }
        // Before anything is typed, a zero-width space keeps one line of the words' size, so the
        // band or box sits where the words will and follows the size slider.
        Text(item.text.isEmpty ? "\u{200B}" : StoryTextLines.wrapped(item, frameWidth: frameWidth))
            .storyTextFont(item, frameWidth: frameWidth)
            .foregroundStyle(Color(cgColor: item.color))
            .textRenderer(StoryTextBoxRenderer(box: item.box, pointSize: pointSize))
            // The lines are already wrapped where the field wraps them.
            .fixedSize()
            .padding(.horizontal, item.box == nil ? 0 : padding.width)
            // A band hugs its lines, a little slimmer than a box.
            .padding(.vertical, isPlain ? 0 : padding.height * (band == nil ? 1 : 0.5))
            .frame(width: band == nil ? nil : frameWidth)
            .background(band.map { Color(cgColor: $0.color).opacity($0.opacity) } ?? .clear)
            .shadow(
                color: isPlain ? .paeoniaShadow.paeoniaShade(.medium) : .clear,
                radius: pointSize * 0.12, y: pointSize * 0.04
            )
            .padding(inset)
            .contentShape(Rectangle())
    }
}

extension View {
    /// The type of a story's words, for the label and the field that edits them. The size is a
    /// share of the frame's width, so it does not follow Dynamic Type: the words are part of
    /// the picture.
    func storyTextFont(_ item: StoryTextItem, frameWidth: CGFloat) -> some View {
        font(Font(StoryTextLines.font(pointSize: item.size * frameWidth)))
            .multilineTextAlignment(.center)
    }
}

/// Where a text field breaks a story's words into lines. SwiftUI's `Text` balances the lines
/// of a paragraph, so the label gets them already broken and shows what was typed.
enum StoryTextLines {
    private struct CacheKey: Hashable {
        let text: String
        let hasBox: Bool
        let sizeBits: UInt64
        let widthBits: UInt64
    }

    private static var wrapCache: [CacheKey: String] = [:]
    private static let wrapCacheLimit = 64

    /// The words' type: the system's sans serif, semibold, as most story apps set words.
    static func font(pointSize: CGFloat) -> UIFont {
        UIFont.systemFont(ofSize: pointSize, weight: .semibold)
    }

    /// Where lines break. A box stays inside it too.
    static func width(_ item: StoryTextItem, frameWidth: CGFloat) -> CGFloat {
        let box = item.box == nil ? 0 : StoryTextBoxRenderer.padding(pointSize: item.size * frameWidth).width * 2
        return frameWidth * StoryTextItem.maxWidth - box
    }

    static func wrapped(_ item: StoryTextItem, frameWidth: CGFloat) -> String {
        let pointSize = item.size * frameWidth
        guard !item.text.isEmpty, pointSize > 0 else { return item.text }
        let key = CacheKey(
            text: item.text,
            hasBox: item.box != nil,
            sizeBits: Double(item.size).bitPattern,
            widthBits: Double(frameWidth).bitPattern
        )
        if let cached = wrapCache[key] { return cached }
        let storage = NSTextStorage(string: item.text, attributes: [.font: font(pointSize: pointSize)])
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(
            size: CGSize(width: width(item, frameWidth: frameWidth), height: .greatestFiniteMagnitude)
        )
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let text = item.text as NSString
        var lines: [String] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, glyphs, _ in
            let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            lines.append(text.substring(with: characters).replacing(/\s+$/, with: ""))
        }
        // The field shows an empty line after a last return, and the label keeps its height.
        if item.text.last?.isNewline == true { lines.append("\u{200B}") }
        let result = lines.joined(separator: "\n")
        if wrapCache.count >= wrapCacheLimit { wrapCache.removeAll(keepingCapacity: true) }
        wrapCache[key] = result
        return result
    }
}

/// Draws a rounded box behind each line, joined into one shape so overlaps don't darken.
struct StoryTextBoxRenderer: TextRenderer {
    let box: StoryTextFill?
    let pointSize: CGFloat

    /// How far the box reaches past a line's letters.
    static func padding(pointSize: CGFloat) -> CGSize {
        CGSize(width: pointSize * 0.32, height: pointSize * 0.12)
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        if let box {
            let padding = Self.padding(pointSize: pointSize)
            let radius = pointSize * 0.24
            var shape = Path()
            for line in layout {
                let bounds = line.typographicBounds.rect
                guard bounds.width > 1 else { continue }
                shape.addRoundedRect(
                    in: bounds.insetBy(dx: -padding.width, dy: -padding.height),
                    cornerSize: CGSize(width: radius, height: radius), style: .continuous
                )
            }
            context.fill(shape, with: .color(Color(cgColor: box.color).opacity(box.opacity)))
        }
        for line in layout {
            context.draw(line)
        }
    }
}
