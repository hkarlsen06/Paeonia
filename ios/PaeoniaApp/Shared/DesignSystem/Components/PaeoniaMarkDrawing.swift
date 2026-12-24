import SwiftUI

/// Where the mark is drawn, in the drawing context's points. `scale` is points per SVG unit.
package nonisolated struct PaeoniaMarkPose: Equatable, Sendable {
    package var center: CGPoint
    package var scale: CGFloat
    package var opacity: Double = 1

    package init(center: CGPoint, scale: CGFloat, opacity: Double = 1) {
        self.center = center
        self.scale = scale
        self.opacity = opacity
    }

    package static func fitting(_ rect: CGRect) -> PaeoniaMarkPose {
        PaeoniaMarkPose(
            center: CGPoint(x: rect.midX, y: rect.midY),
            scale: rect.width / PaeoniaMarkPaths.bounds.width
        )
    }
}

extension GraphicsContext {
    package func drawPaeoniaMark(_ pose: PaeoniaMarkPose) {
        guard pose.opacity > 0 else { return }
        let bounds = PaeoniaMarkPaths.bounds
        var context = self
        context.opacity *= pose.opacity
        context.translateBy(x: pose.center.x, y: pose.center.y)
        context.scaleBy(x: pose.scale, y: pose.scale)
        context.translateBy(x: -bounds.midX, y: -bounds.midY)
        for piece in PaeoniaMarkPaths.pieces {
            context.fill(piece.path, with: .color(piece.role.fill))
        }
    }
}

package struct PaeoniaMarkView: View {

    package init() {
    }

    package var body: some View {
        Canvas { context, size in
            context.drawPaeoniaMark(.fitting(CGRect(origin: .zero, size: size)))
        }
        .aspectRatio(PaeoniaMarkPaths.bounds.width / PaeoniaMarkPaths.bounds.height, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
