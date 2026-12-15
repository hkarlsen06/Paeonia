import SwiftUI

/// The archive is already openable here. Replacing its device list has the
/// same consequences as removing the other devices from Settings.
struct EncryptionRenewDevicesStep: View {
    enum Reason: Equatable { case full(UUID), recheck }

    let model: EncryptionScreenModel
    let reason: Reason
    let signOut: OnboardingStepAction

    @State private var isConfirming = false
    @State private var showsReplacement = false
    @State private var showsDeviceHelp = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if reason == .recheck && !showsReplacement {
                recheck
            } else {
                removal
            }
        }
        .confirmRemovingDevices(isPresented: $isConfirming) {
            guard !model.isWorking else { return }
            switch reason {
            case .full(let archive): model.run(.renewDevices(archive: archive))
            case .recheck: model.run(.rotate)
            }
        }
    }

    private var removal: some View {
        EncryptionStep(
            progress: .init(.devices, .first),
            symbol: "ipad.and.iphone",
            tone: .attention,
            title: reason == .recheck ? .encryptionRepairPairOption : .encryptionRenewTitle,
            message: reason == .recheck ? .encryptionRepairPairNote : .encryptionRenewMessage,
            primary: OnboardingStepAction(
                title: .encryptionRemoveButton, isLoading: model.activity == .removing, isEnabled: !model.isWorking,
                identifier: "encryption.renew.remove"
            ) { isConfirming = true },
            secondary: reason == .recheck ? back : signOut,
            scrollTarget: helpTarget
        ) {
            consequences
            lostDeviceHelp
        }
    }

    private var back: OnboardingStepAction {
        OnboardingStepAction(
            title: .commonBack, isEnabled: !model.isWorking, identifier: "encryption.recheck.back"
        ) {
            showsDeviceHelp = false
            showsReplacement = false
        }
    }

    private var recheck: some View {
        EncryptionStep(
            symbol: "person.2",
            tone: .attention,
            title: .encryptionRepairPairTitle,
            message: .encryptionRepairPairMessage,
            primary: OnboardingStepAction(
                title: .commonTryAgain, isLoading: model.activity == .refreshing,
                isEnabled: !model.isWorking, identifier: "encryption.recheck.retry"
            ) { model.run(.refresh) },
            secondary: signOut,
            inlineActions: model.deferredSaveDevice != nil
        ) {
            EncryptionChoiceGroup {
                Button { showsReplacement = true } label: {
                    EncryptionRowLabel(.encryptionRecheckMoreTitle, accessory: .chevron)
                }
                .disabled(model.isWorking)
                .accessibilityIdentifier("encryption.recheck.more")
            }
            EncryptionRequestCards(model: model)
            EncryptionDeferredKeyButton(model: model)
        }
    }

    /// Explain the new key and the limits of signing out before the separate confirmation.
    private var consequences: some View {
        EncryptionFacts {
            EncryptionFact(symbol: "checkmark.circle", text: .encryptionRenewFactKeeps)
                .accessibilityIdentifier("encryption.renew.keeps")
            EncryptionFact(symbol: "rectangle.portrait.and.arrow.right", text: .encryptionRenewFactAccess)
                .accessibilityIdentifier("encryption.renew.copies")
            EncryptionFact(symbol: "icloud.slash", text: .encryptionRenewFactLocalKey)
                .accessibilityIdentifier("encryption.renew.localKey")
        }
    }

    // The longest text sizes can take several screens. Keep the beginning
    // of the instructions in reach instead of jumping to their last line.
    private var helpTarget: String? {
        showsDeviceHelp && !typeSize.isAccessibilitySize ? "lostDeviceHelp" : nil
    }

    // Neither gate can reach the lost-device screen in Settings yet.
    private var lostDeviceHelp: some View {
        EncryptionDisclosure(
            title: .encryptionSettingsLostDeviceRow, identifier: "encryption.renew.why", expansion: $showsDeviceHelp
        ) {
            EncryptionMissingDeviceHelp(showsLater: false)
                .accessibilityIdentifier("encryption.renew.why.detail")
                .id("lostDeviceHelp")
        }
    }
}

extension View {
    func confirmRemovingDevices(isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        alert(Text(.encryptionRemoveConfirmTitle), isPresented: isPresented) {
            Button(role: .destructive, action: perform) {
                Text(.encryptionRemoveConfirmButton)
            }
            .accessibilityIdentifier("encryption.remove.confirm")
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
            .accessibilityIdentifier("encryption.remove.cancel")
        } message: {
            Text(.encryptionRemoveConfirmMessage)
        }
    }
}
