import SwiftUI

/// Also available before anyone creates a key. Nothing here requires account data.
/// What stays sealed comes first, then the example to try, then each limit as one
/// row whose detail opens in place.
struct EncryptionPrivacyGuide: View {
    var body: some View {
        EncryptionSettingsGroups {
            EncryptionGuideHero()
        } content: {
            Section {
                EncryptionSealedGrid()
            }
            Section {
                EncryptionExampleLink()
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
                id: "service", symbol: "eye", title: .encryptionInfoServiceTitle,
                details: [.encryptionInfoServiceDetail, .encryptionInfoServiceMore]
            )
            EncryptionGuideTopic(
                id: "timing", symbol: "clock", title: .encryptionInfoTimingTitle,
                details: [.encryptionInfoTimingDetail]
            )
            EncryptionGuideTopic(
                id: "invite", symbol: "person.2", title: .encryptionInviteTopic, details: [.encryptionInviteDetail]
            )
            EncryptionGuideTopic(
                id: "location", symbol: "location", title: .encryptionInfoLocationTitle,
                details: [.encryptionInfoLocationDetail]
            )
            EncryptionGuideTopic(
                id: "support", symbol: "lifepreserver", title: .encryptionInfoSupportTitle,
                details: [.encryptionInfoSupportDetail, .encryptionInfoSupportMore]
            )
            EncryptionGuideTopic(
                id: "copies", symbol: "doc.on.doc", title: .encryptionInfoCopiesTitle,
                details: [.encryptionInfoCopiesDetail]
            )
            EncryptionGuideTopic(
                id: "earlier", symbol: "clock.arrow.circlepath", title: .encryptionInfoEarlierTitle,
                details: [.encryptionInfoEarlierDetail]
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
    let symbol: String
    let title: LocalizedStringResource
    let details: [LocalizedStringResource]

    @State private var isExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = 24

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
                Image(systemName: symbol)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .frame(width: iconColumn)
                    .accessibilityHidden(true)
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
        .padding(.leading, PaeoniaSpacing.space16 + iconColumn + PaeoniaSpacing.space12)
        .padding(.trailing, PaeoniaSpacing.space16)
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
            EncryptionRowLabel(.encryptionInfoRecoveryTitle, symbol: "door.left.hand.open", accessory: .chevron)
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
