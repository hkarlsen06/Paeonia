import SwiftUI

/// A list row that does something right here instead of opening a screen, with a
/// spinner while its work runs. It reads like the other rows, a plum icon and
/// plain text, except a destructive role, which draws the whole row in red.
struct SettingsActionRow: View {
    let title: LocalizedStringResource
    let systemImage: String
    var role: ButtonRole?
    var isBusy = false
    let action: () -> Void

    var body: some View {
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
