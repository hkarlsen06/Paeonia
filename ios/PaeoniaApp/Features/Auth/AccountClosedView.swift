import StoreKit
import SwiftUI

/// Shown instead of the app when Paeonia banned this account. The person can
/// email support, stop paying, log out, or delete the account. Nothing else
/// works for them, because the server refuses every other request.
struct AccountClosedView: View {
    let isWorking: Bool
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void

    @State private var isManagingSubscription = false
    @State private var isConfirmingDelete = false

    private static let supportEmail = URL(string: "mailto:support@paeonia.no")

    var body: some View {
        OnboardingPage {
            AuthNotice(symbol: "lock.fill", title: .authAccountClosedTitle, message: .authAccountClosedMessage)
        } actions: {
            actions
        }
        .manageSubscriptionsSheet(isPresented: $isManagingSubscription)
        .deleteAccountConfirmation(isPresented: $isConfirmingDelete, onDeleteAccount: onDeleteAccount)
        .accessibilityIdentifier("auth.accountClosed")
    }

    private var actions: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if let supportEmail = Self.supportEmail {
                Link(destination: supportEmail) {
                    Text(.authAccountClosedEmailSupport)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
            }

            Button {
                isManagingSubscription = true
            } label: {
                Text(.authAccountClosedManageSubscription)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())

            SupportCodeButton()
                .buttonStyle(PaeoniaQuietButtonStyle())

            AccountActionLinks(signOutTitle: .settingsAccountLogoutButton, onSignOut: onSignOut) {
                isConfirmingDelete = true
            }
        }
        .disabled(isWorking)
    }
}

struct AccountActionLinks: View {
    let signOutTitle: LocalizedStringResource
    let onSignOut: () -> Void
    let onDeleteAccount: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space12) {
                signOut
                Text(verbatim: "·").accessibilityHidden(true)
                deleteAccount
            }
            .fixedSize()
            VStack(spacing: PaeoniaSpacing.space4) {
                signOut
                deleteAccount
            }
        }
        .buttonStyle(.paeoniaPressableRow)
        .font(PaeoniaTypography.caption)
        .foregroundStyle(.paeoniaTextSecondary)
        .multilineTextAlignment(.center)
    }

    private var signOut: some View {
        Button(action: onSignOut) {
            label(signOutTitle)
        }
    }

    private var deleteAccount: some View {
        Button(action: onDeleteAccount) {
            label(.authDeleteAccountButton)
        }
    }

    private func label(_ title: LocalizedStringResource) -> some View {
        Text(title)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(Rectangle())
    }
}

#Preview {
    PaeoniaScreenFrame {
        AccountClosedView(isWorking: false, onSignOut: {}, onDeleteAccount: {})
    }
    .preferredColorScheme(.dark)
}
