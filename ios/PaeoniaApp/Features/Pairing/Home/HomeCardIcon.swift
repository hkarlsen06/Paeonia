import SwiftUI

/// The symbol stays inside the same circle even when the label beside it
/// grows to several lines at an accessibility text size.
struct HomeCardIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(PaeoniaTypography.caption.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(.paeoniaAccentPrimary)
            .frame(width: 32, height: 32)
            .background(.paeoniaSurfaceSecondary, in: Circle())
            .accessibilityHidden(true)
    }
}
