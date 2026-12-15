import SwiftUI

/// The real status at the top of Encryption & devices: checked together, set up
/// alone, or unknown while offline. It sits on the background, not in a card.
struct EncryptionStatusSection: View {
    let model: EncryptionScreenModel

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            if model.needsConnection {
                EncryptionHeader(
                    symbol: "wifi.slash",
                    title: .encryptionSettingsOfflineTitle,
                    message: .encryptionSettingsMissingCheck,
                    titleFont: PaeoniaTypography.illustratedTitle
                )
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("encryption.settings.offline")

                Button { model.run(.refresh) } label: {
                    Text(.commonTryAgain)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaAccentPrimary)
                        .paeoniaTapTarget()
                }
                .buttonStyle(.plain)
                .disabled(model.isWorking)
                .accessibilityIdentifier("encryption.settings.refresh")
            } else {
                currentStatus
                if let change = model.state.change {
                    EncryptionKeyChange(change: change)
                }
            }

            if let lastChecked = model.lastChecked {
                Text(.encryptionSettingsCurrentAsOf(lastChecked.formatted(date: .abbreviated, time: .shortened)))
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var checkDetail: LocalizedStringResource {
        guard let pair = model.state.checkedPair else { return .encryptionSettingsSingleIntro }
        return pair.method == .invitation ? .encryptionSettingsInvite : .encryptionSettingsIntro
    }

    private var currentStatus: some View {
        let paired = model.state.checkedPair != nil
        return EncryptionHeader(
            symbol: paired ? "checkmark.shield.fill" : "key.fill",
            tone: paired ? .checked : .neutral,
            title: paired ? .encryptionSettingsPaired : .encryptionSettingsUnpaired,
            message: checkDetail,
            titleFont: PaeoniaTypography.illustratedTitle
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("encryption.settings.status")
    }
}
