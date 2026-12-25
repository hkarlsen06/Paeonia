import SwiftUI

/// The call, shrunk to a bubble that floats over every screen. A voice call shows the partner's
/// face, the call time, mute and end. A video call shows the partner's video, at the size the
/// person pinched it to, blurred while it has stopped (`CallPartnerVideoCover`). It covers the
/// partner's avatar, so the pill that says where the partner is hangs under it (`CallBubbleLayer`).
/// A tap opens the call screen again.
struct CallBubble: View {
    let center: CallCenter
    let session: CallSession
    let participants: DailyChallengeParticipants
    /// How much bigger or smaller than `videoSize(for:)` the video shows.
    var videoScale: CGFloat = 1
    var isTucked = false
    /// VoiceOver's swipe up or down makes the video bigger or smaller.
    var resizeVideo: (AccessibilityAdjustmentDirection) -> Void = { _ in }
    /// Pushes the bubble into the side of the screen.
    var tuck: () -> Void = {}
    /// Opens the full call screen.
    var open: () -> Void = {}

    /// The video before a pinch, in the shape every view of the partner's main camera shows it in
    /// (`CallSession.layoutAspectRatio`), so it cuts off no more than the stage does. Every shape covers
    /// the same area as a 104 by 148 point bubble.
    static func videoSize(for session: CallSession) -> CGSize {
        videoSize(aspectRatio: session.layoutAspectRatio(of: .partner(session.partnerMainLane), sideways: false))
    }

    static func videoSize(aspectRatio ratio: CGFloat) -> CGSize {
        let area: CGFloat = 104 * 148
        return CGSize(width: (area * ratio).squareRoot(), height: (area / ratio).squareRoot())
    }

    /// How far a pinch may shrink or grow the video.
    nonisolated static let videoScales: ClosedRange<CGFloat> = 0.75...2.5
    private static let avatarSize: CGFloat = 44
    private static let videoCornerRadius = PaeoniaRadius.radius20

    /// The radius of the bubble's corners: the video's, or the round ends of the voice controls.
    static func cornerRadius(for session: CallSession) -> CGFloat {
        showsVideo(session) ? videoCornerRadius : avatarSize / 2 + PaeoniaSpacing.space8
    }

    /// The bubble shows `session`'s video, which a pinch resizes, and not its voice controls.
    static func showsVideo(_ session: CallSession) -> Bool {
        if case .ended = session.phase { return false }
        return session.isPartnerCameraOn
    }

    private var isEnded: Bool {
        if case .ended = session.phase { return true }
        return false
    }

    var body: some View {
        Group {
            if Self.showsVideo(session) {
                video
            } else {
                voice
            }
        }
        .background { Color.clear.callMorph(.background) }
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(.callsOpenCall), open)
        .accessibilityAction(named: Text(.presenceActionTuck), tuck)
    }

    /// Picture in Picture grows out of it while the partner shows no video.
    private var partnerPhoto: some View {
        PaeoniaProfilePhotoAvatar(
            mediaAssetID: participants.partnerProfilePhotoAssetID,
            name: participants.partnerName,
            tint: .paeoniaPartner,
            size: Self.avatarSize
        )
        .background {
            CallPictureInPictureAnchorView(
                engine: center.engine,
                partnerPhoto: participants.partnerProfilePhotoAssetID,
                partnerName: participants.partnerName
            )
        }
        .overlay { CallHeartPulse(count: session.heartPulses, size: 30) }
        .callMorph(.photo, size: Self.avatarSize)
        // Read first in the voice bubble's one element, before what the call is doing.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.callsBubbleAccessibilityLabel(participants.partnerName)))
    }

    @ViewBuilder
    private var voiceStatus: some View {
        let status = CallStatusLine(
            phase: session.phase, direction: session.direction, isVideo: session.isVideo,
            font: PaeoniaTypography.bodyEmphasis, color: .paeoniaTextPrimary
        )
        if case .active = session.phase {
            status
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .lineLimit(1)
                .accessibilityShowsLargeContentViewer { status }
        } else {
            status
                .lineLimit(2)
                .frame(maxWidth: 132, alignment: .leading)
                .accessibilityShowsLargeContentViewer { status }
        }
    }

    private var voice: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            HStack(spacing: PaeoniaSpacing.space8) {
                partnerPhoto
                voiceStatus
            }
            // "Call with Robin, 4:07", or "Reconnecting…", as the status line reads it now.
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            // Here and not on the whole bubble, where it would replace the mute and end buttons' own.
            .accessibilityIdentifier("calls.bubble")

            if !isEnded {
                CallRoundButton(
                    systemImage: session.isMuted ? "mic.slash.fill" : "mic.fill",
                    label: .callsControlMute,
                    isOn: session.isMuted, identifier: "calls.bubble.mute"
                ) { center.engine.setMuted(!session.isMuted) }
                CallRoundButton(
                    systemImage: "phone.down.fill", label: .callsControlEnd, fill: .paeoniaDestructive,
                    identifier: "calls.bubble.end"
                ) { center.engine.end() }
            }
        }
        .padding(PaeoniaSpacing.space8)
        .paeoniaGlassEffect(
            .regular.tint(Color.paeoniaBackgroundSecondary.paeoniaShade(.strong)).interactive(), in: Capsule()
        )
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 16, y: 6)
    }

    private var video: some View {
        let size = Self.videoSize(for: session)
        return CallVideoView(engine: center.engine, source: .partner)
            .overlay { CallPartnerVideoCover(session: session, partnerName: participants.partnerName) }
            .overlay { CallPhotoFlash(count: session.photoFlashes) }
            .overlay { CallHeartPulse(count: session.heartPulses, size: 44 * videoScale) }
            .clipShape(.rect(cornerRadius: Self.videoCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: Self.videoCornerRadius).strokeBorder(.white.opacity(0.25))
            }
            .background { CallShapeShadow(cornerRadius: Self.videoCornerRadius, radius: 16, y: 6) }
            .callMorph(.video(.partner(session.partnerMainLane)))
            .frame(width: size.width * videoScale, height: size.height * videoScale)
            .accessibilityElement()
            .accessibilityLabel(Text(.callsBubbleAccessibilityLabel(participants.partnerName)))
            .accessibilityValue(
                CallPartnerVideoCover.accessibilityValue(of: session, partnerName: participants.partnerName))
            .accessibilityAddTraits(.isButton)
            .accessibilityAdjustableAction(resizeVideo)
            .accessibilityIdentifier("calls.bubble")
            .modifier(CallPartnerFramingReport(
                engine: center.engine, callID: session.id, surface: .bubble,
                framing: isTucked ? nil : CallCameraFraming(lane: session.partnerMainLane, size: size)))
    }
}
