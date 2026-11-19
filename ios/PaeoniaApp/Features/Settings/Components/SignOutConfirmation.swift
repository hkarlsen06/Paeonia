import SwiftUI

extension View {
    /// The centered alert that asks before signing out, because signing out removes
    /// what this phone has not sent yet. The profile screen, the paywall and the join
    /// screen use it.
    func signOutConfirmation(isPresented: Binding<Bool>, onSignOut: @escaping () -> Void) -> some View {
        alert(Text(.settingsAccountLogoutConfirmTitle), isPresented: isPresented) {
            Button(role: .destructive, action: onSignOut) {
                Text(.settingsAccountLogoutButton)
            }
            .accessibilityIdentifier("settings.account.logout.confirm")
            Button(role: .cancel, action: {}) {
                Text(.commonCancel)
            }
        } message: {
            Text(.settingsAccountLogoutConfirmMessage)
        }
    }
}
