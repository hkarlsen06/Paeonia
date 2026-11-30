import SwiftUI

extension View {
    /// The centered alert that asks before deleting the account. Nothing is deleted
    /// until the person picks the destructive action.
    func deleteAccountConfirmation(isPresented: Binding<Bool>, onDeleteAccount: @escaping () -> Void) -> some View {
        alert(Text(.authDeleteAccountConfirmTitle), isPresented: isPresented) {
            Button(role: .destructive, action: onDeleteAccount) {
                Text(.authDeleteAccountConfirmAction)
            }
            .accessibilityIdentifier("settings.account.delete.confirm")
            Button(role: .cancel, action: {}) {
                Text(.authDeleteAccountConfirmCancel)
            }
        } message: {
            Text(.authDeleteAccountConfirmMessage)
        }
    }
}
