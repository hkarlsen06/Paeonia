import SwiftUI

extension View {
    /// Marks this view as the source a screen zooms out of, but only when a namespace is
    /// provided. A nil namespace passes through untouched, as used by previews (which present
    /// nothing) and to skip the source under Reduce Motion. A `cornerRadius` keeps a rounded
    /// card's corners while it grows, instead of the zoom's square ones. While a screen closes
    /// back into it, iOS cuts off what reaches outside it, so `glow` is how far its shadows go.
    @ViewBuilder
    package func zoomSource(
        _ id: some Hashable, in namespace: Namespace.ID?, cornerRadius: CGFloat? = nil, glow: CGFloat = 0
    ) -> some View {
        if let namespace, let cornerRadius {
            matchedTransitionSource(id: id, in: namespace) { source in
                source.clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            }
        } else if let namespace {
            padding(glow)
                .matchedTransitionSource(id: id, in: namespace)
                .padding(-glow)
        } else {
            self
        }
    }

    /// Zooms a pushed screen or a cover out of its matching `zoomSource(_:in:cornerRadius:)`,
    /// so what was tapped appears to grow into the new screen. When `enabled` is false
    /// (Reduce Motion) or no namespace is provided, it keeps its default transition. Enable it
    /// only when the source opened the screen: a pushed screen whose source has never been on
    /// screen, such as one a link opened, has no swipe back.
    @ViewBuilder
    package func zoomTransition(_ id: some Hashable, in namespace: Namespace.ID?, enabled: Bool) -> some View {
        if enabled, let namespace {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}
