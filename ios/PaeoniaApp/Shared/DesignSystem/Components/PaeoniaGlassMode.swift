import SwiftUI

/// How `paeoniaGlassEffect` draws. Liquid Glass samples and filters what is behind it each time the screen
/// draws, which over live video is every frame, so a call's controls that stay over the video while the rest
/// hides draw `.plain`, and controls that have faded out draw `.off`.
nonisolated enum PaeoniaGlassMode: Sendable {
    case glass
    /// A translucent dark fill in the glass's shape, which samples nothing.
    case plain
    case off
}

extension EnvironmentValues {
    @Entry var paeoniaGlassMode = PaeoniaGlassMode.glass
}

extension View {
    /// `glassEffect`, drawn the way the environment's `paeoniaGlassMode` says. Nil draws no glass in any mode.
    func paeoniaGlassEffect(_ glass: Glass?, in shape: some Shape) -> some View {
        modifier(PaeoniaGlassEffect(glass: glass, shape: shape))
    }
}

private struct PaeoniaGlassEffect<GlassShape: Shape>: ViewModifier {
    let glass: Glass?
    let shape: GlassShape

    @Environment(\.paeoniaGlassMode) private var mode

    func body(content: Content) -> some View {
        content
            .background {
                if glass != nil, mode == .plain {
                    shape.fill(.black.opacity(0.3))
                }
            }
            .glassEffect(mode == .glass ? glass ?? .identity : .identity, in: shape)
    }
}
