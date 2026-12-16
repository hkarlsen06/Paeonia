import SwiftUI
import ThinkingOrbsKit

/// The private QR stays separate from the six characters a person can select or copy.
struct PairingInviteCodeBlock: View {
    let invite: PairingInvite
    let privateURL: URL?
    let didCopyCode: Bool
    let onCopy: () -> Void
    let onNewCode: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            if let privateURL {
                InvitationQRDisplay(
                    value: privateURL.absoluteString, label: .pairingInviteQrTitle, failure: .pairingInviteQrFailed
                )
                .padding(.bottom, dynamicTypeSize.isAccessibilitySize ? PaeoniaSpacing.space24 : PaeoniaSpacing.space4)
            }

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
            .buttonStyle(PaeoniaQuietButtonStyle())
            .labelStyle(.iconOnly)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space4) { expiry }
                VStack(spacing: PaeoniaSpacing.space2) { expiry }
            }
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextTertiary)
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity)
    }

    private var code: some View {
        Text(verbatim: invite.code)
            .font(PaeoniaTypography.title.monospaced())
            .tracking(PaeoniaSpacing.space2)
            .foregroundStyle(.paeoniaTextPrimary)
            .textSelection(.enabled)
            .accessibilityLabel(Text(.pairingInviteCodeLabel))
            .accessibilityValue(Text(invite.code).speechSpellsOutCharacters())
            .accessibilityIdentifier("pairing.invite.code")
    }

    private var copyButton: some View {
        Button(action: onCopy) {
            Label(
                didCopyCode ? .pairingInviteCopiedButton : .pairingInviteCopyButton,
                systemImage: didCopyCode ? "checkmark.circle.fill" : "doc.on.doc"
            )
            .contentTransition(.symbolEffect(.replace))
        }
        .animation(PaeoniaMotion.stateChange, value: didCopyCode)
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
