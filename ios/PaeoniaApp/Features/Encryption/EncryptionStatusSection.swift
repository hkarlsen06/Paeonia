import SwiftUI

/// The real status at the top of Encryption & devices: checked together, set up
/// alone, or unknown while offline. It sits centered on the background, with the
/// way to check again right under the status it confirms.
struct EncryptionStatusSection: View {
    let model: EncryptionScreenModel

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            if model.needsConnection {
                offline
            } else {
                currentStatus
                if let pair = model.state.checkedPair {
                    EncryptionCheckCodesLink(pair: pair)
                }
                if let change = model.state.change {
                    EncryptionKeyChange(change: change)
                        .multilineTextAlignment(.leading)
                        .padding(PaeoniaSpacing.space16)
                        .background(
                            .paeoniaSurfaceSecondary,
                            in: .rect(cornerRadius: PaeoniaRadius.radius16, style: .continuous)
                        )
                }
            }

            if let lastChecked = model.lastChecked {
                Text(.encryptionSettingsCurrentAsOf(lastChecked.formatted(date: .abbreviated, time: .shortened)))
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextTertiary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var offline: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            VStack(spacing: PaeoniaSpacing.space16) {
                EncryptionStatusTile(symbol: "wifi.slash", tone: .neutral, prominent: true)
                titles(.encryptionSettingsOfflineTitle, .encryptionSettingsMissingCheck)
            }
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
        }
    }

    private var checkDetail: LocalizedStringResource {
        guard let pair = model.state.checkedPair else { return .encryptionSettingsSingleIntro }
        return pair.method == .invitation ? .encryptionSettingsInvite : .encryptionSettingsIntro
    }

    private var currentStatus: some View {
        let paired = model.state.checkedPair != nil
        return VStack(spacing: PaeoniaSpacing.space16) {
            EncryptionStatusArt(paired: paired)
            titles(paired ? .encryptionSettingsPaired : .encryptionSettingsUnpaired, checkDetail)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("encryption.settings.status")
    }

    private func titles(_ title: LocalizedStringResource, _ message: LocalizedStringResource) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Two phones and a heart once both partners have checked, with a seal of the check
/// under the heart. Before pairing, the pink wax seal stands for the key alone.
private struct EncryptionStatusArt: View {
    let paired: Bool

    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var phonesWidth: CGFloat = 168
    @ScaledMetric(relativeTo: .largeTitle) private var sealWidth: CGFloat = 92
    @ScaledMetric(relativeTo: .title) private var badgeSize: CGFloat = 30

    var body: some View {
        Group {
            if paired {
                Image(.pairedPhones)
                    .resizable()
                    .scaledToFit()
                    .frame(width: min(phonesWidth, 220))
                    .overlay(alignment: .bottom) { badge }
            } else {
                Image(.homeWaxSealPink)
                    .resizable()
                    .scaledToFit()
                    .frame(width: min(sealWidth, 132))
            }
        }
        .background {
            let glow = min(phonesWidth, 220)
            RadialGradient(
                colors: [(paired ? PaeoniaPalette.lavender : PaeoniaPalette.pink).paeoniaShade(.subtle), .clear],
                center: .center, startRadius: 0, endRadius: glow * 0.7
            )
            .frame(width: glow * 1.6, height: glow * 1.2)
        }
        .padding(.top, PaeoniaSpacing.space8)
        .accessibilityHidden(true)
        .task { shown = true }
    }

    private var badge: some View {
        Image(systemName: "checkmark.seal.fill")
            .accessibilityHidden(true)
            .font(.system(size: min(badgeSize, 44), weight: .semibold))
            .foregroundStyle(.paeoniaSuccess)
            .background(Circle().fill(Color.paeoniaBackgroundPrimary).padding(2))
            .offset(y: min(badgeSize, 44) * 0.45)
            .animation(reduceMotion ? nil : PaeoniaMotion.cardReveal.delay(0.2)) {
                $0.scaleEffect(shown || reduceMotion ? 1 : 0.4).opacity(shown || reduceMotion ? 1 : 0)
            }
    }
}

/// The one way to check again, right under the status it confirms. Checking
/// grants nothing, so it can sit this close to the status.
private struct EncryptionCheckCodesLink: View {
    let pair: EncryptionAccessState.CheckedPair

    var body: some View {
        NavigationLink {
            EncryptionPairCheck(pair: pair)
                .id(pair.comparison.scope)
        } label: {
            Label {
                Text(.encryptionSettingsCheckAgain)
            } icon: {
                Image(systemName: "qrcode.viewfinder")
            }
            .font(PaeoniaTypography.bodyEmphasis)
            .foregroundStyle(.paeoniaAccentPrimary)
            .padding(.horizontal, PaeoniaSpacing.space20)
            .padding(.vertical, PaeoniaSpacing.space12)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .background(.paeoniaAccentWell, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityIdentifier("encryption.settings.pairCode")
    }
}
