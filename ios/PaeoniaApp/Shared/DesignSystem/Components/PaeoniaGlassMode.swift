import SwiftUI

/// How `paeoniaGlassEffect` draws. Liquid Glass samples and filters what is behind it each time the screen
/// draws, which over live video is every frame, so the call screen draws `.plain`.
package nonisolated enum PaeoniaGlassMode: Sendable {
    case glass
    /// A translucent dark fill in the glass's shape, which samples nothing.
    case plain
    /// A faint light fill, for a ground as dark as the plain one, where that one would leave a button without a face.
    case faint
}

extension EnvironmentValues {
    @Entry package var paeoniaGlassMode = PaeoniaGlassMode.glass
}

extension View {
    /// `glassEffect`, drawn the way the environment's `paeoniaGlassMode` says. Nil draws no glass in any mode.
    package func paeoniaGlassEffect(_ glass: Glass?, in shape: some Shape, isPressed: Bool? = nil) -> some View {
        modifier(PaeoniaGlassEffect(glass: glass, shape: shape, isPressed: isPressed))
    }
}

private struct PaeoniaGlassEffect<GlassShape: Shape>: ViewModifier {
    let glass: Glass?
    let shape: GlassShape
    let isPressed: Bool?

    @Environment(\.paeoniaGlassMode) private var mode
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var opaque: Bool { reduceTransparency || contrast == .increased }

    func body(content: Content) -> some View {
        let drawsGlass = mode == .glass && !opaque
        let face = content
            .background {
                if glass != nil, opaque {
                    shape.fill(.paeoniaSurfacePrimary)
                } else if glass != nil, mode == .plain {
                    shape.fill(Color.paeoniaBackgroundSecondary.paeoniaShade(.strong))
                } else if glass != nil, mode == .faint {
                    shape.fill(PaeoniaPalette.blush.paeoniaShade(.subtle))
                }
            }
            .glassEffect(drawsGlass ? glass ?? .identity : .identity, in: shape)
        if let isPressed {
            // Interactive glass already follows the finger. Solid and video controls need their own response.
            face.paeoniaPressFeedback(!drawsGlass && isPressed, scale: 0.95)
        } else {
            face
        }
    }
}
