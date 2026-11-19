import SwiftUI

struct PaywallFooterActionsView: View {
    /// A purchase or restore is talking to the App Store. Account actions wait,
    /// so nobody signs out or deletes the account in the middle of a payment.
    /// A purchase, a restore or leaving the relationship is running.
    let isBusy: Bool
    let isRestoring: Bool
    let showsUnpair: Bool
    let onRestorePurchases: () -> Void
    /// Opens Apple's subscription sheet. Only someone whose own subscription
    /// ended gets it, so nil hides the link.
    let onManageSubscription: (() -> Void)?
    let onSignOut: () -> Void
    let onRequestUnpair: () -> Void
    /// Opens the privacy settings: stop sharing location, and usage statistics. Nil
    /// hides the link for someone with neither.
    let onRequestPrivacy: (() -> Void)?
    /// Opens "Download my data". Everyone has the right to their data, so it sits
    /// here for people who cannot reach the rest of the app without a subscription.
    let onRequestDataExport: () -> Void
    let onRequestDeleteAccount: () -> Void

    @State private var isConfirmingSignOut = false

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
            dataActions
            accountActions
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

    /// What a person can do about their own data without a subscription.
    private var dataActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space12) {
                if let onRequestPrivacy {
                    privacyButton(onRequestPrivacy)
                    separator
                }
                dataExportButton
            }

            VStack(spacing: 0) {
                if let onRequestPrivacy {
                    privacyButton(onRequestPrivacy)
                }
                dataExportButton
            }
        }
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaTextTertiary)
        .disabled(isBusy)
    }

    private var accountActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space12) {
                signOutButton
                if showsUnpair {
                    separator
                    unpairButton
                }
                separator
                deleteButton
            }

            VStack(spacing: 0) {
                signOutButton
                if showsUnpair {
                    unpairButton
                }
                deleteButton
            }
        }
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaTextTertiary)
        .disabled(isBusy)
        .signOutConfirmation(isPresented: $isConfirmingSignOut, onSignOut: onSignOut)
    }

    private func privacyButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            footerLabel(.paywallPrivacyTitle)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall.privacy")
    }

    private var signOutButton: some View {
        Button {
            isConfirmingSignOut = true
        } label: {
            footerLabel(.authSignOutButton)
        }
        .buttonStyle(.plain)
    }

    private var unpairButton: some View {
        Button(action: onRequestUnpair) {
            footerLabel(.paywallUnpairButton)
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private var dataExportButton: some View {
        Button(action: onRequestDataExport) {
            footerLabel(.privacySafetyDataExportTitle)
        }
        .buttonStyle(.plain)
    }

    private var deleteButton: some View {
        Button(action: onRequestDeleteAccount) {
            footerLabel(.authDeleteAccountButton)
        }
        .buttonStyle(.plain)
    }

    /// A footer link/label sized for an easy 44pt tap target, matching the
    /// sign-in screen's link cluster.
    private func footerLabel(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private var separator: some View {
        Text(verbatim: "·")
            .foregroundStyle(.paeoniaTextTertiary)
            .accessibilityHidden(true)
    }
}
