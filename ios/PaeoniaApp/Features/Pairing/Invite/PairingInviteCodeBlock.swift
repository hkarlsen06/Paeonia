import SwiftUI
import ThinkingOrbsKit

/// Keep the QR prominent beside the two code groups. When the type needs
/// more room, the same controls move below it in reading order.
struct PairingInviteCodeBlock: View {
    let invite: PairingInvite
    let share: PairingInviteShare
    let ownerID: String?
    let shielded: Bool
    let didCopyCode: Bool
    let onCopy: (String) -> Void
    let onNewCode: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if DEBUG
    @Environment(\.invitationSampleScan) private var sampleScan
    #endif
    @State private var prepared: (source: Source, value: TypedInvitation.Code?)?
    @State private var retry = 0

    private var privateURL: URL? { shielded ? nil : share.privateURL }

    /// No credential or QR payload goes in a task identifier.
    private struct Source: Equatable {
        let invite: UUID
        let owner: String
        let device: UUID?
        let retry: Int
    }

    private var source: Source? {
        guard !shielded, privateURL != nil, let ownerID else { return nil }
        let device = EncryptionAccess.shared.activeIdentity?.deviceID
        return Source(invite: invite.id, owner: ownerID, device: device, retry: retry)
    }

    private var printed: String? {
        guard !shielded else { return nil }
        guard let source else { return share.usesPublicCode ? invite.code : nil }
        return prepared?.source == source ? prepared?.value?.display : nil
    }

    /// QR sides beside the code. Small enough to leave the first question on a short
    /// phone, large enough to scan from across a table. The smaller one is for narrow
    /// windows.
    private static let besideQRSide: CGFloat = 184
    private static let narrowBesideQRSide: CGFloat = 152
    private static let besideSpacing = PaeoniaSpacing.space24

    var body: some View {
        Group {
            if let privateURL {
                ViewThatFits(in: .horizontal) {
                    besideQR(privateURL, side: Self.besideQRSide)
                    besideQR(privateURL, side: Self.narrowBesideQRSide)
                    underQR(privateURL)
                }
            } else {
                centeredCode
            }
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .labelStyle(.iconOnly)
        .frame(maxWidth: .infinity)
        .task(id: source) { await loadCode() }
    }

    private func loadCode() async {
        guard let source else {
            prepared = nil
            return
        }
        #if DEBUG
        if sampleScan != nil {
            prepared = (source, try? TypedInvitation.Code("J4B8FT9V2WAN"))
            return
        }
        #endif
        let value = try? await PrivatePairingInvites.typedCode(for: invite, ownerID: source.owner)
        guard !Task.isCancelled, source == self.source else { return }
        prepared = (source, value)
    }

    private func qr(_ url: URL) -> some View {
        InvitationQRDisplay(value: url.absoluteString, label: .pairingInviteQrTitle, failure: .pairingInviteQrFailed)
    }

    private func besideQR(_ url: URL, side: CGFloat) -> some View {
        HStack(spacing: Self.besideSpacing) {
            qr(url)
                .frame(width: side, height: side)

            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                code
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) { expiry }
                    .modifier(ExpiryStyle())
                HStack(spacing: PaeoniaSpacing.space4) {
                    copyButton
                    newCodeButton
                }
                // Line the glyphs up with the text above, not the buttons' padding.
                .padding(.leading, -PaeoniaSpacing.space12)
            }
            .fixedSize()
        }
    }

    private func underQR(_ url: URL) -> some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            qr(url)
                .padding(.bottom, dynamicTypeSize.isAccessibilitySize ? PaeoniaSpacing.space24 : PaeoniaSpacing.space4)
            centeredCode
        }
    }

    /// Older clients still issue one group. A longer code is easiest to
    /// read as the same two rows shown in the entry sheet.
    private var centeredCode: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space12) {
                    newCodeButton
                    code
                    copyButton
                }
                VStack(spacing: PaeoniaSpacing.space4) {
                    code
                    HStack(spacing: PaeoniaSpacing.space16) {
                        newCodeButton
                        copyButton
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space4) { expiry }
                VStack(spacing: PaeoniaSpacing.space2) { expiry }
            }
            .modifier(ExpiryStyle())
        }
    }

    @ViewBuilder private var code: some View {
        if let printed {
            Text(verbatim: printed.replacingOccurrences(of: " ", with: "\n"))
                .font(PaeoniaTypography.title.monospaced())
                .tracking(PaeoniaSpacing.space2)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .privacySensitive()
                .accessibilityLabel(Text(.pairingInviteCodeLabel))
                .accessibilityValue(Text(verbatim: printed).speechSpellsOutCharacters())
                .accessibilityIdentifier("pairing.invite.code")
        } else if let source, prepared?.source == source {
            Button(.commonTryAgain) { retry += 1 }
                .accessibilityIdentifier("pairing.invite.retryCode")
        } else {
            Text(verbatim: "000000\n000000")
                .font(PaeoniaTypography.title.monospaced())
                .tracking(PaeoniaSpacing.space2)
                .redacted(reason: .placeholder)
                .accessibilityHidden(true)
        }
    }

    private var copyButton: some View {
        Button {
            if let printed { onCopy(printed) }
        } label: {
            Label(
                didCopyCode ? .pairingInviteCopiedButton : .pairingInviteCopyButton,
                systemImage: didCopyCode ? "checkmark.circle.fill" : "doc.on.doc"
            )
            .contentTransition(.symbolEffect(.replace))
        }
        .animation(PaeoniaMotion.stateChange, value: didCopyCode)
        .disabled(printed == nil)
        .accessibilityIdentifier("pairing.invite.copy")
    }

    private var newCodeButton: some View {
        Button(.pairingInviteNewCodeButton, systemImage: "arrow.clockwise", action: onNewCode)
            .accessibilityIdentifier("pairing.invite.newCode")
    }

    @ViewBuilder private var expiry: some View {
        Text(.pairingInviteExpiresLabel)
        Text(invite.expiresAt, format: .dateTime.month().day().hour().minute())
            .monospacedDigit()
    }
}

private struct ExpiryStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextTertiary)
            .accessibilityElement(children: .combine)
    }
}

/// A quiet line under the code. The app moves on by itself when the partner joins, so
/// there is nothing to tap. With notifications allowed it promises a notification
/// instead. A web of dots slowly links up next to it, and holds still with Reduce Motion on.
struct PairingInviteWaitingLine: View {
    var notifiesOnJoin = false

    var body: some View {
        // The web's dots stop short of its frame, so a small gap reads as a normal one.
        HStack(spacing: PaeoniaSpacing.space8) {
            // The kit draws grey dots, so the accent tints them. Its label is English
            // only, and the text next to it says what is happening.
            ThinkingOrb(state: .connecting, theme: .dark, displaySize: 40)
                .colorMultiply(PaeoniaPalette.petalLight)
                .accessibilityHidden(true)

            Text(notifiesOnJoin ? .pairingInviteWaitingNotified : .pairingInviteWaitingStatus)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .animation(PaeoniaMotion.stateChange, value: notifiesOnJoin)
        }
    }
}
