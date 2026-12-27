import SwiftUI

/// The call screen's background: a mesh of the app's plum and the partners' petal colors that
/// drifts slowly. It is lightest behind the partner's face and darkest at the corners, so the face,
/// the name and the buttons sit on calm color. It is concentric with the display so it fills the
/// screen, and it is a pill while it grows out of the ring pill. It stands still with Reduce
/// Motion, while the app is not active, and while `isMoving` is false, such as under a video.
struct CallScreenBackground: View {
    var isMoving = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let moves = isMoving && !reduceMotion && scenePhase == .active
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moves)) { context in
            GeometryReader { proxy in
                ConcentricRectangle(
                    corners: .concentric(minimum: .fixed(Self.leastRadius(at: proxy.frame(in: .global)))),
                    isUniform: true
                )
                .fill(MeshGradient(
                    width: 3, height: 3,
                    points: Self.points(at: context.date.timeIntervalSinceReferenceDate),
                    colors: Self.colors
                ))
            }
        }
        .callMorph(.background)
        // Outside the morph, so it shrinks from the whole screen. Inside, it left the safe area's edge as it
        // began to move and lost the strips at the top and the bottom in one frame.
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// Away from the display's edge a concentric corner ends up square, so it stays round on the way. At
    /// the edge the display's own corner decides, which can be square.
    private static func leastRadius(at frame: CGRect) -> CGFloat {
        min(max(0, frame.minX, frame.minY), PaeoniaSpacing.space32)
    }

    /// Row by row from the top. The middle sits behind the face.
    private static let colors: [Color] = {
        let base = Color.paeoniaBackgroundPrimary
        let warm = PaeoniaPalette.petalWarm
        let light = PaeoniaPalette.petalLight
        return [
            base.mix(with: warm, by: 0.30), base.mix(with: warm, by: 0.38), base.mix(with: light, by: 0.30),
            base.mix(with: light, by: 0.14), base.mix(with: warm, by: 0.30), base.mix(with: warm, by: 0.12),
            base.mix(with: warm, by: 0.08), base.mix(with: light, by: 0.12), base.mix(with: light, by: 0.24),
        ]
    }()

    /// The mesh's points at `time` seconds. The middle point and the middle of each edge sway by up
    /// to 6 percent, each with its own period between 9 and 17 seconds. The middle rests a little
    /// above the screen's middle, where the face is.
    nonisolated static func points(at time: Double) -> [SIMD2<Float>] {
        func sway(_ rest: Float, _ period: Double, _ offset: Double) -> Float {
            rest + 0.06 * Float(sin(time * 2 * .pi / period + offset))
        }
        return [
            [0, 0], [sway(0.5, 13, 0), 0], [1, 0],
            [0, sway(0.45, 11, 1)], [sway(0.5, 17, 2), sway(0.44, 9, 3)], [1, sway(0.5, 15, 4)],
            [0, 1], [sway(0.5, 12, 5), 1], [1, 1],
        ]
    }
}
