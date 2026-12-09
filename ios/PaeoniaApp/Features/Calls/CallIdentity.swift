import SwiftUI
import ThinkingOrbsKit

/// The partner's face, their name, what the call is doing and their time, in the middle of the call
/// screen while no video fills it. The photo and the name grow out of the ring pill (`callMorph`).
/// The call covers the partner's avatar, so where they are shows in the line with the call's timer
/// (`CallTitlePlace`), in the name's block rather than as a pill of its own beside the previews.
/// A heart pulses over the face (`CallHeartPulse`).
/// While the call is under way a ring around the face grows with the partner's voice (`CallVoiceRing`).
struct CallIdentity: View {
    let engine: any CallEngineActions
    let session: CallSession
    let participants: DailyChallengeParticipants
    let partnerTimeZone: TimeZone?
    /// The pill that says where the partner is (`PartnerPresenceModel.callPill`).
    var placePill: PresencePlacePill.Content?
    var openPlace: (AppPlace) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let avatarSize: CGFloat = 132
    private static let mutedBadgeSize: CGFloat = 36
    /// The glow at its largest. It breathes between `glowScales`, which never go past 1.
    private static let glowSize = avatarSize * 1.45
    private static let glowScales: [CGFloat] = [0.86, 1]
    /// Wider than the glow, so the web shows around the photo. Its dots stop short of the name.
    private static let orbSize = avatarSize * 1.75

    private var isEnded: Bool {
        if case .ended = session.phase { return true }
        return false
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            avatar
            VStack(spacing: PaeoniaSpacing.space4) {
                Text(verbatim: participants.partnerName)
                    .font(PaeoniaTypography.callName)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .callMorph(.name)
                HStack(spacing: PaeoniaSpacing.space12) {
                    CallStatusLine(
                        phase: session.phase, direction: session.direction, isVideo: session.isVideo,
                        font: PaeoniaTypography.callStatus, isPaused: session.sleep.isAsleepHere)
                    if let placePill, !isEnded {
                        CallTitlePlace(content: placePill, open: openPlace, font: PaeoniaTypography.callStatus)
                            .transition(.opacity)
                    }
                }
                partnerTime
            }
            .accessibilityElement(children: .combine)
            // The avatar with its muted badge is hidden from VoiceOver, so the name says it.
            .accessibilityValue(session.isPartnerMuted && !isEnded
                ? Text(.callsPartnerMuted(participants.partnerName)) : Text(verbatim: ""))
            // On the combined element, because the children it merges are not exposed.
            .accessibilityIdentifier("calls.status")
        }
    }

    private var avatar: some View {
        PaeoniaCoupleAvatar(
            mediaAssetID: participants.partnerProfilePhotoAssetID,
            name: participants.partnerName,
            tint: .paeoniaPartner,
            size: Self.avatarSize,
            isCurrentUser: false
        )
        .accessibilityHidden(true)
        // The photo's own frame, which the pill's and the partner's avatar's photos match. A
        // decoration reaches past it.
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        .background {
            CallPictureInPictureAnchorView(
                engine: engine,
                partnerPhoto: participants.partnerProfilePhotoAssetID,
                partnerName: participants.partnerName
            )
            .accessibilityHidden(true)
        }
        // The glow, the web and the voice ring grow and move with the photo.
        .background {
            decoration.frame(width: Self.glowSize, height: Self.glowSize).accessibilityHidden(true)
        }
        .overlay { CallHeartPulse(count: session.heartPulses, size: Self.avatarSize * 0.6) }
        .overlay(alignment: .bottomTrailing) {
            if session.isPartnerMuted, !isEnded {
                CallPartnerMutedSymbol(partnerName: participants.partnerName)
                    .frame(width: Self.mutedBadgeSize, height: Self.mutedBadgeSize)
                    .background(Color.paeoniaSurfacePrimary, in: Circle())
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .callMorph(.photo, size: Self.avatarSize)
        // The frame holds the glow at its largest in every phase, so it never reaches the name
        // and the name stays put when the call connects.
        .frame(width: Self.glowSize, height: Self.glowSize)
    }

    /// A soft glow that breathes while the call rings. While the phones connect, a web of
    /// dots links up around the photo instead. Once the call is under way, a ring follows the
    /// partner's voice.
    @ViewBuilder
    private var decoration: some View {
        let glow = Circle().fill(Color.paeoniaPartner.paeoniaShade(.soft))
        switch session.phase {
        case .connecting, .reconnecting:
            // The kit draws grey dots, so the partner's color tints them.
            ThinkingOrb(state: .connecting, theme: .dark, displaySize: Self.orbSize)
                .colorMultiply(.paeoniaPartner)
                .transition(.opacity)
        case .ringing:
            if reduceMotion {
                glow
            } else {
                glow.phaseAnimator(Self.glowScales) { view, scale in
                    view.scaleEffect(scale)
                } animation: { _ in
                    PaeoniaMotion.standardCurve(duration: 1.1)
                }
            }
        // The sleep screen covers this face without removing it, so the ring would read the voice
        // all night for nobody.
        case .active where !session.sleep.isAsleepHere:
            CallVoiceRing(engine: engine, avatarSize: Self.avatarSize, glowSize: Self.glowSize)
                .transition(.opacity)
        case .active, .ended:
            EmptyView()
        }
    }

    /// Hidden once the call ends, but it keeps its line, so the face above stays put.
    @ViewBuilder
    private var partnerTime: some View {
        if let partnerTimeZone {
            CallPartnerTime(timeZone: partnerTimeZone, partnerName: participants.partnerName)
                .padding(.top, PaeoniaSpacing.space12)
                .opacity(isEnded ? 0 : 1)
                .accessibilityHidden(isEnded)
        }
    }
}

/// The microphone with a slash beside the partner while they have muted theirs.
struct CallPartnerMutedSymbol: View {
    let partnerName: String

    var body: some View {
        Image(systemName: "mic.slash.fill")
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextPrimary)
            .accessibilityLabel(Text(.callsPartnerMuted(partnerName)))
            .accessibilityIdentifier("calls.partnerMuted")
    }
}
