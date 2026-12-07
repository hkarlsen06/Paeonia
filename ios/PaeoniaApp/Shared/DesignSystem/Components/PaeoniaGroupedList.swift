import SwiftUI

extension View {
    /// Puts a native grouped `List` or `Form` on the plum background. Give its rows
    /// `.listRowBackground(Color.paeoniaSurfacePrimary)`, the fill of
    /// `PaeoniaCard(surface: .raised)`.
    ///
    /// On iPad the sections stop at `PaeoniaSpacing.readableContentWidth`, and the
    /// list still scrolls from anywhere on the screen.
    /// `showsTabBackdrop` is for a tab's first screen, which shows the tabs' shared light.
    func paeoniaGroupedList(showsTabBackdrop: Bool = false) -> some View {
        modifier(PaeoniaGroupedListModifier(showsTabBackdrop: showsTabBackdrop))
    }
}

private struct PaeoniaGroupedListModifier: ViewModifier {
    let showsTabBackdrop: Bool
    /// Nil until the list lays out, which leaves the system's own margins.
    @State private var margins: EdgeInsets?

    func body(content: Content) -> some View {
        content
            // Row icons, switches, and action rows take the tint, not the system blue.
            .tint(.paeoniaAccentPrimary)
            .scrollContentBackground(.hidden)
            .background {
                if showsTabBackdrop {
                    PaeoniaTabBackdrop()
                } else {
                    Color.paeoniaBackgroundPrimary.ignoresSafeArea()
                }
            }
            .contentMargins(.leading, margins?.leading, for: .scrollContent)
            .contentMargins(.trailing, margins?.trailing, for: .scrollContent)
            .onGeometryChange(for: EdgeInsets.self) { proxy in
                // The scroll content's margins count from the list's edges under the safe area, such
                // as a tab bar down the side, so the column is centred in what the safe area leaves.
                let system = proxy.contentMargins(for: .container, edges: .horizontal)
                let centring = (proxy.size.width - PaeoniaSpacing.readableContentWidth) / 2
                return EdgeInsets(
                    top: 0,
                    leading: proxy.safeAreaInsets.leading + max(system.leading, centring),
                    bottom: 0,
                    trailing: proxy.safeAreaInsets.trailing + max(system.trailing, centring)
                )
            } action: { newMargins in
                margins = newMargins
            }
    }
}
