import SwiftUI
import ThinkingOrbsKit

/// The invite code as six tiles with its label and expiry line. VoiceOver reads the
/// tiles as one element that spells the code out.
struct PairingInviteCodeBlock: View {
    let invite: PairingInvite

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(.pairingInviteCodeLabel)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .accessibilityHidden(true)

            let characters = Array(invite.code)
            PairingCodeCellLayout { index in
                if index < characters.count {
                    PairingInviteCodeCharacterTile(
                        character: characters[index],
                        index: index
                    )
                    .id("\(invite.id)-\(index)")
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(.pairingInviteCodeLabel))
            .accessibilityValue(Text(invite.code).speechSpellsOutCharacters())

            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space4) { expiry }
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) { expiry }
            }
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextTertiary)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var expiry: some View {
        Text(.pairingInviteExpiresLabel)
        Text(invite.expiresAt, format: .dateTime.month().day().hour().minute())
            .monospacedDigit()
    }
}

private struct PairingInviteCodeCharacterTile: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var inviteCodeTileHeight: CGFloat = 58
    @State private var isSettled = false

    let character: Character
    let index: Int

    var body: some View {
        Text(String(character))
            .font(.system(.title2, design: .rounded).weight(.bold))
            .monospacedDigit()
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(maxWidth: .infinity)
            .frame(minHeight: inviteCodeTileHeight)
            .paeoniaCardSurface(
                in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous),
                fill: Color.paeoniaBackgroundElevated
            )
            .animation(PaeoniaMotion.entrance(order: index, reduceMotion: reduceMotion)) {
                $0.scaleEffect(isSettled || reduceMotion ? 1 : 0.92)
                    .offset(y: isSettled || reduceMotion ? 0 : PaeoniaSpacing.space8)
                    .opacity(isSettled ? 1 : 0)
            }
            .onAppear { isSettled = true }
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
