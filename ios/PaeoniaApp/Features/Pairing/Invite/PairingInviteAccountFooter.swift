import StoreKit
import SwiftUI

/// The part of the invite screen below the first screen. Someone who pays through the
/// App Store can open Apple's subscription sheet, and everyone can sign out, delete
/// the account and download their data.
struct PairingInviteAccountFooter: View {
    let showsManageSubscription: Bool
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void

    @State private var isManagingSubscription = false

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Divider()
                .background(.paeoniaBorder)
                .padding(.bottom, PaeoniaSpacing.space4)
            if showsManageSubscription {
                manageSubscriptionButton
            }
            AccountFooterLinks(
                onRequestPrivacy: nil,
                onRequestUnpair: nil,
                onSignOut: onSignOut,
                onDeleteAccount: onDeleteAccount
            )
        }
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        .manageSubscriptionsSheet(isPresented: $isManagingSubscription)
    }

    private var manageSubscriptionButton: some View {
        Button {
            isManagingSubscription = true
        } label: {
            Text(.paywallManageSubscription)
                .font(PaeoniaTypography.bodyEmphasis)
                .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableRow)
        .foregroundStyle(.paeoniaAccentPrimary)
        .accessibilityIdentifier("pairing.invite.manageSubscription")
    }
}
