import SwiftUI

extension View {
    /// The centered alert that asks before signing out, because signing out removes
    /// what this phone has not sent yet. The profile screen, the paywall and the join
    /// screen use it.
    func signOutConfirmation(isPresented: Binding<Bool>, onSignOut: @escaping () -> Void) -> some View {
        modifier(SignOutConfirmation(isPresented: isPresented, onSignOut: onSignOut))
    }
}

private struct SignOutConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let onSignOut: () -> Void

    @Environment(WaitingLetterModel.self) private var waitingLetter: WaitingLetterModel?

    func body(content: Content) -> some View {
        content.alert(Text(.settingsAccountLogoutConfirmTitle), isPresented: $isPresented) {
            Button(role: .destructive, action: onSignOut) {
                Text(.settingsAccountLogoutButton)
            }
            .accessibilityIdentifier("settings.account.logout.confirm")
            Button(role: .cancel, action: {}) {
                Text(.commonCancel)
            }
        } message: {
            Text(message)
        }
    }

    /// A letter written before the partner joined exists nowhere else, so the alert names it.
    private var message: LocalizedStringResource {
        waitingLetter?.letter?.hasContent == true
            ? .waitingLetterSignOutMessage : .settingsAccountLogoutConfirmMessage
    }
}
