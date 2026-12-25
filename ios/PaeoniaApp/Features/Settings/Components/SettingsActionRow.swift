import SwiftUI

/// A list row that does something right here instead of opening a screen, with a
/// spinner while its work runs. It reads like the other rows, a plum icon and
/// plain text, except a destructive role, which draws the whole row in red.
package struct SettingsActionRow: View {
    package let title: LocalizedStringResource
    package let systemImage: String
    package var role: ButtonRole?
    package var isBusy = false
    package let action: () -> Void

    package init(
        title: LocalizedStringResource,
        systemImage: String,
        role: ButtonRole? = nil,
        isBusy: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.isBusy = isBusy
        self.action = action
    }

    package var body: some View {
        Button(role: role, action: action) {
            Label {
                Text(title)
                    .foregroundStyle(role == .destructive ? Color.paeoniaDestructive : Color.paeoniaTextPrimary)
            } icon: {
                Image(systemName: systemImage)
                    .modifier(PaeoniaButtonLoadingModifier(isLoading: isBusy, spinnerColor: .paeoniaAccentPrimary))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(isBusy)
        .accessibilityValue(isBusy ? Text(.commonLoading) : Text(verbatim: ""))
    }
}
