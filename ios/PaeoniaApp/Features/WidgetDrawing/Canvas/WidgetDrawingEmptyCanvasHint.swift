import PencilKit
import SwiftUI

/// What an empty canvas shows: first a line that says who the drawing is for. After
/// `idleDelay` with nothing drawn, it crossfades into a dotted smiley face to trace or
/// draw over. The first stroke fades either away, and a canvas that is emptied again
/// starts over with the line. Neither is part of the drawing.
struct WidgetDrawingEmptyCanvasHint: View {
    let hint: LocalizedStringResource
    /// Whether nothing is drawn and no stroke is being drawn. A closure, so the canvas
    /// is read here instead of in the drawing screen, and a finger touching down redraws
    /// only this overlay.
    let isCanvasEmpty: () -> Bool

    @State private var showsFace = false

    private static let idleDelay: Duration = .seconds(2)

    private var isEmpty: Bool {
        isCanvasEmpty()
    }

    var body: some View {
        ZStack {
            Text(hint)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextTertiary)
                .multilineTextAlignment(.center)
                .padding(PaeoniaSpacing.space32)
                .opacity(isEmpty && !showsFace ? 1 : 0)

            WidgetDrawingIdleFace()
                .dottedGuide()
                .opacity(isEmpty && showsFace ? 1 : 0)
        }
        .animation(PaeoniaMotion.stateChange, value: isEmpty)
        .animation(PaeoniaMotion.meaningfulMoment, value: showsFace)
        .allowsHitTesting(false)
        // VoiceOver reads the line for as long as the canvas is empty, also while the
        // face shows in its place.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(hint))
        .accessibilityHidden(!isEmpty)
        .task(id: isEmpty) {
            showsFace = false
            guard isEmpty else {
                return
            }
            try? await Task.sleep(for: Self.idleDelay)
            guard !Task.isCancelled else {
                return
            }
            showsFace = true
        }
    }
}

/// A smiley face in the middle of a square canvas, about 60% of its side: the outline,
/// two eyes and a smile.
nonisolated struct WidgetDrawingIdleFace: Shape {
    func path(in rect: CGRect) -> Path {
        Self.unitPath.applying(
            CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width, y: rect.height)
        )
    }

    private static let unitPath: Path = {
        var path = Path(ellipseIn: CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
        for eyeX in [0.4, 0.6] {
            path.addEllipse(in: CGRect(x: eyeX - 0.025, y: 0.39, width: 0.05, height: 0.07))
        }
        path.move(to: CGPoint(x: 0.36, y: 0.57))
        path.addQuadCurve(to: CGPoint(x: 0.64, y: 0.57), control: CGPoint(x: 0.5, y: 0.72))
        return path
    }()
}

#if DEBUG
#Preview {
    WidgetDrawingIdleFace()
        .dottedGuide()
        .frame(width: 320, height: 320)
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
}
#endif
