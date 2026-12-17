import SwiftUI

/// In Settings the latest change has already been checked by both partners.
struct EncryptionKeyChange: View {
    let change: EncryptionAccessState.Change

    /// The same icon column as the device rows, so the icon sits across both lines.
    @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = 28

    private var title: LocalizedStringResource {
        switch change {
        case .own: .encryptionSettingsYourKey
        case .partner: .encryptionSettingsPartnerKey
        case .both: .encryptionSettingsBothKeys
        case .connection: .encryptionSettingsNewConnection
        }
    }

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: "key")
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(width: iconColumn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(.encryptionSettingsConfirmedChange)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("encryption.change")
    }
}

/// A repeat check in Settings never changes trust or approves a device.
struct EncryptionPairCheck: View {
    let pair: EncryptionAccessState.CheckedPair
    @State private var guide = PartnerCheckGuide()

    var body: some View {
        PartnerCheckFlow(comparison: pair.comparison, role: .settings, guide: guide) {
            EncryptionCheckHelp()
        }
        .environment(\.encryptionStepAboveTabBar, true)
        .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
        .padding(.horizontal, PaeoniaSpacing.space16)
        .paeoniaScreenBackground()
        .navigationTitle(Text(.encryptionSettingsCheckAgain))
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct EncryptionCheckHelp: View {
    var body: some View {
        EncryptionDisclosure(title: .encryptionVerifyWhyTitle, identifier: "encryption.verify.whyToggle") {
            Text(.encryptionVerifyWhy)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("encryption.verify.why")
        }
    }
}
