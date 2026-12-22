import SwiftUI

/// What a person can do about their own account and data on a screen they cannot
/// leave without a partner or a subscription: privacy settings, "Download my data",
/// the support code, sign out, leave the relationship and delete the account. A nil callback hides
/// its link. Confirmations and the data export sheet belong to this view.
struct AccountFooterLinks: View {
    /// Opens the privacy settings. Nil hides the link for someone with nothing to set.
    let onRequestPrivacy: (() -> Void)?
    /// Starts leaving the relationship. Nil hides the link for someone without a partner.
    let onRequestUnpair: (() -> Void)?
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void

    @State private var isConfirmingSignOut = false
    @State private var isConfirmingDelete = false
    @State private var isShowingDataExport = false

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            EncryptionAccountButton()
            Group {
                dataActions
                SupportCodeButton()
                    .buttonStyle(.paeoniaPressableRow)
                accountActions
            }
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextTertiary)
        }
        .signOutConfirmation(isPresented: $isConfirmingSignOut, onSignOut: onSignOut)
        .deleteAccountConfirmation(isPresented: $isConfirmingDelete, onDeleteAccount: onDeleteAccount)
        .sheet(isPresented: $isShowingDataExport) {
            DataExportScreen()
        }
    }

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
    }

    private var accountActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space12) {
                signOutButton
                if let onRequestUnpair {
                    separator
                    unpairButton(onRequestUnpair)
                }
                separator
                deleteButton
            }

            VStack(spacing: 0) {
                signOutButton
                if let onRequestUnpair {
                    unpairButton(onRequestUnpair)
                }
                deleteButton
            }
        }
    }

    private func privacyButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            footerLabel(.paywallPrivacyTitle)
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityIdentifier("paywall.privacy")
    }

    private var dataExportButton: some View {
        Button {
            isShowingDataExport = true
        } label: {
            footerLabel(.privacySafetyDataExportTitle)
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityIdentifier("account.footer.dataExport")
    }

    private var signOutButton: some View {
        Button {
            isConfirmingSignOut = true
        } label: {
            footerLabel(.authSignOutButton)
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityIdentifier("account.footer.signOut")
    }

    private func unpairButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            footerLabel(.paywallUnpairButton)
        }
        .buttonStyle(.paeoniaPressableRow)
    }

    private var deleteButton: some View {
        Button {
            isConfirmingDelete = true
        } label: {
            footerLabel(.authDeleteAccountButton)
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityIdentifier("account.footer.delete")
    }

    /// A footer link sized for an easy 44pt tap target, matching the sign-in
    /// screen's link cluster.
    private func footerLabel(_ text: LocalizedStringResource) -> some View {
        Text(text)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }

    private var separator: some View {
        Text(verbatim: "·")
            .accessibilityHidden(true)
    }
}
