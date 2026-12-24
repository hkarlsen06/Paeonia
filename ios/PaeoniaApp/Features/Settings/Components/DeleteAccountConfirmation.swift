import SwiftUI

extension View {
    /// The centered alert that asks before deleting the account. Nothing is deleted
    /// until the person picks the destructive action. `asksToSaveFirst` is for the You tab, the only
    /// place where the person can still open what they may want to keep.
    func deleteAccountConfirmation(
        isPresented: Binding<Bool>, asksToSaveFirst: Bool = false, onDeleteAccount: @escaping () -> Void
    ) -> some View {
        alert(Text(.authDeleteAccountConfirmTitle), isPresented: isPresented) {
            Button(role: .destructive, action: onDeleteAccount) {
                Text(.authDeleteAccountConfirmAction)
            }
            .accessibilityIdentifier("settings.account.delete.confirm")
            Button(role: .cancel, action: {}) {
                Text(.authDeleteAccountConfirmCancel)
            }
        } message: {
            Text(asksToSaveFirst ? .authDeleteAccountConfirmMessage : .authDeleteAccountConfirmMessageLocked)
        }
    }
}
