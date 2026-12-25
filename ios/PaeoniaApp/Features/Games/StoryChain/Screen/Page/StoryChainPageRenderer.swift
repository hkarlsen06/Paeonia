import SwiftUI

/// The blinking caret after the partner's draft. It lies over its place in the text, so a blink
/// does not draw the story again.
struct StoryChainCaret: View {
    let layouts: Text.LayoutKey.Value

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The caret redraws this often while it blinks.
    private static let frameInterval: TimeInterval = 1.0 / 20

    var body: some View {
        GeometryReader { proxy in
            if let text = layouts.first, let place = Self.place(in: text.layout) {
                let origin = proxy[text.origin]
                TimelineView(.animation(minimumInterval: Self.frameInterval, paused: reduceMotion)) { context in
                    StoryChainParagraphSegment(string: StoryChainParagraph.caret, role: .caret).styledText
                        .font(StoryChainPageStyle.bodyFont)
                        .fixedSize()
                        .opacity(reduceMotion ? 1 : Self.opacity(at: context.date))
                }
                .position(x: origin.x + place.midX, y: origin.y + place.midY)
            }
        }
        .allowsHitTesting(false)
    }

    private static func place(in layout: Text.Layout) -> CGRect? {
        for line in layout.reversed() {
            for run in line where run[StoryChainCaretTag.self] != nil { return run.typographicBounds.rect }
        }
        return nil
    }

    /// One blink a second: on for a while, a quick fade, off for a while, a quick fade back.
    private static func opacity(at date: Date) -> Double {
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
        return min(max(0.5 + 0.9 * cos(phase * 2 * .pi), 0), 1)
    }
}

/// Draws the story paragraph. It draws every run as SwiftUI would, except the
/// line that is arriving, whose words rise and sharpen one by one, and the
/// caret, which `StoryChainCaret` draws. It also records where each line sits, for taps.
///
/// The renderer is a value that SwiftUI makes again on every change. The view
/// owns `frames` and passes the same box each time.
nonisolated struct StoryChainPageRenderer: TextRenderer {
    typealias AnimatableData = EmptyAnimatableData

    /// The line that writes itself in, and how long it has been going.
    struct Arrival: Equatable, Sendable {
        let lineID: UUID
        var elapsed: TimeInterval
    }

    var arrival: Arrival?
    var timing: StoryChainArrivalTiming
    var reduceMotion: Bool
    let frames: StoryChainLineFrames

    /// Leave room for the rise and blur without widening the paragraph's drawing proposal.
    /// Horizontal display padding makes the renderer wrap at a different width from the scroll view.
    var displayPadding: EdgeInsets {
        EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0)
    }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var recorded: [UUID: [CGRect]] = [:]
        for line in layout {
            for (lineID, rect) in drawRow(line, in: &ctx) {
                recorded[lineID, default: []].append(rect)
            }
        }
        frames.replace(with: recorded)
    }

    /// Draws one row of text and returns where each line sits in it.
    private func drawRow(_ row: Text.Layout.Line, in ctx: inout GraphicsContext) -> [UUID: CGRect] {
        var rects: [UUID: CGRect] = [:]
        for run in row {
            if run[StoryChainCaretTag.self] != nil { continue }
            guard let tag = run[StoryChainLineTag.self] else {
                ctx.draw(run)
                continue
            }
            let reached = progress(of: tag)
            if reached > 0 {
                let rect = run.typographicBounds.rect
                rects[tag.lineID] = rects[tag.lineID].map { $0.union(rect) } ?? rect
            }
            draw(run, progress: reached, in: &ctx)
        }
        return rects
    }

    /// How far a word has come. Words of other lines are done.
    private func progress(of tag: StoryChainLineTag) -> Double {
        guard let arrival, arrival.lineID == tag.lineID else { return 1 }
        if reduceMotion {
            return timing.fadeProgress(elapsed: arrival.elapsed)
        }
        return timing.progress(wordIndex: tag.wordIndex, wordCount: tag.wordCount, elapsed: arrival.elapsed)
    }

    private func draw(_ run: Text.Layout.Run, progress: Double, in ctx: inout GraphicsContext) {
        guard progress < 1 else {
            ctx.draw(run)
            return
        }
        guard progress > 0 else { return }
        var faded = ctx
        faded.opacity = progress
        if !reduceMotion {
            let remaining = 1 - progress
            faded.translateBy(x: 0, y: timing.rise * remaining)
            faded.addFilter(.blur(radius: timing.blur * remaining))
        }
        faded.draw(run)
    }
}
