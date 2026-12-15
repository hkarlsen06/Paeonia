import SwiftUI

struct EncryptionRecoveryStep: View {
    let model: EncryptionScreenModel
    let partnerAvailable: Bool
    let signOut: OnboardingStepAction
    var repair: EncryptionAccessState.Repair?

    private enum Page {
        case check, choices, startOver
        case earlierKey(EncryptionAccessState.EarlierKey)
    }

    @State private var page: Page = .check
    @State private var isConfirmingPartner = false
    @State private var isConfirmingStartOver = false

    private var displaced: Bool { repair == nil && model.state.keyWasReplaced }

    private var title: LocalizedStringResource {
        if repair != nil { return .encryptionRepairMissingTitle }
        return displaced ? .encryptionRecoveryDisplacedTitle : .encryptionRecoveryTitle
    }

    private var message: LocalizedStringResource {
        if repair != nil { return .encryptionRepairMissingMessage }
        return displaced ? .encryptionRecoveryDisplacedDetail : .encryptionRecoveryMessage
    }

    var body: some View {
        Group {
            switch page {
            case .check: check
            case .choices: choices
            case .startOver: startOver
            case .earlierKey(let offer): earlierKey(offer)
            }
        }
        .onChange(of: model.state) {
            // Another device can change the key while this person reviews a recovery option.
            page = .check
            isConfirmingPartner = false
            isConfirmingStartOver = false
        }
    }

    private var check: some View {
        EncryptionStep(
            symbol: displaced ? "exclamationmark.shield" : "key.icloud",
            tone: displaced ? .attention : .neutral,
            title: title,
            message: message,
            primary: OnboardingStepAction(
                title: repair == nil ? .encryptionRecoveryCloudButton : .commonTryAgain,
                isLoading: model.activity == .refreshing, isEnabled: !model.isWorking,
                identifier: "encryption.recovery.refresh"
            ) { model.run(.refresh) },
            secondary: signOut
        ) {
            if repair == nil {
                Button { page = .choices } label: {
                    Text(.encryptionRecoveryOtherWays)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaAccentPrimary)
                        .paeoniaTapTarget()
                }
                .buttonStyle(.plain)
                .disabled(model.isWorking)
                .accessibilityIdentifier("encryption.recovery.otherWays")
            } else {
                startOverOption
            }
        }
    }

    private var choices: some View {
        EncryptionStep(
            progress: .init(.recovery, .first),
            symbol: "key",
            title: .encryptionRecoveryOtherWaysHeader,
            secondary: back(to: .check)
        ) {
            EncryptionChoiceGroup {
                EncryptionChoiceRow(title: .encryptionRecoveryDeviceTitle, detail: .encryptionRecoveryDeviceDetail) {
                    model.run(.request(.personal))
                }
                .accessibilityIdentifier("encryption.recovery.device")

                if partnerAvailable {
                    Divider().padding(.leading, PaeoniaSpacing.space16)
                    partnerOption
                }
                if let offer = model.state.earlierKey {
                    Divider().padding(.leading, PaeoniaSpacing.space16)
                    EncryptionChoiceRow(
                        title: .encryptionRecoveryEarlierTitle, detail: .encryptionRecoveryEarlierDetail
                    ) { page = .earlierKey(offer) }
                    .accessibilityIdentifier("encryption.recovery.earlierKey")
                }
            }
            .disabled(model.isWorking)
            if model.state.earlierKey == nil {
                startOverOption
            }
        }
    }

    private var partnerOption: some View {
        EncryptionChoiceRow(
            title: .encryptionRecoveryPartnerTitle,
            detail: .encryptionRecoveryPartnerDetail
        ) { isConfirmingPartner = true }
        .accessibilityIdentifier("encryption.recovery.partner")
        .alert(Text(.encryptionRecoveryPartnerConfirmTitle), isPresented: $isConfirmingPartner) {
            Button(role: .destructive) {
                model.run(.request(.released))
            } label: {
                Text(.encryptionRecoveryPartnerConfirmButton)
            }
            .accessibilityIdentifier("encryption.recovery.partner.confirm")
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
        } message: {
            Text(.encryptionRecoveryPartnerConfirmMessage)
        }
    }

    private var startOverOption: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(.encryptionStartOverHint)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Button { page = .startOver } label: {
                Text(.encryptionStartOverButton)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaDestructive)
                    .paeoniaTapTarget()
            }
            .buttonStyle(.plain)
            .disabled(model.isWorking)
            .accessibilityIdentifier("encryption.startOver")
        }
    }

    private var startOver: some View {
        EncryptionStep(
            progress: repair == nil ? .init(.recovery, .last) : nil,
            symbol: "exclamationmark.lock",
            tone: .attention,
            title: .encryptionStartOverReviewTitle,
            message: .encryptionStartOverReviewMessage,
            primary: OnboardingStepAction(
                title: .encryptionStartOverButton, isLoading: model.activity == .startingOver,
                isEnabled: !model.isWorking, identifier: "encryption.startOver.review"
            ) { isConfirmingStartOver = true },
            secondary: back(to: repair == nil ? .choices : .check)
        ) {
            EncryptionFacts {
                EncryptionFact(symbol: "icloud.slash", text: .encryptionRenewFactLocalKey)
                EncryptionFact(symbol: "person.2", text: .encryptionStartOverCodes)
            }
        }
        .alert(Text(.encryptionStartOverConfirmTitle), isPresented: $isConfirmingStartOver) {
            Button(role: .destructive) {
                model.run(repair.map(EncryptionAction.replaceDuringRepair) ?? .startOver)
            } label: {
                Text(.encryptionStartOverConfirmButton)
            }
            .accessibilityIdentifier("encryption.startOver.confirm")
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
            .accessibilityIdentifier("encryption.startOver.cancel")
        } message: {
            Text(.encryptionStartOverConfirmMessage)
        }
    }

    private func earlierKey(_ offer: EncryptionAccessState.EarlierKey) -> some View {
        EncryptionStep(
            progress: .init(.recovery, .last),
            symbol: "key.horizontal",
            tone: offer.method == .replace ? .attention : .neutral,
            title: .encryptionRecoveryEarlierTitle,
            message: offer.method == .replace ? .encryptionRecoveryEarlierWarning : nil,
            secondary: back(to: .choices)
        ) {
            EncryptionEarlierKeyView(offer: offer, model: model)
        }
    }

    private func back(to destination: Page) -> OnboardingStepAction {
        OnboardingStepAction(
            title: .commonBack, isEnabled: !model.isWorking, identifier: "encryption.recovery.back"
        ) { page = destination }
    }
}
