import SwiftUI
import ThinkingOrbsKit

/// The partner's face, their name, what the call is doing and their time, in the middle of the call
/// screen while no video fills it. The photo and the name grow out of the ring pill (`callMorph`).
/// The call covers the partner's avatar, so where they are shows in the line with the call's timer
/// (`CallTitlePlace`), in the name's block rather than as a pill of its own beside the previews.
/// A heart pulses over the face (`CallHeartPulse`).
/// While the call is under way a ring around the face grows with the partner's voice (`CallVoiceRing`).
/// The quiet screen dims all of it until the partner talks, and says who can be heard in place of the timer
/// (`CallQuietLook`).
struct CallIdentity: View {
    let engine: any CallEngineActions
    let session: CallSession
    let participants: DailyChallengeParticipants
    let partnerTimeZone: TimeZone?
    /// The pill that says where the partner is (`PartnerPresenceModel.callPill`).
    var placePill: PresencePlacePill.Content?
    var openPlace: (AppPlace) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isPartnerTalking = false

    private static let avatarSize: CGFloat = 132
    private static let mutedBadgeSize: CGFloat = 36
    private static let compactScale: CGFloat = 0.7
    /// The glow at its largest. It breathes between `glowScales`, which never go past 1.
    private static let glowSize = avatarSize * 1.45
    private static let glowScales: [CGFloat] = [0.86, 1]
    /// Wider than the glow, so the web shows around the photo. Its dots stop short of the name.
    private static let orbSize = avatarSize * 1.75

    private var isEnded: Bool {
        if case .ended = session.phase { return true }
        return false
    }

    /// With the largest text on the quiet screen, its words need the room of a smaller face and of the partner's time.
    private var isCompact: Bool { session.quiet.isOn && dynamicTypeSize.isAccessibilitySize }

    private var isDim: Bool { session.quiet.isOn && !partnerTalks }

    private var partnerTalks: Bool {
        guard case .active = session.phase, session.hasAudio else { return false }
        return isPartnerTalking && !session.isPartnerMuted
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            avatar
                .scaleEffect(isCompact ? Self.compactScale : 1)
                .frame(height: isCompact ? Self.glowSize * Self.compactScale : nil)
                .background {
                    if session.quiet.isOn {
                        CallQuietHalo(partnerTalks: partnerTalks).transition(.opacity)
                    }
                }
            VStack(spacing: PaeoniaSpacing.space4) {
                Text(verbatim: participants.partnerName)
                    .font(PaeoniaTypography.callName)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .callMorph(.name)
                    .opacity(isDim ? CallQuietLook.name : 1)
                status
                    .opacity(isDim ? CallQuietLook.line : 1)
                partnerTime
            }
            .accessibilityElement(children: .combine)
            // The avatar with its muted badge is hidden from VoiceOver, so the name says it.
            .accessibilityValue(session.isPartnerMuted && !isEnded
                ? Text(.callsPartnerMuted(participants.partnerName)) : Text(verbatim: ""))
            // On the combined element, because the children it merges are not exposed.
            .accessibilityIdentifier("calls.status")
        }
        .animation(CallQuietLook.change, value: isDim)
    }

    @ViewBuilder
    private var status: some View {
        if let line = session.quietLine(partnerName: participants.partnerName) {
            Text(line)
                .font(PaeoniaTypography.callStatus)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .contentTransition(.opacity)
                .transition(.opacity)
        } else {
            HStack(spacing: PaeoniaSpacing.space12) {
                CallStatusLine(
                    phase: session.phase, direction: session.direction, isVideo: session.isVideo,
                    font: PaeoniaTypography.callStatus, isPaused: session.sleep.isAsleepHere)
                if let placePill, !isEnded, !session.showsQuiet {
                    CallTitlePlace(content: placePill, open: openPlace, font: PaeoniaTypography.callStatus)
                        .transition(.opacity)
                }
            }
            .transition(.opacity)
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
        .colorMultiply(Color(white: isDim ? CallQuietLook.picture : 1))
        .saturation(isDim ? CallQuietLook.pictureColor : 1)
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
            decoration.frame(width: Self.glowSize, height: Self.glowSize)
                .opacity(isDim ? CallQuietLook.ring : 1)
                .accessibilityHidden(true)
        }
        .overlay { CallHeartPulse(count: session.heartPulses, size: Self.avatarSize * 0.6) }
        .overlay(alignment: .bottomTrailing) {
            if session.isPartnerMuted, !isEnded {
                CallPartnerMutedSymbol(partnerName: participants.partnerName)
                    .frame(width: Self.mutedBadgeSize, height: Self.mutedBadgeSize)
                    .background(Color.paeoniaSurfacePrimary, in: Circle())
                    .colorMultiply(Color(white: isDim ? CallQuietLook.name : 1))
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
            CallVoiceRing(engine: engine, avatarSize: Self.avatarSize, glowSize: Self.glowSize) {
                isPartnerTalking = $0
            }
                .transition(.opacity)
        case .active, .ended:
            EmptyView()
        }
    }

    /// Hidden once the call ends, but it keeps its line, so the face above stays put.
    @ViewBuilder
    private var partnerTime: some View {
        if let partnerTimeZone, !isCompact {
            CallPartnerTime(timeZone: partnerTimeZone, partnerName: participants.partnerName)
                .padding(.top, PaeoniaSpacing.space12)
                .opacity(isEnded ? 0 : session.showsQuiet ? CallQuietLook.rest : 1)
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
