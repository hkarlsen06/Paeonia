import SwiftUI

/// Marks a word the renderer draws as scrambled pixels instead of letters.
nonisolated struct SealedGlyphTag: TextAttribute {}

/// A row's preview line. A sealed preview draws its body as pixel glyphs that re-roll
/// several times a second, so a partner's answer the user hasn't opened stays a surprise.
struct SealedAnswerText: View {
    let preview: DailyRowPreview

    /// Frames per second of the re-roll.
    private static let rate = 8.0
    private static let placeholder = "\u{FFFC}"

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAppeared = false
    @State private var isInScrollViewport = true

    var body: some View {
        if preview.isSealed {
            let text = sealedText
            let isAnimating = !reduceMotion && scenePhase == .active && isAppeared && isInScrollViewport
            Group {
                if reduceMotion {
                    text.textRenderer(SealedGlyphRenderer(seed: 0))
                } else {
                    TimelineView(.animation(minimumInterval: 1 / Self.rate, paused: !isAnimating)) { timeline in
                        let seed = isAnimating ? Int(timeline.date.timeIntervalSinceReferenceDate * Self.rate) : 0
                        text.textRenderer(SealedGlyphRenderer(seed: seed))
                    }
                }
            }
            .onAppear { isAppeared = true }
            .onDisappear { isAppeared = false }
            .onScrollVisibilityChange(threshold: 0.01) { isInScrollViewport = $0 }
            // The real words sit in the layout, so VoiceOver must hear something else.
            .accessibilityLabel(Text(.dailyChallengeRowNewPartnerAnswer(preview.sender)))
        } else {
            Text(verbatim: preview.text)
        }
    }

    /// The localized "sender: body" line with the body split into words, so the spaces
    /// between them stay untagged and the words keep their gaps.
    private var sealedText: Text {
        let template = String(localized: .chatsCoupleChatPreview(preview.sender, Self.placeholder))
        let parts = template.components(separatedBy: Self.placeholder)
        let prefix = parts.first ?? ""
        let suffix = parts.dropFirst().joined(separator: Self.placeholder)
        return Text.joined(
            [Text(verbatim: prefix)] + Self.runs(of: preview.body) + [Text(verbatim: suffix)]
        )
    }

    private static func runs(of body: String) -> [Text] {
        var result: [Text] = []
        var current = ""
        var currentIsSpace = false
        func flush() {
            guard !current.isEmpty else { return }
            result.append(currentIsSpace
                ? Text(verbatim: current)
                : Text(verbatim: current).customAttribute(SealedGlyphTag()))
            current = ""
        }
        for character in body {
            if current.isEmpty || character.isWhitespace != currentIsSpace {
                flush()
                currentIsSpace = character.isWhitespace
            }
            current.append(character)
        }
        flush()
        return result
    }
}

/// Draws every run as SwiftUI would, except sealed words: each glyph becomes a small
/// grid of square pixels, randomly filled from `seed`, in the row's text colour. The
/// real letters are never drawn.
nonisolated struct SealedGlyphRenderer: TextRenderer {
    typealias AnimatableData = EmptyAnimatableData

    var seed: Int

    private let rows = 6
    private let fillChance = 0.5

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var glyphIndex = 0
        for line in layout {
            for run in line {
                guard run[SealedGlyphTag.self] != nil else {
                    ctx.draw(run)
                    continue
                }
                for slice in run {
                    drawGlyph(slice.typographicBounds, index: glyphIndex, in: &ctx)
                    glyphIndex += 1
                }
            }
        }
    }

    /// A grid standing on the baseline about as tall as a capital. Every glyph shares one
    /// pixel size, as in a pixel font, so a narrow letter gets fewer columns, not smaller pixels.
    private func drawGlyph(_ bounds: Text.Layout.TypographicBounds, index: Int, in ctx: inout GraphicsContext) {
        let pixel = bounds.ascent * 0.72 / CGFloat(rows)
        guard pixel > 0 else { return }
        let columns = max(1, Int((bounds.width / pixel).rounded()) - 1)
        let origin = CGPoint(
            x: bounds.origin.x + (bounds.width - pixel * CGFloat(columns)) / 2,
            y: bounds.origin.y - pixel * CGFloat(rows)
        )
        var path = Path()
        for row in 0..<rows {
            for column in 0..<columns where isFilled(glyph: index, cell: row * columns + column) {
                path.addRect(CGRect(
                    x: origin.x + CGFloat(column) * pixel,
                    y: origin.y + CGFloat(row) * pixel,
                    width: pixel, height: pixel
                ))
            }
        }
        // One fill per glyph, so neighbouring pixels join without a seam.
        ctx.fill(path, with: .foreground)
    }

    private func isFilled(glyph: Int, cell: Int) -> Bool {
        var value = UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15
        value ^= UInt64(truncatingIfNeeded: glyph) &* 0xBF58_476D_1CE4_E5B9
        value ^= UInt64(truncatingIfNeeded: cell) &* 0x94D0_49BB_1331_11EB
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return Double(value >> 11) / Double(1 << 53) < fillChance
    }
}
