import SwiftUI

struct PaywallFooterActionsView: View {
    /// A purchase or restore is talking to the App Store. Account actions wait,
    /// so nobody signs out or deletes the account in the middle of a payment.
    /// A purchase, a restore or leaving the relationship is running.
    let isBusy: Bool
    let isRestoring: Bool
    let onRestorePurchases: () -> Void
    /// Opens Apple's subscription sheet. Only someone whose own subscription
    /// ended gets it, so nil hides the link.
    let onManageSubscription: (() -> Void)?
    /// Starts leaving the relationship. Nil hides the link for someone without a partner.
    let onRequestUnpair: (() -> Void)?
    /// Opens the privacy settings: stop sharing location, and usage statistics. Nil
    /// hides the link for someone with neither.
    let onRequestPrivacy: (() -> Void)?
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Divider()
                .background(.paeoniaBorder)
                .padding(.bottom, PaeoniaSpacing.space4)
            restoreButton
            if let onManageSubscription {
                manageSubscriptionButton(onManageSubscription)
            }
            PaeoniaLegalLinksView()
            AccountFooterLinks(
                onRequestPrivacy: onRequestPrivacy,
                onRequestUnpair: onRequestUnpair,
                onSignOut: onSignOut,
                onDeleteAccount: onDeleteAccount
            )
            .disabled(isBusy)
        }
        .frame(maxWidth: 430)
        .frame(maxWidth: .infinity)
    }

    private var restoreButton: some View {
        Button(action: onRestorePurchases) {
            HStack(spacing: PaeoniaSpacing.space8) {
                if isRestoring {
                    ProgressView()
                        .tint(.paeoniaAccentPrimary)
                        .accessibilityHidden(true)
                }
                Text(isRestoring ? .settingsPurchasesRestoring : .paywallRestorePurchases)
                    .font(PaeoniaTypography.bodyEmphasis)
            }
            .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.paeoniaAccentPrimary)
        .disabled(isBusy)
    }

    private func manageSubscriptionButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(.paywallManageSubscription)
                .font(PaeoniaTypography.bodyEmphasis)
                .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.paeoniaAccentPrimary)
        .accessibilityIdentifier("paywall.manageSubscription")
        .disabled(isBusy)
    }
}
