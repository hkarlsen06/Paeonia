import SwiftUI

/// A synchronizable item can be observed here before any other device receives it,
/// so the row says only what this device holds.
struct EncryptionCloudSection: View {
    let model: EncryptionScreenModel

    private var saved: Bool { model.state.cloudRecoveryEnabled }

    private var status: LocalizedStringResource {
        if model.state.cloudSaveUnconfirmed { return .encryptionIssueCloudTitle }
        return saved ? .encryptionSettingsKeyHere : .encryptionSettingsKeyAbsent
    }

    /// The status reads in color too: saved, not saved, or saved but not yet confirmed.
    private var tone: (symbol: String, color: Color) {
        if model.state.cloudSaveUnconfirmed { return ("exclamationmark.icloud", .paeoniaWarning) }
        return saved ? ("checkmark.icloud", .paeoniaSuccess) : ("icloud.slash", .paeoniaTextSecondary)
    }

    private var help: LocalizedStringResource {
        if model.state.cloudSaveUnconfirmed { return .encryptionRotationUnconfirmed }
        return saved ? .encryptionSettingsCloudFooter : .encryptionSettingsCloudOffFooter
    }

    var body: some View {
        Section {
            EncryptionRowLabel(
                .encryptionSettingsCloudRow,
                value: Text(status).foregroundStyle(tone.color),
                symbol: tone.symbol,
                symbolColor: .paeoniaOrnament
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("encryption.settings.cloud")

            if !saved, let current = model.state.devices.first(where: \.current) {
                EncryptionSaveKeyButton(model: model, device: current.id)
                    .id(current.id)
            }
            EncryptionRecoveryLink()
        } header: {
            Text(.encryptionSettingsNewDeviceHeader)
        } footer: {
            Text(help)
        }
    }
}

/// Ask only when sharing a key. A different installation needs its own decision.
private struct EncryptionSaveKeyButton: View {
    let model: EncryptionScreenModel
    let device: UUID
    @State private var isConfirming = false

    var body: some View {
        Button {
            isConfirming = true
        } label: {
            HStack {
                EncryptionRowLabel(
                    .encryptionSettingsCloudEnableButton,
                    symbol: "icloud.and.arrow.up",
                    titleColor: .paeoniaAccentPrimary
                )
                if model.activity == .savingKey {
                    ProgressView()
                        .padding(.trailing, PaeoniaSpacing.space16)
                        .accessibilityHidden(true)
                }
            }
        }
        .disabled(model.isWorking || model.needsConnection)
        .accessibilityIdentifier("encryption.settings.cloud.enable")
        .confirmCloudSave(isPresented: $isConfirming, model: model, device: device)
    }
}

extension View {
    func confirmCloudSave(
        isPresented: Binding<Bool>, model: EncryptionScreenModel, device: UUID,
        failed: @escaping @MainActor (EncryptionAccessIssue) -> Void = { _ in }
    ) -> some View {
        modifier(CloudConfirmation(isPresented: isPresented, model: model, device: device, failed: failed))
    }
}

/// Consent is never sticky. A retry, including after a lost reply, needs
/// a fresh decision. Only a read of this installation can confirm the save.
private struct CloudConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let model: EncryptionScreenModel
    let device: UUID
    let failed: @MainActor (EncryptionAccessIssue) -> Void
    @Environment(PaeoniaBannerCenter.self) private var banners: PaeoniaBannerCenter?

    func body(content: Content) -> some View {
        content.alert(Text(.encryptionCloudConfirmTitle), isPresented: $isPresented) {
            Button {
                let center = banners
                Task {
                    let issue = await model.perform(.enableCloudRecovery(device: device))
                    guard let saved = model.keySavedHere(device) else { return }
                    if saved {
                        center?.show(.info(
                            title: String(localized: .encryptionRotationSavedTitle),
                            message: String(localized: .encryptionRotationSavedDetail),
                            systemImage: "key.icloud"
                        ))
                    } else {
                        failed(issue ?? .unavailable)
                    }
                }
            } label: {
                Text(.encryptionCloudConfirmSave)
            }
            .accessibilityIdentifier("encryption.cloud.confirm")
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
            .accessibilityIdentifier("encryption.cloud.cancel")
        } message: {
            Text(.encryptionCloudConfirmMessage)
        }
    }
}
