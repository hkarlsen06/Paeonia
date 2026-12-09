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
            ConcentricRectangle(corners: .concentric, isUniform: true)
                .fill(MeshGradient(
                    width: 3, height: 3,
                    points: Self.points(at: context.date.timeIntervalSinceReferenceDate),
                    colors: Self.colors
                ))
        }
        .ignoresSafeArea()
        .callMorph(.background)
        .accessibilityHidden(true)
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
