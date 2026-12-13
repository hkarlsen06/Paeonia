import SwiftUI

/// One partner in a round: their face and name over a card. Face down the card says where they are,
/// such as "Thinking…" or "Locked in", and a partner who has not come to the round yet shows gray, as
/// the partner's avatar does while they are away. Both cards turn over together once both answers can
/// be read, around the vertical axis, or with a cross-fade under Reduce Motion.
struct TopicRoundPlayerCard: View {
    let person: DailyChallengeParticipants.Option?
    let name: String
    let status: LocalizedStringResource
    let isLockedIn: Bool
    /// The person has not opened the round yet.
    var isAbsent = false
    /// The answer, once the cards turn over.
    let answer: String?
    var tone: Tone = .plain

    enum Tone: Equatable {
        case plain
        /// Both picked the same.
        case match
    }

    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 56
    @ScaledMetric(relativeTo: .body) private var cardHeight: CGFloat = 132
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)

    private var isFaceUp: Bool {
        answer != nil
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            PaeoniaCoupleAvatar(
                mediaAssetID: person?.profilePhotoAssetID,
                name: person?.avatarName ?? name,
                tint: person?.isCurrentUser == true ? .paeoniaMe : .paeoniaPartner,
                size: min(avatarSize, 76),
                isCurrentUser: person?.isCurrentUser ?? false
            )
            .grayscale(isAbsent ? 1 : 0)
            .opacity(isAbsent ? 0.6 : 1)
            .animation(PaeoniaMotion.stateChange, value: isAbsent)
            .accessibilityHidden(true)
            Text(verbatim: name)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            faces
                .frame(maxWidth: .infinity, minHeight: min(cardHeight, 168))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(answer.map { Text(verbatim: $0) } ?? Text(status))
    }

    @ViewBuilder
    private var faces: some View {
        if reduceMotion {
            ZStack {
                back.opacity(isFaceUp ? 0 : 1)
                front.opacity(isFaceUp ? 1 : 0)
            }
            .animation(PaeoniaMotion.stateChange, value: isFaceUp)
        } else {
            TopicRoundCardFlip(angle: isFaceUp ? 180 : 0, back: back, front: front)
                .animation(PaeoniaMotion.heroMorph, value: isFaceUp)
        }
    }

    private var symbol: String {
        if isLockedIn { "lock.fill" } else if isAbsent { "hourglass" } else { "ellipsis" }
    }

    private var back: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: symbol)
                .font(PaeoniaTypography.sectionTitle)
                .foregroundStyle(isLockedIn ? Color.paeoniaSuccess : .paeoniaTextTertiary)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            Text(status)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(isLockedIn ? Color.paeoniaTextPrimary : .paeoniaTextSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(PaeoniaSpacing.space12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paeoniaSurfaceSecondary, in: shape)
        .overlay {
            shape.strokeBorder(
                isLockedIn ? Color.paeoniaSuccess : .paeoniaBorder,
                lineWidth: isLockedIn ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeDefault
            )
        }
        .animation(PaeoniaMotion.stateChange, value: isLockedIn)
    }

    private var front: some View {
        Text(verbatim: answer ?? "")
            .font(PaeoniaTypography.sectionTitle)
            .foregroundStyle(.paeoniaTextPrimary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.paeoniaSurfacePrimary, in: shape)
            .overlay {
                shape.strokeBorder(
                    tone == .match ? Color.paeoniaSuccess : .paeoniaBorder,
                    lineWidth: tone == .match ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeDefault
                )
            }
    }
}

/// The two faces of a turning card. Up to 90 degrees the back shows, after that the front, which is
/// turned a half circle first so its text is never mirrored.
private struct TopicRoundCardFlip<Back: View, Front: View>: View, Animatable {
    /// 0 for face down, 180 for face up.
    var angle: Double
    let back: Back
    let front: Front

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        ZStack {
            back.opacity(angle < 90 ? 1 : 0)
            front
                .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                .opacity(angle < 90 ? 0 : 1)
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
    }
}
