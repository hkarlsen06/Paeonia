import SwiftUI
import UIKit

/// A small picture of an iPhone Home Screen with the large Paeonia widget showing the
/// person's own drawing. The widget copies `PaeoniaWidgetEntryView`: the plum
/// background, the square drawing with the canvas corners, and the name, time and
/// refresh button under it.
///
/// Everything is sized from the picture's width, not from Dynamic Type, because it is
/// a picture. VoiceOver reads it as one image.
///
/// `activeStep` follows the how-to list: the press ring shows on step 0, the icons
/// jiggle like edit mode on steps 1 to 3, and the widget pops on step 4. Nil keeps it
/// still, for Reduce Motion. `isAdded` stops the motion, pops the widget and puts a
/// check on it. `arrival` is where a flying picture of the drawing is. Before `.settling`
/// the Home Screen is hidden, and before `.landed` the widget is left out, so nothing
/// that looks like a second drawing shows under the picture. The drawing's place is
/// `WidgetHomeScreenMockDrawingSlot`. At `.landed` the drawing shows at once where the
/// picture landed and the widget grows out of it, showing its name and time as its edge
/// passes them.
struct WidgetHomeScreenMock: View {
    let drawing: UIImage
    var authorName: String?
    var activeStep: Int?
    var isAdded = false
    var arrival: DrawingArrival = .landed

    /// Width over height, close to a phone screen.
    static let aspectRatio: CGFloat = 0.56

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var popCount = 0
    /// Keep the saved time fixed while the demo's timeline draws each frame.
    @State private var savedAt = Date.now
    /// The drawing's square in the widget, where the widget grows from.
    @State private var drawingFrame: CGRect = .zero

    private var hidesWidget: Bool { arrival < .landed }
    private var showsPress: Bool { !reduceMotion && !isAdded && activeStep == 0 }
    private var jiggles: Bool { !reduceMotion && !isAdded && (1...3).contains(activeStep ?? -1) }

    var body: some View {
        GeometryReader { proxy in
            let metrics = Metrics(width: proxy.size.width)

            TimelineView(.animation(paused: !(showsPress || jiggles))) { context in
                screen(metrics: metrics, time: context.date.timeIntervalSinceReferenceDate)
            }
        }
        .aspectRatio(Self.aspectRatio, contentMode: .fit)
        .onChange(of: activeStep) { _, step in
            if !reduceMotion, step == WidgetNudgeHowTo.stepCount - 1 {
                popCount += 1
            }
        }
        .onChange(of: isAdded) { _, added in
            if added, !reduceMotion {
                popCount += 1
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.onboardingWidgetNudgeMockAccessibility))
        .accessibilityAddTraits(.isImage)
        .fadesInWithTheLanding(arrival)
    }

    private func screen(metrics: Metrics, time: TimeInterval) -> some View {
        let shape = RoundedRectangle(cornerRadius: metrics.width * 0.13, style: .continuous)

        return VStack(spacing: 0) {
            widget(metrics: metrics, time: time)
                .padding(.top, metrics.width * 0.13)

            Text(.appTitle)
                .font(.system(size: metrics.width * 0.04, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.top, metrics.width * 0.02)

            iconRow(metrics: metrics, time: time)
                .padding(.top, metrics.width * 0.05)

            Spacer(minLength: 0)

            dock(metrics: metrics, time: time)
                .padding(.bottom, metrics.width * 0.04)
        }
        .padding(.horizontal, metrics.margin)
        .frame(width: metrics.width, height: metrics.width / Self.aspectRatio)
        .background(wallpaper)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(.paeoniaTextPrimary.paeoniaShade(.soft), lineWidth: max(2, metrics.width * 0.014))
        }
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 18, y: 10)
    }

    private var wallpaper: some View {
        LinearGradient(
            colors: [
                PaeoniaPalette.pink.paeoniaShade(.dense),
                PaeoniaPalette.lavender.paeoniaShade(.dense),
                .paeoniaBackgroundElevated
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    // MARK: Widget

    private static let widgetGrowth = Animation.spring(duration: 0.55, bounce: 0)
    private nonisolated static let widgetSpace = "WidgetHomeScreenMock.widget"

    private func widget(metrics: Metrics, time: TimeInterval) -> some View {
        let side = metrics.widgetSide
        // Read here, since the keyframe closure can't read view state.
        let pops = !reduceMotion
        let tile = WidgetGrowingOutOfDrawing(
            drawing: drawingFrame,
            cornerRadius: side * 0.065,
            growth: hidesWidget ? 0 : 1
        )

        return VStack(alignment: .leading, spacing: side * 0.03) {
            widgetDrawing

            widgetFooter(side: side)
        }
        .padding(side * 0.05)
        .frame(width: side, height: side * 1.05)
        .coordinateSpace(.named(Self.widgetSpace))
        .mask {
            tile.animation(reduceMotion ? nil : Self.widgetGrowth, value: hidesWidget)
        }
        .background {
            tile
                .fill(.paeoniaBackgroundPrimary)
                .animation(reduceMotion ? nil : Self.widgetGrowth, value: hidesWidget)
        }
        .overlay(alignment: .topTrailing) {
            if isAdded {
                addedBadge(side: side)
                    .transition(reduceMotion ? .opacity : .paeoniaPop)
            }
        }
        .rotationEffect(jiggleAngle(index: 0, time: time))
        .keyframeAnimator(initialValue: CGFloat(1), trigger: popCount) { content, scale in
            content.scaleEffect(pops ? scale : 1)
        } keyframes: { _ in
            SpringKeyframe(1.05, duration: 0.18, spring: .snappy)
            SpringKeyframe(1, duration: 0.5, spring: .bouncy)
        }
    }

    private var widgetDrawing: some View {
        GeometryReader { proxy in
            let drawingSide = min(proxy.size.width, proxy.size.height)

            Image(uiImage: drawing)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                // Backed like the picture that flies in, so it looks the same the
                // moment it lands, while the widget around it still fades in.
                .background(.paeoniaBackgroundPrimary)
                .clipShape(DrawingCanvasShape())
                .accessibilityHidden(true)
                .frame(width: drawingSide, height: drawingSide)
                .opacity(hidesWidget ? 0 : 1)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.widgetSpace)) } action: {
                    drawingFrame = $0
                }
                .anchorPreference(key: WidgetHomeScreenMockDrawingSlot.self, value: .bounds) { $0 }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func widgetFooter(side: CGFloat) -> some View {
        HStack(spacing: side * 0.03) {
            VStack(alignment: .leading, spacing: 1) {
                if let authorName = authorName?.trimmedNonEmpty {
                    Text(verbatim: authorName)
                        .font(.system(size: side * 0.05, weight: .semibold))
                        .foregroundStyle(.paeoniaTextPrimary)
                }

                Text(savedAt, format: .clock())
                    .font(.system(size: side * 0.038, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "arrow.clockwise")
                .font(.system(size: side * 0.036, weight: .semibold))
                .foregroundStyle(PaeoniaPalette.petalLight)
                .frame(width: side * 0.088, height: side * 0.088)
                .background(PaeoniaPalette.petalLight.paeoniaShade(.subtle), in: Circle())
                .accessibilityHidden(true)
        }
    }

    private func addedBadge(side: CGFloat) -> some View {
        Image(systemName: "checkmark")
            .font(.system(size: side * 0.06, weight: .bold))
            .foregroundStyle(.paeoniaTextInverse)
            .frame(width: side * 0.14, height: side * 0.14)
            .background(PaeoniaPalette.petalLight, in: Circle())
            .accessibilityHidden(true)
            .offset(x: side * 0.04, y: -side * 0.04)
    }

    // MARK: Icons

    /// Three apps and one empty spot, where the press ring shows.
    private func iconRow(metrics: Metrics, time: TimeInterval) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { index in
                VStack(spacing: metrics.width * 0.02) {
                    appIcon(metrics: metrics, opacity: 0.22 + Double(index) * 0.05)
                    Capsule()
                        .fill(.white.opacity(0.5))
                        .frame(width: metrics.icon * 0.7, height: metrics.width * 0.012)
                }
                .rotationEffect(jiggleAngle(index: index + 1, time: time))
                .frame(width: metrics.cell)
            }

            pressRing(metrics: metrics, time: time)
                .frame(width: metrics.cell)
        }
    }

    private func dock(metrics: Metrics, time: TimeInterval) -> some View {
        HStack(spacing: 0) {
            ForEach(0..<4, id: \.self) { index in
                Group {
                    if index == 3 {
                        paeoniaIcon(metrics: metrics)
                    } else {
                        appIcon(metrics: metrics, opacity: 0.2 + Double(index) * 0.04)
                    }
                }
                .rotationEffect(jiggleAngle(index: index + 4, time: time))
                .frame(width: metrics.cell)
            }
        }
        .padding(.vertical, metrics.width * 0.035)
        .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: metrics.width * 0.08, style: .continuous))
    }

    private func appIcon(metrics: Metrics, opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: metrics.icon * 0.225, style: .continuous)
            .fill(.white.opacity(opacity))
            .frame(width: metrics.icon, height: metrics.icon)
    }

    /// The asset is the whole app icon, rounded corners included.
    private func paeoniaIcon(metrics: Metrics) -> some View {
        Image(.paeoniaAppIconMark)
            .resizable()
            .scaledToFit()
            .frame(width: metrics.icon, height: metrics.icon)
            .accessibilityHidden(true)
    }

    /// A fingertip held on the empty spot, with a ring growing out of it.
    @ViewBuilder
    private func pressRing(metrics: Metrics, time: TimeInterval) -> some View {
        let progress = time.truncatingRemainder(dividingBy: 1.4) / 1.4

        ZStack {
            Circle()
                .stroke(.white.opacity(0.7 * (1 - progress)), lineWidth: max(1.5, metrics.width * 0.01))
                .frame(width: metrics.icon * 0.95, height: metrics.icon * 0.95)
                .scaleEffect(0.5 + 0.5 * progress)

            Circle()
                .fill(.white.opacity(0.55))
                .frame(width: metrics.icon * 0.42, height: metrics.icon * 0.42)
        }
        .frame(width: metrics.icon, height: metrics.icon)
        .opacity(showsPress ? 1 : 0)
        .animation(PaeoniaMotion.stateChange, value: showsPress)
    }

    /// The small back and forth of edit mode. Each icon starts at a different point,
    /// so they don't swing together.
    private func jiggleAngle(index: Int, time: TimeInterval) -> Angle {
        guard jiggles else {
            return .zero
        }
        return .degrees(sin(time * 2 * .pi * 6 + Double(index) * 1.7) * 1.8)
    }
}

/// The widget's tile growing out of its drawing: the drawing's square at a growth of 0,
/// the whole tile at 1.
private nonisolated struct WidgetGrowingOutOfDrawing: Shape {
    let drawing: CGRect
    let cornerRadius: CGFloat
    var growth: CGFloat

    var animatableData: CGFloat {
        get { growth }
        set { growth = newValue }
    }

    func path(in rect: CGRect) -> Path {
        func mix(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
            start + (end - start) * growth
        }
        let frame = CGRect(
            x: mix(drawing.minX, rect.minX),
            y: mix(drawing.minY, rect.minY),
            width: mix(drawing.width, rect.width),
            height: mix(drawing.height, rect.height)
        )
        let corner = mix(DrawingCanvasShape.cornerRadius(in: drawing), cornerRadius)
        return RoundedRectangle(cornerRadius: corner, style: .continuous).path(in: frame)
    }
}

/// Where the widget's drawing sits in a `WidgetHomeScreenMock`.
struct WidgetHomeScreenMockDrawingSlot: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private struct Metrics {
    let width: CGFloat

    var margin: CGFloat { width * 0.07 }
    /// One of the four columns.
    var cell: CGFloat { (width - 2 * margin) / 4 }
    var icon: CGFloat { cell * 0.74 }
    /// The large widget spans all four columns, edge to edge with the icons.
    var widgetSide: CGFloat { width - 2 * margin - (cell - icon) }
}

#if DEBUG
#Preview("Still") {
    WidgetHomeScreenMock(drawing: UIImage(resource: .placeholderSketch), authorName: "Hjalmar")
        .frame(width: 230)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaeoniaGlowBackground())
        .preferredColorScheme(.dark)
}

#Preview("Jiggling") {
    WidgetHomeScreenMock(drawing: UIImage(resource: .placeholderSketch), authorName: "Hjalmar", activeStep: 2)
        .frame(width: 230)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaeoniaGlowBackground())
        .preferredColorScheme(.dark)
}
#endif

private extension View {
    /// Fades the Home Screen in once the flying drawing has nearly landed. Fades only,
    /// because the flying picture aims at the drawing's place, and the Home Screen is
    /// there well before the picture lands in it. Slow to start, unlike other entrances,
    /// so it builds up behind the picture as the picture slows into its place. The eye is
    /// on the picture.
    func fadesInWithTheLanding(_ arrival: DrawingArrival) -> some View {
        animation(PaeoniaMotion.standardCurve(duration: 0.45)) {
            $0.opacity(arrival >= .settling ? 1 : 0)
        }
    }
}
