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

/// A link or an unrecognized call back waits here for a tap before dialing or rejoining.
struct CallReadyScreen: View {
    let center: CallCenter
    let prompt: CallReadyPrompt
    let participants: DailyChallengeParticipants
    /// The pill that says where the partner is (`PartnerPresenceModel.callPill`).
    var placePill: PresencePlacePill.Content?
    var openPlace: (AppPlace) -> Void = { _ in }
    let startCall: () -> Void
    let dismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0
    /// Resets when the system cancels the swipe too, which never calls `onEnded`.
    @GestureState private var isSwipingDown = false
    @State private var swipeDownEnded = false

    private static let avatarSize: CGFloat = 132
    private static let glowSize = avatarSize * 1.45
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
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.bottom, PaeoniaSpacing.space24)
        }
        .offset(y: dragOffset)
        .gesture(swipeDown)
        .onChange(of: isSwipingDown) { _, isSwiping in
            if !isSwiping { swipeDownStopped() }
        }
        .task { await center.engine.followCallContext() }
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
                        .font(PaeoniaTypography.callName)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .multilineTextAlignment(.center)
                        .callMorph(.name)
                    Text(.callsRejoinStatus)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text(.callsReadyTitle(participants.partnerName))
                        .font(PaeoniaTypography.callName)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .multilineTextAlignment(.center)
                        .callMorph(.name)
                }
                partnerTime
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("calls.ready.status")
            placePillView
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
        .frame(width: Self.avatarSize, height: Self.avatarSize)
        .callMorph(.photo, size: Self.avatarSize)
        .frame(width: Self.glowSize, height: Self.glowSize)
    }

    @ViewBuilder
    private var placePillView: some View {
        if let placePill {
            CallPlacePill(content: placePill, open: openPlace, scale: 1.2)
                .transition(.scale.combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var partnerTime: some View {
        if let partnerTimeZone = center.partnerTimeZone {
            CallPartnerTime(timeZone: partnerTimeZone, partnerName: participants.partnerName)
                .padding(.top, PaeoniaSpacing.space12)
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
            .updating($isSwipingDown) { _, isSwiping, _ in isSwiping = true }
            .onChanged { value in
                dragOffset = max(0, value.translation.height)
            }
            .onEnded { value in
                swipeDownEnded = true
                if value.translation.height > Self.dismissDistance
                    || value.predictedEndTranslation.height > Self.dismissDistance * 2 {
                    close()
                } else {
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
                }
            }
    }

    private func swipeDownStopped() {
        defer { swipeDownEnded = false }
        guard !swipeDownEnded, dragOffset != 0 else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
    }

    private func close() {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { dismiss() }
    }
}
