import SwiftUI

extension View {
    /// Puts a native grouped `List` or `Form` on the plum background. Give its rows
    /// `.listRowBackground(Color.paeoniaSurfacePrimary)`, the fill of
    /// `PaeoniaCard(surface: .raised)`.
    ///
    /// On iPad the sections stop at `PaeoniaSpacing.readableContentWidth`, and the
    /// list still scrolls from anywhere on the screen.
    /// `showsTabBackdrop` is for a tab's first screen, which shows the tabs' shared light.
    package func paeoniaGroupedList(showsTabBackdrop: Bool = false) -> some View {
        modifier(PaeoniaGroupedListModifier(showsTabBackdrop: showsTabBackdrop))
    }
}

private struct PaeoniaGroupedListModifier: ViewModifier {
    let showsTabBackdrop: Bool

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            // The margins count from the list's edges under the safe area.
            // Center the rows before the list measures wrapped labels.
            let system = proxy.contentMargins(for: .container, edges: .horizontal)
            let inset = (proxy.size.width - PaeoniaSpacing.readableContentWidth) / 2
            let leading = proxy.safeAreaInsets.leading + max(system.leading, inset)
            let trailing = proxy.safeAreaInsets.trailing + max(system.trailing, inset)
            content
                .contentMargins(.leading, leading, for: .scrollContent)
                .contentMargins(.trailing, trailing, for: .scrollContent)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
        }
        .tint(.paeoniaAccentPrimary)
        .background {
            if showsTabBackdrop {
                PaeoniaTabBackdrop()
            } else {
                Color.paeoniaBackgroundPrimary.ignoresSafeArea()
            }
        }
    }
}
