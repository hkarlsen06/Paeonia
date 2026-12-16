import SwiftUI

/// Automatic invitation checks don't display a code. A private invitation
/// recipient has already authenticated the sender, so only the sender can
/// switch to a direct check if the other device can't finish automatically.
struct EncryptionAwaitingStep: View {
    let model: EncryptionScreenModel
    let signOut: OnboardingStepAction

    @State private var referenceQR: String?
    @State private var comparesInstead = false

    private var automatic: Bool { model.state.automaticCheck == .invitation }

    private var copy: (title: LocalizedStringResource, message: LocalizedStringResource) {
        if model.state.scannedHere { return (.encryptionSettingsMatchTitle, .encryptionCompareWaitMessage) }
        return switch model.state.automaticCheck {
        case .invitation: (.encryptionInviteWaitTitle, .encryptionInviteWaitMessage)
        case .continuity: (.encryptionContinuityTitle, .encryptionContinuityMessage)
        case nil: (.encryptionAwaitingTitle, .encryptionAwaitingMessage)
        }
    }

    @ViewBuilder
    private var fallback: some View {
        if model.state.waitingForInviteProposal {
            Button { comparesInstead = true } label: {
                Text(.encryptionInviteWaitManual).paeoniaTapTarget()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.paeoniaAccentPrimary)
            .accessibilityIdentifier("encryption.invite.manual")
        } else if let comparison = model.state.comparison {
            EncryptionChoiceGroup {
                PartnerReferenceCode(comparison: comparison, payload: $referenceQR)
            }
        }
    }

    var body: some View {
        EncryptionStep(
            symbol: automatic ? "person.2.fill" : "checkmark",
            tone: automatic ? .neutral : .checked,
            title: copy.title,
            message: copy.message,
            primary: model.needsConnection || model.state.automaticCheck != nil ? OnboardingStepAction(
                title: .encryptionWaitingCheckButton,
                isLoading: model.activity == .refreshing, isEnabled: !model.isWorking,
                identifier: "encryption.awaiting.refresh"
            ) { model.run(.refresh) } : nil,
            primaryContext: model.needsConnection ? .encryptionAwaitingUnavailable : copy.message,
            secondary: signOut,
            inlineActions: model.deferredSaveDevice != nil || referenceQR != nil
        ) {
            if model.needsConnection {
                Text(.encryptionAwaitingUnavailable)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .accessibilityIdentifier("encryption.awaiting.offline")
            }
            if automatic {
                EncryptionDisclosure(title: .encryptionInviteHelp, identifier: "encryption.invite.help") {
                    fallback
                }
            } else {
                fallback
            }
            EncryptionRequestCards(model: model)
            EncryptionDeferredKeyButton(model: model)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(automatic ? "encryption.invite.waiting" : "encryption.awaiting")
        .sheet(isPresented: $comparesInstead) {
            PaeoniaScreenFrame {
                if let comparison = model.state.comparison {
                    EncryptionVerifyStep(
                        model: model, comparison: comparison,
                        signOut: OnboardingStepAction(title: .commonCancel, identifier: "encryption.invite.cancel") {
                            comparesInstead = false
                        }
                    )
                }
            }
        }
        .onChange(of: model.state.waitingForInviteProposal) { _, waiting in
            if !waiting { comparesInstead = false }
        }
    }
}
