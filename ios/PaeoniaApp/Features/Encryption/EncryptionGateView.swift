import SwiftUI

/// Covers the app while this device can't open the couple's protected things yet:
/// first setup, getting back in on a new device, and the check between partners.
/// The root shows it for every phase except `.ready`.
struct EncryptionGateView: View {
    let access: EncryptionAccess
    let signOut: () async -> Void

    var body: some View {
        Group {
            if access.offersImport {
                EncryptionImportStep(access: access)
            } else {
                EncryptionGateContent(model: EncryptionScreenModel(access: access), signOut: signOut)
            }
        }
        .encryptionIssueBanner(access)
    }
}

/// The gate for a fixed state, so every phase can be previewed.
struct EncryptionGateContent: View {
    let model: EncryptionScreenModel
    let signOut: () async -> Void

    @State private var isConfirmingSignOut = false
    @State private var isSigningOut = false

    var body: some View {
        PaeoniaScreenFrame {
            if let device = model.state.cloudRecoveryOffer {
                EncryptionRotationStep(model: model, device: device)
                    .id(device)
            } else {
                phaseScreen
                    .id(phaseID)
            }
        }
        .alert(Text(.encryptionSignOutConfirmTitle), isPresented: $isConfirmingSignOut) {
            Button(role: .destructive) {
                isSigningOut = true
                Task {
                    await signOut()
                    isSigningOut = false
                }
            } label: {
                Text(.encryptionSignOutButton)
            }
            .accessibilityIdentifier("encryption.signOut.confirm")
            Button(role: .cancel) {} label: {
                Text(.commonCancel)
            }
        } message: {
            Text(.encryptionSignOutConfirmMessage)
        }
    }

    @ViewBuilder
    private var phaseScreen: some View {
        switch model.state.phase {
        case .checking, .ready:
            ProgressView()
                .controlSize(.large)
                .tint(.paeoniaTextSecondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(Text(.encryptionCheckingLabel))
                .accessibilityIdentifier("encryption.checking")
        case .setup:
            EncryptionSetupStep(model: model, signOut: signOutAction)
        case .renewDevices(let archive):
            EncryptionRenewDevicesStep(model: model, reason: .full(archive), signOut: signOutAction)
                .id(archive)
        case .recheckRelationship:
            EncryptionRenewDevicesStep(model: model, reason: .recheck, signOut: signOutAction)
        case .repair(let offer):
            EncryptionStep(
                symbol: "arrow.counterclockwise",
                title: .encryptionRepairTitle,
                message: .encryptionRepairMessage,
                primary: OnboardingStepAction(
                    title: .encryptionRepairButton, isLoading: model.activity == .settingUp,
                    isEnabled: !model.isWorking,
                    identifier: "encryption.repair.confirm"
                ) {
                    model.run(.repair(offer))
                },
                secondary: signOutAction
            ) {
                EncryptionFacts {
                    EncryptionFact(symbol: "photo.on.rectangle", text: .encryptionRepairNote)
                    EncryptionFact(symbol: "person.2", text: .encryptionRepairFactCodes)
                }
            }
        case let .recovery(partnerAvailable):
            EncryptionRecoveryStep(model: model, partnerAvailable: partnerAvailable, signOut: signOutAction)
        case .missingRepairKey(let offer):
            EncryptionRecoveryStep(model: model, partnerAvailable: false, signOut: signOutAction, repair: offer)
                .id(offer.latest)
        case let .request(code, expires, scope):
            EncryptionRequestStep(model: model, code: code, expires: expires, scope: scope, signOut: signOutAction)
        case .waitingForPartner:
            EncryptionWaitingStep(model: model, signOut: signOutAction)
        case .verify:
            if let comparison = model.state.comparison {
                EncryptionVerifyStep(model: model, comparison: comparison, signOut: signOutAction)
                    .id(comparison.scope)
            } else {
                unavailable
            }
        case .awaitingConfirmation:
            EncryptionAwaitingStep(model: model, signOut: signOutAction)
                .id(model.state.verificationScope)
        case .unavailable:
            unavailable
        }
    }

    /// A phase change discards unfinished comparisons and approval codes.
    private var phaseID: String {
        switch model.state.phase {
        case .checking, .ready: "checking"
        case .setup: "setup"
        case .renewDevices: "renew"
        case .repair: "repair"
        case .missingRepairKey: "repairMissing"
        case .recheckRelationship: "recheck"
        case .recovery: "recovery"
        case .request: "request"
        case .waitingForPartner: "waiting"
        case .verify: "verify"
        case .awaitingConfirmation: "awaiting"
        case .unavailable: "unavailable"
        }
    }

    private var signOutAction: OnboardingStepAction {
        OnboardingStepAction(
            title: .encryptionSignOutButton,
            isLoading: isSigningOut,
            isEnabled: !model.isWorking,
            identifier: "encryption.signOut"
        ) {
            isConfirmingSignOut = true
        }
    }

    private var unavailable: some View {
        PaeoniaScreenScroll {
            PaeoniaLoadFailureView(
                failure: .other,
                offlineMessage: .commonOfflineMessage,
                failedMessage: .encryptionUnavailableMessage
            ) {
                VStack(spacing: PaeoniaSpacing.space8) {
                    Button {
                        model.run(.refresh)
                    } label: {
                        Text(.commonTryAgain)
                    }
                    .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: model.activity == .refreshing))
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("encryption.unavailable.retry")

                    Button {
                        isConfirmingSignOut = true
                    } label: {
                        Text(.encryptionSignOutButton)
                    }
                    .buttonStyle(PaeoniaQuietButtonStyle(isLoading: isSigningOut))
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("encryption.signOut")
                }
            }
        }
    }
}

#if DEBUG
private func previewGate(_ phase: EncryptionAccessState.Phase, requests: Bool = false) -> some View {
    var state = EncryptionAccessState()
    state.phase = phase
    state.comparison = DeveloperEncryptionFixture.pair.comparison
    if requests {
        state.requests = [.init(id: UUID(), scope: .personal, expires: .now.addingTimeInterval(600))]
    }
    return EncryptionGateContent(model: EncryptionScreenModel(state: state), signOut: {})
        .environment(PaeoniaBannerCenter())
        .preferredColorScheme(.dark)
}

private let previewCode = "A1B2C3D4E5F60718293A4B5C6D7E8F90"

#Preview("Setup") { previewGate(.setup) }
#Preview("Recovery") { previewGate(.recovery(partnerAvailable: true)) }
#Preview("Request") {
    previewGate(.request(code: previewCode, expires: .now.addingTimeInterval(600), scope: .released))
}
#Preview("Waiting") { previewGate(.waitingForPartner, requests: true) }
#Preview("Verify") { previewGate(.verify(code: previewCode), requests: true) }
#Preview("Awaiting") { previewGate(.awaitingConfirmation(code: previewCode)) }
#Preview("Unavailable") { previewGate(.unavailable) }
#endif
