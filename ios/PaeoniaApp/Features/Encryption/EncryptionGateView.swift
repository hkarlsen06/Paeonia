import SwiftUI

/// Covers the app while this device can't open the couple's protected things yet:
/// first setup, getting back in on a new device, and the check between partners.
/// The root shows it for every phase except `.ready`, and for a ready check whose keys
/// a privacy purge locked.
struct EncryptionGateView: View {
    let access: EncryptionAccess
    var deleteAccount: (() -> Void)?
    let signOut: () async -> Void

    var body: some View {
        EncryptionGateContent(
            model: EncryptionScreenModel(access: access), deleteAccount: deleteAccount, signOut: signOut
        )
        .encryptionIssueBanner(access)
        .onChange(of: access.state.phase == .ready && !access.isWorking, initial: true) { _, idle in
            // Outside the view's task, so the check survives the gate closing when it succeeds.
            if idle { Task { await access.reopenIfLocked() } }
        }
    }
}

/// The gate for a fixed state, so every phase can be previewed.
struct EncryptionGateContent: View {
    let model: EncryptionScreenModel
    /// Offered where the check cannot go on, so nobody is held there with only Sign out.
    var deleteAccount: (() -> Void)?
    let signOut: () async -> Void

    @State private var isConfirmingSignOut = false
    @State private var isConfirmingDelete = false
    @State private var isSigningOut = false
    @State private var checkStalled = false

    /// A check normally ends in a few seconds. Past this, the person gets Try again and
    /// Sign out instead of a spinner, even if a stuck check never returns.
    static let checkLimit: Duration = .seconds(15)

    var body: some View {
        ZStack {
            if showsSpinner && !checkStalled {
                LaunchScreenCanvas(isFading: false, onFaded: {})
                    .ignoresSafeArea()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(.encryptionCheckingLabel))
                    .accessibilityIdentifier("encryption.checking")
                    .preference(key: LaunchScreenPending.self, value: true)
            } else {
                PaeoniaScreenFrame {
                    if let device = model.state.cloudRecoveryOffer {
                        EncryptionRotationStep(model: model, device: device)
                            .id(device)
                    } else {
                        phaseScreen
                            .id(phaseID)
                    }
                }
            }
        }
        .task(id: showsSpinner) {
            checkStalled = false
            guard showsSpinner else { return }
            do { try await Task.sleep(for: Self.checkLimit) } catch { return }
            checkStalled = true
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
            unavailable(stalled: true)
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
        case .verify, .awaitingConfirmation:
            if case .verify = model.state.phase, model.state.comparison == nil {
                unavailable()
            } else {
                EncryptionConnectionStep(model: model, signOut: signOutAction)
                    .id(model.state.verificationScope)
            }
        case .unavailable:
            unavailable()
        }
    }

    private var showsSpinner: Bool {
        model.state.cloudRecoveryOffer == nil && phaseID == "checking"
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
        case .verify, .awaitingConfirmation: "connection"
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

    /// A stalled check keeps Sign out available while the check still runs.
    private func unavailable(stalled: Bool = false) -> some View {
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
                    .buttonStyle(PaeoniaPrimaryButtonStyle(
                        isLoading: model.activity == .refreshing || (stalled && model.isWorking)
                    ))
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("encryption.unavailable.retry")

                    SupportCodeButton()
                        .buttonStyle(PaeoniaQuietButtonStyle())

                    Button {
                        isConfirmingSignOut = true
                    } label: {
                        Text(.encryptionSignOutButton)
                    }
                    .buttonStyle(PaeoniaQuietButtonStyle(isLoading: isSigningOut))
                    .disabled(model.isWorking && !stalled)
                    .accessibilityIdentifier("encryption.signOut")

                    deleteAccountButton
                }
            }
        }
    }

    /// Deleting the account needs no keys, so it stays offered while the check can't finish.
    @ViewBuilder private var deleteAccountButton: some View {
        if let deleteAccount {
            Button {
                isConfirmingDelete = true
            } label: {
                Text(.authDeleteAccountButton)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
            .disabled(isSigningOut)
            .accessibilityIdentifier("encryption.deleteAccount")
            .deleteAccountConfirmation(isPresented: $isConfirmingDelete, onDeleteAccount: deleteAccount)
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
