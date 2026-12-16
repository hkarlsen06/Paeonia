import SwiftUI

/// A rotation can land on a personal account, a partner check or a wait.
/// This decision belongs to the new installation, before any of those routes.
struct EncryptionRotationStep: View {
    private enum Help { case later, lostDevice }
    private enum RetryAnchor: Hashable { case failure(UUID), help(UUID) }

    let model: EncryptionScreenModel
    let device: UUID
    var resumed = false

    @State private var confirming = false
    @State private var help: Help?
    @State private var retryAnchor: RetryAnchor?
    @State private var retryMessage: LocalizedStringResource?
    @AccessibilityFocusState(for: .voiceOver) private var readsFailure: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        EncryptionStep(
            progress: !resumed && model.deviceChange == .signedOutOthers(device) ? .init(.devices, .last) : nil,
            symbol: "key.icloud",
            title: .encryptionRotationTitle,
            message: introduction,
            primary: OnboardingStepAction(
                title: retryAnchor == nil ? .encryptionSettingsCloudEnableButton : .encryptionRotationTryAgain,
                isLoading: model.activity == .savingKey, isEnabled: !model.isWorking,
                identifier: "encryption.rotation.save"
            ) { confirming = true },
            primaryContext: retryMessage ?? .encryptionRotationIfLostHere,
            secondary: OnboardingStepAction(
                title: model.state.cloudSaveUnconfirmed ? .commonDone : .encryptionRotationLater,
                isEnabled: !model.isWorking,
                identifier: model.state.cloudSaveUnconfirmed ? "encryption.rotation.done" : "encryption.rotation.later"
            ) {
                if resumed { dismiss() } else { model.deferCloudRecovery(device) }
            },
            scrollTarget: scrollTarget
        ) {
            Text(.encryptionRotationIfLostHere)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("encryption.rotation.consequences")

            recoveryHelp
            if let retryAnchor, let retryMessage {
                Text(retryMessage)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("encryption.rotation.retry")
                    .accessibilityFocused($readsFailure)
                    .task {
                        guard case .failure = retryAnchor,
                              await EncryptionConfirmationFocus.isReady() else { return }
                        readsFailure = true
                    }
                    .id(retryAnchor)
            }
        }
        .confirmCloudSave(isPresented: $confirming, model: model, device: device) { issue in
            let message = issue.cloudSaveMessage
            retryMessage = message
            retryAnchor = .failure(UUID())
            if !UIAccessibility.isVoiceOverRunning {
                AccessibilityNotification.Announcement(String(localized: message)).post()
            }
        }
    }

    // A second attempt may fail before it can check the first save.
    private var introduction: LocalizedStringResource? {
        if model.state.cloudSaveUnconfirmed {
            return retryMessage == .encryptionRotationUnconfirmed ? nil : .encryptionRotationUnconfirmed
        }
        return retryAnchor == nil ? .encryptionRotationMessage : nil
    }

    // Keep the buttons in place as help opens. With accessibility sizes
    // the whole page scrolls, starting with the first line of the advice.
    private var scrollTarget: AnyHashable? {
        if let retryAnchor { return retryAnchor }
        return typeSize.isAccessibilitySize ? nil : help
    }

    private var recoveryHelp: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            if !model.state.cloudSaveUnconfirmed { laterHelp }
            EncryptionDisclosure(
                title: .encryptionSettingsLostDeviceRow, identifier: "encryption.rotation.lost",
                expansion: showing(.lostDevice)
            ) {
                EncryptionMissingDeviceHelp(saveUnconfirmed: model.state.cloudSaveUnconfirmed)
                    .accessibilityIdentifier("encryption.rotation.lost.detail")
                    .id(Help.lostDevice)
            }
        }
    }

    private var laterHelp: some View {
        EncryptionDisclosure(
            title: .encryptionRotationKeepLocal, identifier: "encryption.rotation.options",
            expansion: showing(.later)
        ) {
            EncryptionFacts {
                EncryptionFact(symbol: "iphone", text: .encryptionRotationUntil)
                if hasPartner {
                    EncryptionFact(symbol: "person.2", text: .encryptionRotationPaired)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("encryption.rotation.options.detail")
            Text(.encryptionRotationReturn)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("encryption.rotation.return")
                .id(Help.later)
        }
    }

    private func showing(_ page: Help) -> Binding<Bool> {
        Binding(get: { help == page }, set: { showing in
            help = showing ? page : nil
            // Opening help pushes an existing warning down. Reveal it
            // again above Retry without skipping the first lines at large text sizes.
            if showing, retryAnchor != nil, !typeSize.isAccessibilitySize {
                retryAnchor = .help(UUID())
            }
        })
    }

    private var hasPartner: Bool {
        model.state.checkedPair != nil || model.state.phase != .ready
    }
}

/// Removal ends access to Paeonia. Trust in the Apple Account must be an
/// independent decision before making the replacement key synchronizable.
struct EncryptionMissingDeviceHelp: View {
    var showsLater = true
    var saveUnconfirmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            if !saveUnconfirmed {
                Text(showsLater ? .encryptionRotationIfLost : .encryptionRemoveDelay)
                    .font(PaeoniaTypography.bodyEmphasis)
            }
            Text(.encryptionRotationHelp)
            Text(.encryptionRemoveMessage)
            Text(.encryptionRemoveAppleAccountMessage)
            Text(.encryptionRotationCheck)
        }
        .font(PaeoniaTypography.body)
        .foregroundStyle(.paeoniaTextSecondary)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// Someone who deferred a save may still be waiting for their partner.
/// They can return to the same recovery choice before Settings is available.
struct EncryptionDeferredKeyButton: View {
    let model: EncryptionScreenModel
    @State private var showingKey = false

    var body: some View {
        if let device = model.deferredSaveDevice {
            Button {
                showingKey = true
            } label: {
                Label {
                    Text(.encryptionRotationRevisit)
                } icon: {
                    Image(systemName: "key.icloud")
                }
                .frame(maxWidth: .infinity)
                .paeoniaTapTarget()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.paeoniaAccentPrimary)
            .disabled(model.isWorking)
            .accessibilityIdentifier("encryption.rotation.review")
            .sheet(isPresented: $showingKey) {
                PaeoniaScreenFrame {
                    EncryptionRotationStep(model: model, device: device, resumed: true)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("encryption.rotation.resumed")
                        .id(device)
                }
            }
        }
    }
}
