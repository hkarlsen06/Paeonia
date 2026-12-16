import SwiftUI

#if DEBUG
extension EnvironmentValues {
    @Entry var invitationSampleScan: String?
}
#endif

/// Reading an invitation only opens its preview. Joining is a separate action.
struct InvitationScanner: View {
    let title: LocalizedStringResource
    let guide: LocalizedStringResource
    let invalid: LocalizedStringResource
    let onEnterCode: @MainActor () -> Void
    let onScan: @MainActor (String) async -> Bool

    private typealias Session = EncryptionPairQRSession<EncryptionPairCamera>
    @State private var session: Session?
    @State private var checking: Task<Void, Never>?
    @State private var rejected = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.encryptionCameraEnabled) private var cameraEnabled
    @AccessibilityFocusState private var readsProblem: Bool
    #if DEBUG
    @Environment(\.invitationSampleScan) private var sampleScan
    #endif

    private var scene: ScenePhase {
        AppLockModel.shared.isLocked ? .background : scenePhase
    }

    var body: some View {
        NavigationStack {
            PaeoniaScreenScroll {
                VStack(spacing: PaeoniaSpacing.sectionSpacing) {
                    scanner
                    if checking == nil {
                        Button {
                            onEnterCode()
                            dismiss()
                        } label: { Text(.pairingInviteQrEnter) }
                        .buttonStyle(PaeoniaSecondaryButtonStyle())
                        .accessibilityIdentifier("pairing.invite.qr.enter")
                    }
                }
                .multilineTextAlignment(.center)
                .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
                .contentMargins(for: .container, edges: .horizontal)
            }
            .paeoniaScreenBackground()
            .navigationTitle(Text(title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose { dismiss() }
                        .accessibilityIdentifier("pairing.invite.qr.close")
                }
            }
        }
        .onChange(of: scene) { _, phase in
            session?.sceneChanged(to: phase)
            if phase == .background || session?.isClosed == true && checking == nil && !rejected {
                dismiss()
            }
        }
        .onChange(of: scene, initial: true) { _, phase in
            if phase == .active, session == nil { prepareCamera() }
        }
        .task(id: session?.id) {
            guard let session else { return }
            await session.requestCamera()
        }
        .onDisappear {
            checking?.cancel()
            checking = nil
            session?.close()
            session = nil
        }
    }

    @ViewBuilder private var scanner: some View {
        if let problem {
            Text(problem)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused($readsProblem)
                .onAppear { readsProblem = true }
                .accessibilityIdentifier("pairing.invite.qr.problem")
            if rejected || session?.canRetry == true {
                Button(action: prepareCamera) { Text(.commonTryAgain) }
                    .buttonStyle(PaeoniaPrimaryButtonStyle())
                    .accessibilityIdentifier("pairing.invite.qr.retry")
            }
        } else if let camera = session?.camera.controller, scene == .active {
            EncryptionPairCameraPreview(controller: camera)
                .aspectRatio(1, contentMode: .fit)
                .clipShape(.rect(cornerRadius: PaeoniaRadius.radius20))
                .allowsHitTesting(false)
                .accessibilityIgnoresInvertColors()
                .accessibilityHidden(true)
                .privacySensitive()
            Text(guide).foregroundStyle(.paeoniaTextSecondary)
        } else {
            ProgressView()
                .accessibilityLabel(Text(.commonLoading))
                .task(id: session?.isPreparing) {
                    if session?.isPreparing == true { session?.start() }
                }
        }
    }

    private var problem: LocalizedStringResource? {
        if rejected { return invalid }
        guard let session, case .problem(let failure) = session.phase else { return nil }
        return switch failure {
        case .denied: .pairingInviteQrDenied
        case .unavailable: .pairingInviteQrUnavailable
        case .invalid, .ownCode: invalid
        }
    }

    private func prepareCamera() {
        guard scene == .active else { return }
        session?.close()
        rejected = false
        let camera = EncryptionPairCamera(enabled: cameraEnabled)
        #if DEBUG
        camera.samplePayload = sampleScan
        #endif
        let attempt = Session(camera: camera, onInvitation: check)
        session = attempt
        attempt.sceneChanged(to: scene)
    }

    private func check(_ value: String) {
        guard checking == nil, scene == .active else { return }
        checking = Task {
            guard !Task.isCancelled else { return }
            guard scene == .active else {
                dismiss()
                return
            }
            let accepted = await onScan(value)
            guard !Task.isCancelled else { return }
            checking = nil
            if accepted { dismiss() } else { rejected = true }
        }
    }
}
