import SwiftUI

struct PaywallFooterActionsView: View {
    /// A purchase, a restore or leaving the relationship is running.
    let isBusy: Bool
    let reportablePartner: ReportablePartner?
    let privacySafetyService: (any PrivacySafetyServicing)?
    let onReported: () -> Void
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
            if let onManageSubscription {
                manageSubscriptionButton(onManageSubscription)
            }
            if let reportablePartner {
                PartnerSafetyButton(partner: reportablePartner, service: privacySafetyService, onReported: onReported)
                    .disabled(isBusy)
            }
            AccountFooterLinks(
                onRequestPrivacy: onRequestPrivacy,
                onRequestUnpair: onRequestUnpair,
                onSignOut: onSignOut,
                onDeleteAccount: onDeleteAccount
            )
            .disabled(isBusy)
        }
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
    }

    private func manageSubscriptionButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(.paywallManageSubscription)
                .font(PaeoniaTypography.bodyEmphasis)
                .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.buttonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableRow)
        .foregroundStyle(.paeoniaAccentPrimary)
        .accessibilityIdentifier("paywall.manageSubscription")
        .disabled(isBusy)
    }
}

/// These stay with the offer. Keeping them out of the pinned bar leaves room
/// for the plans on a short screen and lets each link wrap at large text sizes.
struct PaywallPurchaseLinks: View {
    let isBusy: Bool
    let isRestoring: Bool
    let onRestorePurchases: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space12) {
                restoreButton
                Text(verbatim: "·")
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
                PaeoniaLegalLinksView()
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(spacing: 0) {
                restoreButton
                PaeoniaLegalLinksView()
            }
        }
        .font(PaeoniaTypography.caption)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var restoreButton: some View {
        Button(action: onRestorePurchases) {
            Text(.paywallRestorePurchases)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
                .modifier(PaeoniaButtonLoadingModifier(isLoading: isRestoring, spinnerColor: .paeoniaAccentPrimary))
        }
        .buttonStyle(.paeoniaPressableRow)
        .foregroundStyle(.paeoniaAccentPrimary)
        .accessibilityLabel(Text(isRestoring ? .settingsPurchasesRestoring : .paywallRestorePurchases))
        .accessibilityIdentifier("paywall.restorePurchases")
        .disabled(isBusy)
    }
}
