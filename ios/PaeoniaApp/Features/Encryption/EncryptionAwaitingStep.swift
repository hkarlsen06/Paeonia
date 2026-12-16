import SwiftUI

/// A scan can start while a typed invitation is still waiting for a reply.
/// Keep the displayed challenge on screen when its signed response arrives.
struct EncryptionConnectionStep: View {
    let model: EncryptionScreenModel
    let signOut: OnboardingStepAction

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSceneCaptured) private var isSceneCaptured
    @State private var guide = PartnerCheckGuide()
    @State private var comparesInstead = false

    private var requiresCheck: Bool {
        if case .verify = model.state.phase { return true }
        return false
    }

    private var waitingChannel: PartnerCheckChannel? {
        guard model.state.canCheckInstead, !comparesInstead, !requiresCheck,
              scenePhase == .active, !isSceneCaptured, !AppLockModel.shared.isLocked else { return nil }
        return model.state.comparison?.guideChannel(settings: false)
    }

    var body: some View {
        Group {
            if let comparison = model.state.comparison,
               requiresCheck || (comparesInstead && model.state.canCheckInstead) {
                EncryptionVerifyStep(
                    model: model, comparison: comparison, signOut: requiresCheck ? signOut : cancel, guide: guide
                )
            } else {
                EncryptionAwaitingStep(model: model, signOut: signOut) { comparesInstead = true }
            }
        }
        .task(id: waitingChannel) {
            if let waitingChannel { await guide.watch(waitingChannel) }
        }
        .onChange(of: guide.suggestion) { _, suggestion in
            if let suggestion, suggestion.channel == waitingChannel { comparesInstead = true }
        }
        .onChange(of: model.state.canCheckInstead) { _, allowed in
            if !allowed { comparesInstead = false }
        }
    }

    private var cancel: OnboardingStepAction {
        OnboardingStepAction(title: .commonCancel, identifier: "encryption.invite.cancel") {
            guide.dismiss()
            comparesInstead = false
        }
    }
}

private struct EncryptionAwaitingStep: View {
    let model: EncryptionScreenModel
    let signOut: OnboardingStepAction
    let compareInstead: () -> Void

    @State private var referenceQR: String?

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
        if model.state.canCheckInstead {
            Button(action: compareInstead) {
                Text(.encryptionInviteWaitManual).paeoniaTapTarget()
            }
            .buttonStyle(.plain)
            .foregroundStyle(.paeoniaAccentPrimary)
            .accessibilityIdentifier("encryption.invite.manual")
        } else if let comparison = model.state.comparison {
            EncryptionChoiceGroup {
                PartnerReferenceCode(comparison: comparison, payload: $referenceQR, coordinate: !automatic)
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
    }
}
