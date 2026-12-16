import SwiftUI

/// The buttons pinned to the bottom of the invite screen. Share is the main action.
/// Copy, new code, and "have a code" are quiet text buttons that still get full-size
/// tap targets.
struct PairingInviteActionCluster: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var share = Share.preparing

    let invite: PairingInvite
    let ownerID: String?
    /// The line the share sheet sends with the link (`InviterFirstDayModel.shareMessage`).
    let shareMessage: LocalizedStringResource
    let didCopyCode: Bool
    let isBusy: Bool
    let onCopy: () -> Void
    let onNewCode: () -> Void
    let onEnterCode: () -> Void

    private var quietRowLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            shareButton

            quietRowLayout {
                quietButton(
                    title: didCopyCode ? .pairingInviteCopiedButton : .pairingInviteCopyButton,
                    systemImage: didCopyCode ? "checkmark.circle.fill" : "doc.on.doc.fill",
                    action: onCopy
                )

                quietButton(
                    title: .pairingInviteNewCodeButton,
                    systemImage: "arrow.clockwise",
                    action: onNewCode
                )
            }

            enterCodeButton
        }
        .animation(PaeoniaMotion.stateChange, value: didCopyCode)
    }

    private enum Share {
        case preparing
        case ready(URL?)
        case failed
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
            case .ready(nil):
                ShareLink(
                    item: invite.joinURL, subject: Text(.pairingInviteShareSubject), message: Text(shareMessage)
                ) { shareLabel }
            case .preparing:
                Button(action: prepareShare) { shareLabel }.disabled(true)
            case .failed:
                Button(action: prepareShare) { Text(.pairingInviteRetryButton) }
            }
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .disabled(isBusy)
        .accessibilityIdentifier("pairing.share")
        .onAppear {
            if case .preparing = share { prepareShare() }
        }
    }

    private var shareLabel: some View {
        Label {
            Text(.pairingInviteShareButton)
        } icon: {
            Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
        }
    }

    private func prepareShare() {
        guard let ownerID else { return }
        do {
            share = .ready(try PrivatePairingInvites.shareURL(for: invite, ownerID: ownerID))
            bannerCenter.dismiss(for: .pairingShare)
        } catch {
            share = .failed
            bannerCenter.show(.error(message: String(localized: .commonActionFailedMessage)), for: .pairingShare)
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

    private func quietButton(
        title: LocalizedStringResource,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label {
                Text(title)
                    .contentTransition(.opacity)
            } icon: {
                Image(systemName: systemImage)
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .disabled(isBusy)
    }

    private var enterCodeButton: some View {
        Button(action: onEnterCode) {
            Text(.pairingInviteJoinButton)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .disabled(isBusy)
        .accessibilityIdentifier("pairing.enterCode")
    }
}
