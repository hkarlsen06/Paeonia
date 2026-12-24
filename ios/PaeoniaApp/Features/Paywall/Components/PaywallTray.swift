import SwiftUI

extension View {
    /// Draws the pinned purchase controls as a raised tray across the whole window, so the offer
    /// visibly goes on under it.
    func paywallTray() -> some View {
        modifier(PaywallTray())
    }
}

private struct PaywallTray: ViewModifier {
    /// From the controls to the window's side, which is the same on both sides.
    @State private var sideMargin: CGFloat = 0

    /// Past the bottom of any window. The controls stop above the home indicator.
    private static let reachBelow: CGFloat = 200

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX } action: { sideMargin = $0 }
            .background {
                let shape = UnevenRoundedRectangle(
                    topLeadingRadius: PaeoniaRadius.standard, topTrailingRadius: PaeoniaRadius.standard,
                    style: .continuous
                )
                shape
                    // Lighter than a button that is off, which would vanish on its own color.
                    .fill(.paeoniaSurfacePrimary)
                    .strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
                    .shadow(color: .paeoniaShadow.paeoniaShade(.strong), radius: 24, y: -4)
                    // The outline's sides fall just outside the window.
                    .padding(.horizontal, -max(sideMargin, 0) - PaeoniaRadius.strokeDefault)
                    .padding(.bottom, -Self.reachBelow)
                    .accessibilityHidden(true)
            }
    }
}
