import SwiftUI

/// A quiet, copy-free launch state that picks up where the system launch screen
/// leaves off. It is often visible only for a split second, so it should not try
/// to explain work that the user will not have time to read.
struct AuthLaunchingView: View {
    var body: some View {
        ZStack {
            Color.paeoniaBackgroundPrimary

            Image(.paeoniaLaunchPetalMark)
                .accessibilityHidden(true)
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.appStateLaunching))
    }
}

/// Shown while the account is being deleted. Like the other notices, a spinner and
/// the text sit a little above the middle of the screen.
struct AuthDeletingAccountView: View {
    var body: some View {
        PaeoniaScreenScroll {
            VStack(spacing: PaeoniaSpacing.space20) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.paeoniaAccentPrimary)

                Text(.authDeletingTitle)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
        }
    }
}

struct RelationshipEndedNoticeView: View {
    let isWorking: Bool
    var reportablePartner: ReportablePartner?
    var privacySafetyService: (any PrivacySafetyServicing)? = PrivacySafetyServiceFactory.makeDefault()
    let onAcknowledge: () -> Void

    @State private var isShowingDataExport = false

    var body: some View {
        OnboardingPage {
            AuthNotice(
                symbol: "heart.slash.fill", title: .authRelationshipEndedTitle, message: .authRelationshipEndedMessage
            )
        } actions: {
            VStack(spacing: PaeoniaSpacing.space8) {
                Button(action: onAcknowledge) {
                    Text(.authRelationshipEndedAcknowledgeButton)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isWorking))

                // The download needs no subscription, and the paywall offers it too
                // once this notice is gone.
                Button {
                    isShowingDataExport = true
                } label: {
                    Text(.privacySafetyDataExportTitle)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                .accessibilityIdentifier("relationshipEnded.dataExport")

                if let reportablePartner {
                    PartnerSafetyButton(
                        partner: reportablePartner,
                        service: privacySafetyService,
                        onReported: onAcknowledge
                    )
                }
            }
            .disabled(isWorking)
        }
        .sheet(isPresented: $isShowingDataExport) {
            DataExportScreen()
        }
    }
}

struct AuthNotice: View {
    let symbol: String
    let title: LocalizedStringResource
    let message: LocalizedStringResource

    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 48
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space20) {
            Image(systemName: symbol)
                .font(.system(size: min(iconSize, 56), weight: .semibold))
                .foregroundStyle(.paeoniaOrnament)
                .accessibilityHidden(true)

            VStack(spacing: PaeoniaSpacing.space8) {
                Text(title)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)

                Text(message)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    // Keep the supporting copy a touch narrower than the title so
                    // the two wrapped lines stay balanced instead of a long line
                    // followed by a short orphan.
                    .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 0 : PaeoniaSpacing.space24)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }
}
