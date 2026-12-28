import SwiftUI

/// Places the ring pill where `CallOverlayModel.ringAnchor` says: grown out of the partner's avatar,
/// with the photo where the avatar's was, or at the top of the screen under the status bar and the
/// Dynamic Island. Either way it keeps the system's side margins, as the screen's content does. At the
/// avatar its end lines up with the avatar's far edge, so it keeps the avatar's gap to the tab bar.
struct CallRingLayer: View {
    let model: CallOverlayModel
    let session: CallSession

    var body: some View {
        switch model.ringAnchor {
        case .top:
            VStack(spacing: 0) {
                pill(photoEdge: .leading, opensDownward: true)
                Spacer(minLength: 0)
            }
            .padding(.top, PaeoniaSpacing.space8)
            .contentMargins(for: .container, edges: .horizontal)
        case let .avatar(spot):
            GeometryReader { proxy in
                let placement = model.placement(in: proxy)
                let rowY = placement.center(of: spot, bubble: PresenceAvatar.outerSize).y
                let opensDownward = placement.growsDownward(fromY: rowY, rowHeight: CallRingPill.height)
                pill(photoEdge: spot.edge, opensDownward: opensDownward)
                    .padding(
                        .horizontal,
                        proxy.contentMargins(for: .container, edges: .leading).leading - CallBubblePlacement.margin
                    )
                    .placed(at: spot, rowHeight: PresenceAvatar.outerSize.height, in: placement)
            }
        }
    }

    private func pill(photoEdge: HorizontalEdge, opensDownward: Bool) -> some View {
        CallRingPill(
            center: model.center, session: session, participants: model.participants, photoEdge: photoEdge,
            opensDownward: opensDownward, open: model.showFull
        )
        .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
        // The window passes every touch outside this frame to the app underneath.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.ringFrame = $0 }
    }
}

/// The partner's call ringing inside the app: their face and name, "Calling you", Decline and
/// Answer, which keeps this person's camera off, and "Answer with video". A tap anywhere else on it
/// opens the full call screen. A ring that ends unanswered says why until the call clears. The
/// photo sits at `photoEdge`, the side of the partner's avatar it grew out of.
struct CallRingPill: View {
    let center: CallCenter
    let session: CallSession
    let participants: DailyChallengeParticipants
    var photoEdge = HorizontalEdge.leading
    /// A pull down opens the full call screen when the pill is at the top, and a pull up when it is
    /// at the bottom.
    var opensDownward = true
    /// Opens the full call screen.
    let open: () -> Void

    private static let avatarSize: CGFloat = 48
    private static let buttonSize: CGFloat = 52
    private static let symbolSize: CGFloat = 20
    /// The pill's height, with its padding around the buttons.
    static let height = buttonSize + 2 * PaeoniaSpacing.space8

    /// How far a pull goes before letting go opens the full call screen.
    private static let openDistance: CGFloat = 32

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var pull: CGFloat = 0

    private var isRinging: Bool { session.phase == .ringing }

    var body: some View {
        CallInvitation(
            photoEdge: photoEdge, opensDownward: opensDownward, morph: .background, showsActions: isRinging
        ) {
            caller
        } actions: {
            CallRoundButton(
                systemImage: "phone.down.fill", label: .callsControlDecline, size: Self.buttonSize,
                symbolSize: Self.symbolSize, fill: .paeoniaDestructive, identifier: "calls.ring.decline",
                morphPart: .decline
            ) { center.engine.decline() }
            // Both answers are green, as on the full ringing screen: the phone keeps this
            // person's camera off, and the camera turns it on.
            CallRoundButton(
                systemImage: "phone.fill", label: .callsControlAnswer, size: Self.buttonSize,
                symbolSize: Self.symbolSize, fill: .paeoniaSuccess, identifier: "calls.ring.answer"
            ) {
                open()
                center.engine.answer(withVideo: false)
            }
            CallRoundButton(
                systemImage: "video.fill", label: .callsControlAnswerWithVideo, size: Self.buttonSize,
                symbolSize: Self.symbolSize, fill: .paeoniaSuccess,
                identifier: "calls.ring.answerWithVideo", morphPart: .answer
            ) {
                open()
                center.engine.answer(withVideo: true)
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.dragRelease) {
            $0.offset(y: pull)
        }
        .gesture(pullToOpen)
    }

    /// A pull toward the middle of the screen opens the full call screen, as a pull on a notification
    /// expands it.
    private var pullToOpen: some Gesture {
        let direction: CGFloat = opensDownward ? 1 : -1
        return DragGesture(minimumDistance: 10)
            .updating($pull) { value, pull, transaction in
                transaction.disablesAnimations = true
                guard !reduceMotion else { return }
                let travel = max(0, value.translation.height * direction)
                let limit = Self.openDistance
                pull = direction * limit * travel / (travel + 2 * limit)
            }
            .onEnded { value in
                if value.translation.height * direction > Self.openDistance
                    || value.predictedEndTranslation.height * direction > Self.openDistance * 3 {
                    open()
                }
            }
    }

    private var caller: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if photoEdge == .leading {
                photo
            } else {
                Spacer(minLength: 0)
            }
            VStack(alignment: photoEdge == .leading ? .leading : .trailing, spacing: PaeoniaSpacing.space2) {
                Text(verbatim: participants.partnerName)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .callMorph(.name)
                // Three buttons leave too little room for "Calling you with video", so a video
                // ring says only "Video call".
                if isRinging, session.isVideo {
                    Text(.callsMenuVideoCall)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                } else {
                    CallStatusLine(
                        phase: session.phase, direction: session.direction, isVideo: session.isVideo,
                        font: PaeoniaTypography.caption)
                }
            }
            .multilineTextAlignment(photoEdge == .leading ? .leading : .trailing)
            if photoEdge == .trailing {
                photo
            } else {
                Spacer(minLength: 0)
            }
        }
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            Text(session.isVideo
                ? .callsRingVideoAccessibilityLabel(participants.partnerName)
                : .callsRingAccessibilityLabel(participants.partnerName)),
            isEnabled: isRinging
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(.callsOpenCall), open)
        .accessibilityIdentifier("calls.ring")
    }

    private var photo: some View {
        PaeoniaProfilePhotoAvatar(
            mediaAssetID: participants.partnerProfilePhotoAssetID,
            name: participants.partnerName,
            tint: .paeoniaPartner,
            size: Self.avatarSize
        )
        .callMorph(.photo, size: Self.avatarSize)
        .accessibilityHidden(true)
    }
}

/// Keep the caller at the end the avatar grew from. At large sizes the controls get
/// their own row, leaving room for both the name and the reason for the call.
struct CallInvitation<Caller: View, Actions: View>: View {
    var photoEdge: HorizontalEdge = .leading
    var opensDownward = true
    var morph: CallMorphPart?
    var showsActions = true
    @ViewBuilder let caller: Caller
    @ViewBuilder let actions: Actions

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize >= .xxLarge
        let callerFirst = stacked ? opensDownward : photoEdge == .leading
        let layout = stacked
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        let radius = stacked ? PaeoniaRadius.radius28 : CallRingPill.height / 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        layout {
            if callerFirst { caller }
            if showsActions {
                HStack(spacing: stacked ? PaeoniaSpacing.space24 : PaeoniaSpacing.space12) { actions }
            }
            if !callerFirst { caller }
        }
        .lineLimit(stacked ? 2 : 1)
        .padding(stacked ? PaeoniaSpacing.space16 : PaeoniaSpacing.space8)
        .background {
            Color.clear
                // Tinted as the call's bubble is, so the words also show over a bright photo or camera.
                .paeoniaGlassEffect(
                    .regular.tint(Color.paeoniaBackgroundSecondary.paeoniaShade(.strong)).interactive(), in: shape
                )
                .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 16, y: 6)
                .callMorph(morph)
        }
    }
}
