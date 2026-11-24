import SwiftUI

#Preview {
    PaeoniaScreenFrame {
        PaywallView(
            session: AuthSession(
                id: UUID().uuidString,
                provider: .apple,
                displayName: "Alvilde",
                timeZoneID: "Europe/Oslo",
                profilePhotoAssetID: nil,
                profileStatus: .complete
            ),
            audience: .unpaired,
            onPurchaseConfirmed: {},
            joinCodeSubmission: PairingCodeSubmission(check: { _ in false }, accept: { _ in }),
            onSignOut: {},
            onUnpaired: {},
            onDeleteAccount: {}
        )
    }
    .preferredColorScheme(.dark)
    .environment(PaeoniaBannerCenter())
}
