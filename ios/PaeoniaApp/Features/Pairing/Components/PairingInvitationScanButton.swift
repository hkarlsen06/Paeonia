import SwiftUI

/// Preserve the private reference while checking only the public code. A successful
/// scan goes to the same sign-in or consent screen as a pasted invitation.
struct PairingInvitationScanButton: View {
    let submission: PairingCodeSubmission
    let onEnterCode: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    #if DEBUG
    @Environment(\.invitationSampleScan) private var sampleScan
    #endif
    @State private var isScanning = false
    @State private var destination: Destination?

    private enum Destination {
        case enterCode
        case received(PendingJoinInvite)
    }

    var body: some View {
        Button {
            isScanning = true
        } label: {
            Label(.pairingInviteQrScan, systemImage: "qrcode.viewfinder")
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .sheet(isPresented: $isScanning, onDismiss: finishScan) {
            InvitationScanner(
                title: .pairingInviteQrScan, guide: .pairingInviteQrScanGuide, invalid: .pairingInviteQrInvalid,
                onEnterCode: { destination = .enterCode },
                onScan: { await checkScan($0) }
            )
            .paeoniaBanner(bannerCenter)
            .presentationBackground(.paeoniaBackgroundPrimary)
        }
    }

    private func capture(_ text: String) -> PendingJoinInvite? {
        #if DEBUG
        if let sampleScan {
            return PendingJoinInvite.scanned(text) { _ in sampleScan == text ? PairingInvitationSample.reference : nil }
        }
        #endif
        return PendingJoinInvite.scanned(text)
    }

    private func checkScan(_ text: String) async -> Bool {
        guard isScanning, !Task.isCancelled, let invite = capture(text) else { return false }
        guard await submission.check?(invite.code) ?? true,
              !Task.isCancelled, isScanning, scenePhase == .active, !AppLockModel.shared.isLocked else {
            invite.discard()
            return false
        }
        destination = .received(invite)
        return true
    }

    private func finishScan() {
        guard let destination else { return }
        self.destination = nil
        guard scenePhase == .active, !AppLockModel.shared.isLocked else {
            if case let .received(invite) = destination { invite.discard() }
            return
        }
        switch destination {
        case .enterCode: onEnterCode()
        case let .received(invite): submission.accept(invite)
        }
    }
}
