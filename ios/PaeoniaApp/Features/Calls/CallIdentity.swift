import SwiftUI
import ThinkingOrbsKit

/// The partner's face, their name, what the call is doing and their time, in the middle of the call
/// screen while no video fills it. The photo and the name grow out of the ring pill (`callMorph`).
/// The face wears the partner's place badge, as their avatar does, because the call covers the avatar.
/// A double-tap on the face sends the partner a heart, which pulses over it (`CallHeartPulse`).
/// While the call is under way a ring around the face grows with the partner's voice (`CallVoiceRing`).
struct CallIdentity: View {
    let engine: any CallEngineActions
    let session: CallSession
    let participants: DailyChallengeParticipants
    let partnerTimeZone: TimeZone?
    /// Where the partner is in the app. Nil while they are away or either partner hides their presence.
    var place: PresencePlace?
    /// Opens where the partner is. Nil while this person is there too.
    var openPlace: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var doubleTap = CallDoubleTap()

    private static let avatarSize: CGFloat = 132
    /// The glow at its largest. It breathes between `glowScales`, which never go past 1.
    private static let glowSize = avatarSize * 1.45
    private static let glowScales: [CGFloat] = [0.86, 1]
    /// Wider than the glow, so the web shows around the photo. Its dots stop short of the name.
    private static let orbSize = avatarSize * 1.75
    /// The avatar's badge grown with the face, but less, so it stays a badge.
    private static let badgeScale: CGFloat = 1.8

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
                CallStatusLine(
                    phase: session.phase, direction: session.direction, isVideo: session.isVideo,
                    font: PaeoniaTypography.callStatus)
                partnerTime
            }
            .accessibilityElement(children: .combine)
            // On the combined element, because the children it merges are not exposed.
            .accessibilityIdentifier("calls.status")
        }
    }

    private var avatar: some View {
        PaeoniaCoupleAvatar(
            mediaAssetID: participants.partnerProfilePhotoAssetID,
            name: participants.partnerName,
            tint: .paeoniaPartnerTwo,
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
        // A single tap on the face does nothing, so the first tap waits for nothing.
        .contentShape(Circle())
        .gesture(SpatialTapGesture().onEnded { tap in
            if doubleTap.isSecondTap(at: tap.location) { engine.sendHeart() }
        })
        // On the circle's edge, where the avatar's badge sits on its smaller face.
        .overlay(alignment: .bottomTrailing) { placeBadge }
        .callMorph(.photo, size: Self.avatarSize)
        // The frame holds the glow at its largest in every phase, so it never reaches the name
        // and the name stays put when the call connects.
        .frame(width: Self.glowSize, height: Self.glowSize)
    }

    @ViewBuilder
    private var placeBadge: some View {
        if let place, place != .here, !isEnded {
            CallPlaceBadge(place: place, open: openPlace, scale: Self.badgeScale)
                .transition(.scale.combined(with: .opacity))
        }
    }

    /// A soft glow that breathes while the call rings. While the phones connect, a web of
    /// dots links up around the photo instead. Once the call is under way, a ring follows the
    /// partner's voice.
    @ViewBuilder
    private var decoration: some View {
        let glow = Circle().fill(Color.paeoniaPartnerTwo.opacity(0.22))
        switch session.phase {
        case .connecting, .reconnecting:
            // The kit draws grey dots, so the partner's color tints them.
            ThinkingOrb(state: .connecting, theme: .dark, displaySize: Self.orbSize)
                .colorMultiply(.paeoniaPartnerTwo)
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
        case .active where !session.sleep.isOn:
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
