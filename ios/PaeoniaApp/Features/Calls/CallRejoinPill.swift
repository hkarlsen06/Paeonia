import SwiftUI

/// The rejoin pill at the top of the screen, under the status bar and the Dynamic Island, as wide as
/// the ring pill there.
struct CallRejoinLayer: View {
    let model: CallOverlayModel

    var body: some View {
        VStack(spacing: 0) {
            CallRejoinPill(participants: model.participants)
                .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
                // The window passes every touch outside this frame to the app underneath.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.rejoinFrame = $0 }
            Spacer(minLength: 0)
        }
        .padding(.top, PaeoniaSpacing.space8)
        .contentMargins(for: .container, edges: .horizontal)
    }
}

/// A call this person is still in while no call runs in the app, such as after iOS closed the app
/// during it and the partner's phone waits for it to come back (`CallCenter.callToRejoin`). Rejoin
/// takes the call up again here, and End hangs it up, so the partner doesn't wait a minute for nothing.
struct CallRejoinPill: View {
    let participants: DailyChallengeParticipants

    @Environment(CallStarter.self) private var starter: CallStarter?

    private static let avatarSize: CGFloat = 48
    private static let buttonSize: CGFloat = 52

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            caller
            CallRoundButton(
                systemImage: "phone.down.fill", label: .callsRejoinEnd, size: Self.buttonSize, symbolSize: 20,
                fill: .paeoniaDestructive, identifier: "calls.rejoin.end"
            ) {
                starter?.center.engine.endCallToRejoin()
            }
            CallRoundButton(
                systemImage: "phone.fill", label: .callsRejoinCall, size: Self.buttonSize, symbolSize: 20,
                fill: .paeoniaSuccess, identifier: "calls.rejoin"
            ) {
                starter?.start(partnerName: participants.partnerName)
            }
        }
        .padding(PaeoniaSpacing.space8)
        .background {
            Color.clear
                .glassEffect(.regular.interactive(), in: Capsule())
                .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 16, y: 6)
        }
    }

    private var caller: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            PaeoniaProfilePhotoAvatar(
                mediaAssetID: participants.partnerProfilePhotoAssetID,
                name: participants.partnerName,
                tint: .paeoniaPartner,
                size: Self.avatarSize
            )
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                Text(verbatim: participants.partnerName)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(.callsRejoinStatus)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.callsRejoinAccessibilityLabel(participants.partnerName)))
    }
}
