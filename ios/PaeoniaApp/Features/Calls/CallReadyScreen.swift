import SwiftUI

/// A `paeonia://call` deep link waiting for `CallOverlayHost` to open the call screen. Each
/// delivery gets its own id so opening the same link twice works.
nonisolated struct CallDeepLink: Equatable, Identifiable, Sendable {
    let id: UUID
    let video: Bool

    init(id: UUID = UUID(), video: Bool) {
        self.id = id
        self.video = video
    }
}

/// What `CallReadyScreen` will start once the person taps its button.
nonisolated struct CallReadyPrompt: Equatable, Sendable {
    let video: Bool
}

/// The full call screen opened by `paeonia://call` or `paeonia://call?video=1` when no call is
/// running. Any app can open a custom URL, so this screen asks before dialing or rejoining and
/// keeps the camera off until the person taps Call or Video call.
struct CallReadyScreen: View {
    let center: CallCenter
    let prompt: CallReadyPrompt
    let participants: DailyChallengeParticipants
    /// Where the partner is in the app. Nil while they are away or either partner hides presence.
    var place: PresencePlace?
    /// Opens where the partner is. Nil while this person is there too.
    var openPlace: (() -> Void)?
    let startCall: () -> Void
    let dismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var partnerTimeZone: TimeZone?
    @State private var dragOffset: CGFloat = 0

    private static let avatarSize: CGFloat = 132
    private static let glowSize = avatarSize * 1.45
    private static let badgeScale: CGFloat = 1.8
    private static let dismissDistance: CGFloat = 120

    private var isRejoin: Bool {
        center.callToRejoin != nil
    }

    private var actionTitle: LocalizedStringResource {
        if isRejoin { return .callsReadyRejoin }
        return prompt.video ? .callsReadyVideoCall : .callsReadyCall
    }

    private var actionIdentifier: String {
        if isRejoin { return "calls.ready.rejoin" }
        return prompt.video ? "calls.ready.videoCall" : "calls.ready.call"
    }

    var body: some View {
        ZStack {
            CallScreenBackground()
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: PaeoniaSpacing.space24)
                identity
                    .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
                Spacer(minLength: PaeoniaSpacing.space24)
                controls
                    .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
            }
            .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
            .padding(.bottom, PaeoniaSpacing.space24)
        }
        .offset(y: dragOffset)
        .gesture(swipeDown)
        .task {
            partnerTimeZone = await center.engine.partnerTimeZone()
        }
        .accessibilityAction(.escape) { close() }
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: PaeoniaSpacing.space12) {
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .semibold))
            }
            .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
            .accessibilityLabel(Text(.commonClose))
            .accessibilityIdentifier("calls.ready.close")

            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .padding(.top, PaeoniaSpacing.space8)
    }

    private var identity: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            avatar
            VStack(spacing: PaeoniaSpacing.space4) {
                if isRejoin {
                    Text(verbatim: participants.partnerName)
                        .font(PaeoniaTypography.collectionHeroTitle)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .multilineTextAlignment(.center)
                        .callMorph(.name)
                    Text(.callsRejoinStatus)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text(.callsReadyTitle(participants.partnerName))
                        .font(PaeoniaTypography.collectionHeroTitle)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .multilineTextAlignment(.center)
                        .callMorph(.name)
                }
                partnerTime
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("calls.ready.status")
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
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        .overlay(alignment: .bottomTrailing) { placeBadge }
        .callMorph(.photo, size: Self.avatarSize)
        .frame(width: Self.glowSize, height: Self.glowSize)
    }

    @ViewBuilder
    private var placeBadge: some View {
        if let place, place != .here {
            CallPlaceBadge(place: place, open: openPlace, scale: Self.badgeScale)
                .transition(.scale.combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var partnerTime: some View {
        if let partnerTimeZone {
            TimelineView(.everyMinute) { context in
                Text(.callsPartnerTime(
                    CallNightCheck.localTime(at: context.date, in: partnerTimeZone),
                    participants.partnerName
                ))
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextTertiary)
            }
        }
    }

    private var controls: some View {
        HStack(alignment: .top, spacing: 0) {
            CallControlButton(
                systemImage: "xmark",
                title: .commonCancel,
                identifier: "calls.ready.cancel",
                action: close
            )
            CallControlButton(
                systemImage: prompt.video ? "video.fill" : "phone.fill",
                title: actionTitle,
                fill: .paeoniaSuccess,
                identifier: actionIdentifier,
                action: startCall
            )
        }
    }

    private var swipeDown: some Gesture {
        DragGesture(minimumDistance: 20)
            .onChanged { value in
                dragOffset = max(0, value.translation.height)
            }
            .onEnded { value in
                if value.translation.height > Self.dismissDistance
                    || value.predictedEndTranslation.height > Self.dismissDistance * 2 {
                    close()
                } else {
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
                }
            }
    }

    private func close() {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { dismiss() }
    }
}

/// The call screen's background, concentric with the display so it fills the screen and is a pill
/// while it grows out of the ring pill.
struct CallScreenBackground: View {
    var body: some View {
        ConcentricRectangle(corners: .concentric, isUniform: true)
            .fill(LinearGradient(
                colors: [
                    Color.paeoniaBackgroundPrimary.mix(with: .paeoniaPartnerTwo, by: 0.34),
                    Color.paeoniaBackgroundPrimary,
                    Color.paeoniaBackgroundPrimary.mix(with: .paeoniaPartnerOne, by: 0.26),
                ],
                startPoint: .top,
                endPoint: .bottom
            ))
            .ignoresSafeArea()
            .callMorph(.background)
    }
}
