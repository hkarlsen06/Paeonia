import SwiftUI

/// The centered confirmation the paywall can open: leave the relationship. Nothing
/// happens until the user picks the action in the alert.
struct PaywallConfirmationAlerts: ViewModifier {
    @Binding var isConfirmingUnpair: Bool
    let partnerName: String
    let onUnpair: () -> Void

    func body(content: Content) -> some View {
        content
            .alert(Text(.pairingUnpairConfirmTitle(partnerName)), isPresented: $isConfirmingUnpair) {
                Button(role: .destructive, action: onUnpair) {
                    Text(.pairingUnpairConfirmAction)
                }
                Button(role: .cancel, action: {}) {
                    Text(.pairingUnpairConfirmCancel)
                }
            } message: {
                Text(.pairingUnpairConfirmMessage(partnerName.startingSentence))
            }
    }
}
