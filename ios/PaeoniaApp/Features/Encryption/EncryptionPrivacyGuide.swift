import SwiftUI

/// Also available before anyone creates a key. Nothing here requires account data.
/// What stays locked comes first. Each limit is one row whose detail opens in place.
struct EncryptionPrivacyGuide: View {
    var body: some View {
        EncryptionSettingsGroups {
            EncryptionHeader(
                symbol: "eye.slash",
                title: .encryptionInfoHeadline,
                message: .encryptionInfoProtectedDetail,
                titleFont: PaeoniaTypography.illustratedTitle
            )
        } content: {
            Section {
                NavigationLink {
                    EncryptionIllustrationView()
                } label: {
                    EncryptionRowLabel(.encryptionIllustrationTitle, accessory: .chevron)
                }
                .accessibilityIdentifier("encryption.guide.illustration")
            }
            limits
            Section {
                EncryptionRecoveryLink()
            }
        }
        .navigationTitle(Text(.encryptionInfoTitle))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("encryption.guide")
    }

    private var limits: some View {
        Section {
            EncryptionGuideTopic(
                id: "service",
                title: .encryptionInfoServiceTitle,
                details: [.encryptionInfoServiceDetail, .encryptionInfoServiceMore]
            )
            EncryptionGuideTopic(
                id: "timing", title: .encryptionInfoTimingTitle, details: [.encryptionInfoTimingDetail]
            )
            EncryptionGuideTopic(
                id: "invite", title: .encryptionInviteTopic, details: [.encryptionInviteDetail]
            )
            EncryptionGuideTopic(
                id: "location", title: .encryptionInfoLocationTitle, details: [.encryptionInfoLocationDetail]
            )
            EncryptionGuideTopic(
                id: "support",
                title: .encryptionInfoSupportTitle,
                details: [.encryptionInfoSupportDetail, .encryptionInfoSupportMore]
            )
            EncryptionGuideTopic(
                id: "copies", title: .encryptionInfoCopiesTitle, details: [.encryptionInfoCopiesDetail]
            )
            EncryptionGuideTopic(
                id: "earlier", title: .encryptionInfoEarlierTitle, details: [.encryptionInfoEarlierDetail]
            )
        } header: {
            Text(.encryptionInfoLimitsHeader)
        }
    }
}

/// One limit of what encryption covers. The title says what it is about, and the
/// detail opens in place, so the list reads at a glance.
private struct EncryptionGuideTopic: View {
    let id: String
    let title: LocalizedStringResource
    let details: [LocalizedStringResource]

    @State private var isExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toggle
            if isExpanded {
                detail
                    .transition(.opacity)
            }
        }
    }

    private var toggle: some View {
        Button {
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: PaeoniaSpacing.space12) {
                Text(title)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .encryptionRowPadding()
            .contentShape(Rectangle())
        }
        .accessibilityValue(
            Text(isExpanded ? .gamesConversationResultExpanded : .gamesConversationResultCollapsed)
        )
        .accessibilityIdentifier("encryption.guide.topic." + id)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            ForEach(details, id: \.key) { detail in
                Text(detail)
            }
        }
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextSecondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.bottom, PaeoniaSpacing.space16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("encryption.guide.topic." + id + ".detail")
    }
}

/// The ways back in, in the order to try them, and what happens when none is left.
struct EncryptionRecoveryLink: View {
    var body: some View {
        NavigationLink {
            EncryptionSettingsGroups {
                EncryptionHeader(
                    symbol: "key.icloud",
                    title: .encryptionInfoRecoveryTitle,
                    message: .encryptionInfoRecoveryIntro,
                    titleFont: PaeoniaTypography.illustratedTitle
                )
            } content: {
                step(.encryptionInfoRecoveryCloudTitle, .encryptionInfoRecoveryCloud)
                step(.encryptionInfoRecoveryDeviceTitle, .encryptionInfoRecoveryDevice)
                step(.encryptionInfoRecoveryPartnerTitle, .encryptionInfoRecoveryPartner)
                Section {
                    EncryptionFact(symbol: "lock", text: .encryptionInfoRecoveryNone)
                        .encryptionRowPadding()
                }
            }
            .navigationTitle(Text(.encryptionInfoRecoveryTitle))
            .navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("encryption.recovery.options")
        } label: {
            EncryptionRowLabel(.encryptionInfoRecoveryTitle, accessory: .chevron)
        }
        .accessibilityIdentifier("encryption.recovery.guide")
    }

    private func step(_ title: LocalizedStringResource, _ detail: LocalizedStringResource) -> some View {
        Section {
            Text(detail)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .encryptionRowPadding()
        } header: {
            Text(title)
        }
    }
}

/// Opens the guide from the setup step, before there is anything to set.
struct EncryptionPrivacyButton: View {
    @State private var isReading = false

    var body: some View {
        Button {
            isReading = true
        } label: {
            Text(.encryptionInfoTitle)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaAccentPrimary)
                .paeoniaTapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("encryption.setup.privacy")
        .sheet(isPresented: $isReading) {
            NavigationStack {
                EncryptionPrivacyGuide()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button { isReading = false } label: { Text(.commonDone) }
                        }
                    }
            }
            .presentationBackground(.paeoniaBackgroundPrimary)
        }
    }
}
