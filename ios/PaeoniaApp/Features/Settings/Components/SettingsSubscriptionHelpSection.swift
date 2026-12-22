import SwiftUI

/// The You tab's last section: the subscription, support, reporting a
/// problem, the support code and the open source licences, with the legal links and the app version in its footer.
struct SettingsSubscriptionHelpSection: View {
    let viewModel: SettingsViewModel
    let onPurchasesRestored: @MainActor @Sendable () async -> Void
    let problemReports: ProblemReportViewModel

    @State private var activeLink: LegalLink?

    var body: some View {
        Section {
            NavigationLink {
                PurchaseSettingsView(viewModel: viewModel, onPurchasesRestored: onPurchasesRestored)
                    .analyticsScreen("settings_purchases")
            } label: {
                SettingsMenuLabel(
                    .settingsPurchasesSectionTitle,
                    systemImage: "creditcard.fill",
                    value: subscriptionValue
                )
            }

            supportRow
            problemReportRow
            SupportCodeButton(isMenuRow: true)
            licencesRow
        } header: {
            Text(.settingsSectionSubscriptionHelp)
        } footer: {
            VStack(spacing: 0) {
                PaeoniaLegalLinksView()
                SettingsVersionFooter()
            }
            .frame(maxWidth: .infinity)
            .padding(.top, PaeoniaSpacing.space16)
            .padding(.bottom, PaeoniaSpacing.space32)
        }
    }

    private var subscriptionValue: Text? {
        guard case let .loaded(details) = viewModel.subscriptionDetailsState else {
            return nil
        }
        return Text(details.status.title)
    }

    private var licencesRow: some View {
        NavigationLink {
            LicencesView()
                .analyticsScreen("settings_licences")
        } label: {
            SettingsMenuLabel(.settingsLicencesTitle, systemImage: "doc.text.fill")
        }
        .accessibilityIdentifier("settings.licences")
    }

    /// Counts the developer's replies this person has not read, like the badge on the You tab.
    private var problemReportRow: some View {
        NavigationLink {
            ProblemReportView(viewModel: problemReports)
                .analyticsScreen("problem_report")
        } label: {
            SettingsMenuLabel(.settingsProblemReportTitle, systemImage: "exclamationmark.bubble.fill")
        }
        .badge(AppBadges.shared.counts.more)
        .accessibilityIdentifier("settings.problemReport")
    }

    private var supportRow: some View {
        Button {
            activeLink = .support
        } label: {
            LabeledContent {
                Image(systemName: "arrow.up.right")
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            } label: {
                SettingsMenuLabel(.authSignInSupport, systemImage: "questionmark.circle.fill")
            }
        }
        .accessibilityRemoveTraits(.isButton)
        .accessibilityAddTraits(.isLink)
        .legalLinkSheet($activeLink)
    }
}
