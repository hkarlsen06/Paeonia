import SwiftUI

/// The QR and the share sheet both read the same private invitation.
enum PairingInviteShare {
    case preparing
    case ready(URL?)
    case failed

    var usesPublicCode: Bool {
        if case .ready(nil) = self { return true }
        return false
    }

    var privateURL: URL? {
        guard case let .ready(url) = self else { return nil }
        return url
    }
}

struct PairingInviteActionCluster: View {
    let invite: PairingInvite
    let share: PairingInviteShare
    let shareMessage: LocalizedStringResource
    let isBusy: Bool
    let submission: PairingCodeSubmission
    /// Runs when the share sheet opens. Whether anything was sent, nobody can tell.
    let onShare: () -> Void
    let onRetry: () -> Void
    let onEnterCode: () -> Void

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            shareButton

            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space8) { joinOptions }
                VStack(spacing: PaeoniaSpacing.space8) { joinOptions }
            }
        }
        .disabled(isBusy)
    }

    @ViewBuilder private var joinOptions: some View {
        PairingInvitationScanButton(submission: submission, onEnterCode: onEnterCode)
            .accessibilityIdentifier("pairing.invite.scanQR")

        Button(.pairingInviteQrType, systemImage: "keyboard", action: onEnterCode)
            .buttonStyle(PaeoniaQuietButtonStyle())
            .accessibilityIdentifier("pairing.enterCode")
    }

    private var shareButton: some View {
        Group {
            switch share {
            case let .ready(.some(url)):
                ShareLink(
                    item: Self.message(shareMessage, url: url),
                    subject: Text(.pairingInviteShareSubject),
                    preview: SharePreview(Text(.pairingInviteShareSubject))
                ) { shareLabel }
                    .buttonStyle(PairingInviteShareStyle(onTap: onShare))
            case .ready(nil):
                ShareLink(
                    item: invite.joinURL, subject: Text(.pairingInviteShareSubject), message: Text(shareMessage)
                ) { shareLabel }
                    .buttonStyle(PairingInviteShareStyle(onTap: onShare))
            case .preparing:
                Button(action: onRetry) { shareLabel }.disabled(true)
            case .failed:
                Button(action: onRetry) { Text(.pairingInviteRetryButton) }
            }
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .accessibilityIdentifier("pairing.share")
    }

    private var shareLabel: some View {
        Label {
            Text(.pairingInviteShareButton)
        } icon: {
            Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
        }
    }

    /// Some destinations drop the optional ShareLink message. Send the complete
    /// invitation as one text item so it can also be pasted after installation.
    static func message(_ greeting: LocalizedStringResource, url: URL) -> String {
        [
            String(localized: greeting), url.absoluteString,
            String(localized: .pairingInviteSharePrivateInstructions),
            "https://apps.apple.com/app/id6779833892"
        ].joined(separator: "\n")
    }
}

/// The primary button for a `ShareLink`, which has no other way to say that it was tapped.
private struct PairingInviteShareStyle: PrimitiveButtonStyle {
    let onTap: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        Button {
            onTap()
            configuration.trigger()
        } label: {
            configuration.label
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
    }
}
