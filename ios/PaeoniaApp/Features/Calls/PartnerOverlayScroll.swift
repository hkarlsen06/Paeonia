import SwiftUI

extension EnvironmentValues {
    @Entry var partnerOverlayContentScrolls = false
}

extension View {
    /// A canvas or a prompt is a fixed part of the layout only while the whole column fits.
    /// Apply inside the pinned bars so they still protect their controls when the column scrolls.
    func partnerOverlayScrollContent(columnWidth: CGFloat? = nil) -> some View {
        modifier(PartnerOverlayScrollContent(columnWidth: columnWidth))
    }
}

private struct PartnerOverlayScrollContent: ViewModifier {
    let columnWidth: CGFloat?

    @Environment(\.partnerOverlayContentScrolls) private var parentScrolls
    @State private var scrolls: Bool?

    func body(content: Content) -> some View {
        content
            .environment(\.partnerOverlayContentScrolls, parentScrolls || scrolls != false)
            // The rows move, but the margins beside their column stay clear.
            .background {
                Color.clear
                    .frame(maxWidth: columnWidth ?? .infinity)
                    .partnerOverlayRegion(.column, isActive: columnWidth != nil)
                    .partnerOverlayRegion(.avoid, isActive: scrolls == true)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                let insets = geometry.contentInsets
                return geometry.contentSize.height + insets.top + insets.bottom > geometry.containerSize.height + 1
            } action: { _, scrolls in
                self.scrolls = scrolls
            }
    }
}
