import SwiftUI

/// The picture on the welcome screen: the Home Screen drawing widget with a note from a
/// partner on it, laid out like `PaeoniaWidgetEntryView` (the drawing on top, who drew
/// it and when underneath). The note is `WelcomeDoodleInk`, handwritten "miss you" with
/// a heart. On launch the pen writes it once, stroke by stroke, then it holds still.
/// Under Reduce Motion it shows finished.
///
/// Touching the canvas clears the note and lets the person draw on it instead
/// (`WelcomeFingerDoodle`), into `doodle`. The note does not come back while the
/// screen shows.
///
/// The tile grows to the size of a large widget and shrinks on short screens. The
/// whole tile is one image to VoiceOver.
struct WelcomeWidgetDoodle: View {
    @Binding var doodle: WelcomeCarriedDoodle?

    /// The tile's side when the screen has room for it.
    static let maxSide: CGFloat = 280
    /// The smallest it gets before the welcome screen scrolls instead.
    private static let minSide: CGFloat = 150
    /// How long after the screen is revealed the pen lands, so the tile has dropped
    /// into place first.
    private static let writingDelay: TimeInterval = 0.45

    private let ink = WelcomeDoodleInk.current

    @Environment(\.launchContentRevealed) private var revealed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The welcome screen keeps the pen's place through a change of window or text size.
    struct Writing {
        var start: Date?
        var isWritten = false
    }

    @Binding private var writing: Writing
    /// The person has touched the canvas, so the note is gone.
    @State private var isDoodling = false

    init(doodle: Binding<WelcomeCarriedDoodle?>, writing: Binding<Writing>) {
        _doodle = doodle
        _writing = writing
        _isDoodling = State(initialValue: doodle.wrappedValue != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)

                ZStack {
                    note
                        .opacity(isDoodling ? 0 : 1)

                    WelcomeFingerDoodle(doodle: $doodle) {
                        withAnimation(PaeoniaMotion.easeOut(duration: 0.15)) {
                            isDoodling = true
                        }
                    }
                }
                .clipShape(DrawingCanvasShape())
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            footer
                // The sample author/time are decoration inside the already-described widget preview.
                .accessibilityHidden(true)
        }
        // The system's content margin on a widget.
        .padding(PaeoniaSpacing.space16)
        .aspectRatio(1, contentMode: .fit)
        .paeoniaTileSurface(cornerRadius: PaeoniaRadius.standard)
        .frame(minHeight: Self.minSide, idealHeight: Self.minSide, maxHeight: Self.maxSide)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(doodle == nil ? .welcomeDoodleAccessibility : .widgetDrawingCanvasLabel))
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("welcome.doodle")
        .onChange(of: doodle) { _, latest in
            isDoodling = latest != nil
        }
        .task(id: revealed && !reduceMotion) {
            guard !reduceMotion else {
                writing.isWritten = true
                return
            }
            guard revealed, !writing.isWritten else { return }
            let start = writing.start ?? Date.now.addingTimeInterval(Self.writingDelay)
            writing.start = start
            let remaining = start.timeIntervalSinceNow + ink.duration
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            guard !Task.isCancelled else { return }
            writing.isWritten = true
        }
    }

    /// Redrawn every frame only while the pen is moving.
    private var note: some View {
        let paused = writing.start == nil || writing.isWritten || isDoodling || reduceMotion
        return TimelineView(.animation(paused: paused)) { timeline in
            Canvas { context, size in
                draw(in: &context, side: size.width, elapsed: elapsed(at: timeline.date))
            }
        }
        .accessibilityHidden(true)
    }

    private func elapsed(at date: Date) -> TimeInterval {
        if writing.isWritten || reduceMotion {
            return .infinity
        }
        guard let writingStart = writing.start else {
            return 0
        }
        return max(0, date.timeIntervalSince(writingStart))
    }

    /// Draws each stroke as far as the pen has got by `elapsed`, as short segments so
    /// the line can thin where the pen lands and lifts.
    private func draw(in context: inout GraphicsContext, side: CGFloat, elapsed: TimeInterval) {
        let scale = side / WelcomeDoodleInk.canvasSide

        for stroke in ink.strokes where elapsed > stroke.start {
            let time = min(1, (elapsed - stroke.start) / stroke.duration)
            // Quick to start and slowing a little into the end, like a hand.
            let reached = stroke.length * CGFloat(1 - pow(1 - time, 1.6))
            let shading = GraphicsContext.Shading.color(color(of: stroke.ink))

            for index in stroke.points.indices.dropFirst() {
                let startDistance = stroke.distances[index - 1]
                guard startDistance < reached else {
                    break
                }
                let from = stroke.points[index - 1]
                var to = stroke.points[index]
                let endDistance = stroke.distances[index]
                if endDistance > reached, endDistance > startDistance {
                    let part = (reached - startDistance) / (endDistance - startDistance)
                    to = CGPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part)
                }
                let taper = WelcomeDoodleInk.taper(at: endDistance / max(stroke.length, 0.001), length: stroke.length)
                var segment = Path()
                segment.move(to: CGPoint(x: from.x * scale, y: from.y * scale))
                segment.addLine(to: CGPoint(x: to.x * scale, y: to.y * scale))
                context.stroke(
                    segment,
                    with: shading,
                    style: StrokeStyle(lineWidth: stroke.width * taper * scale, lineCap: .round)
                )
            }
        }
    }

    private func color(of ink: WelcomeDoodleInk.Ink) -> Color {
        switch ink {
        case .petal: PaeoniaPalette.petalLight
        case .blush: .paeoniaWidgetDrawing
        }
    }

    /// Who wrote it and when, in the widget's own type: the partner's name, then the
    /// time it was saved, which is a moment ago.
    private var footer: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(.welcomeDoodleAuthor)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)

            Text(Date.now.formatted(.clock()))
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.paeoniaTextSecondary)
        }
        .lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
#Preview {
    @Previewable @State var writing = WelcomeWidgetDoodle.Writing()
    WelcomeWidgetDoodle(doodle: .constant(nil), writing: $writing)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaeoniaGlowBackground())
        .preferredColorScheme(.dark)
}
#endif
