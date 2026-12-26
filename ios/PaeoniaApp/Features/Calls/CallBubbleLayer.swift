import SwiftUI

/// The small call over the app: the bubble, and while the partner shares their screen, a second
/// window with it. Each is a `CallFloatingWindow` of its own, so each moves, pinches and tucks away
/// on its own. The screen's window first shows beside the bubble, never on it. The bubble covers the
/// partner's avatar, so the pill that says where the partner is hangs under it, and what the partner
/// just did shows for a few seconds beside it (`CallNotices`), with the call's own news.
struct CallBubbleLayer: View {
    let model: CallOverlayModel
    let session: CallSession

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var motion: Animation? {
        reduceMotion ? nil : PaeoniaMotion.callOverlay
    }

    private var callout: PresenceCallout? {
        model.presence.callCallout
    }

    private var together: CallTogetherNotice? {
        model.presence.callTogether
    }

    /// An ended call's bubble says nothing of where the partner is.
    private var placePill: PresencePlacePill.Content? {
        if case .ended = session.phase { return nil }
        return model.presence.callPill
    }

    private var showsScreen: Bool {
        CallStageOrder.isShown(.partnerScreen, in: session)
    }

    var body: some View {
        GeometryReader { proxy in
            let placement = model.placement(in: proxy)
            ZStack {
                bubble(in: placement)
                if showsScreen, let shown = model.screenWindow {
                    screenWindow(
                        Binding(Bindable(model).screenWindow, whileClosing: shown),
                        in: placement, origin: proxy.frame(in: .global).origin
                    )
                }
            }
            .onChange(of: showsScreen, initial: true) { _, shows in
                model.screenWindow = shows
                    ? model.screenWindow ?? CallFloat(spot: placement.spot(
                        beside: model.bubbleFrame.isEmpty
                            ? nil : model.bubbleFrame.offsetBy(dx: 0, dy: -proxy.frame(in: .global).minY),
                        at: model.spot, size: CallScreenWindow.size(for: session)))
                    : nil
            }
        }
        .animation(motion, value: callout)
        .animation(motion, value: together)
        .animation(motion, value: placePill)
        .animation(motion, value: showsScreen)
        .animation(motion, value: session.screenShare)
        .animation(motion, value: session.weakConnection)
        .animation(motion, value: session.videoPausedFor)
        .animation(motion, value: session.cameraOffSuggestion)
    }

    private func bubble(in placement: CallBubblePlacement) -> some View {
        let partnerName = model.participants.partnerName
        // The notices hang off the bubble, so while it is tucked away the tab says what waits there.
        // A share goes on all the while, so it has a mark of its own instead of the dot.
        return CallFloatingWindow(
            placement: placement, float: Bindable(model).bubble,
            zoomBase: CallBubble.showsVideo(session) ? CallBubble.videoSize(for: session) : nil,
            hasPlacePill: placePill != nil, openFull: { model.openFull(showing: .partner) },
            tabLabel: session.isSharingScreen
                ? Text(.callsTabSharingAccessibilityLabel(partnerName))
                : Text(.presenceTabAccessibilityLabel(partnerName)),
            tabIdentifier: "presence.tab",
            hasWaitingNotice: CallNotices.hasNews(session, callout: callout, together: together),
            tabMark: session.isSharingScreen ? CallTopBarButtons.shareSymbol : nil,
            frameChanged: { model.bubbleFrame = $0 }, tabFrameChanged: { model.tabFrame = $0 }
        ) { scale, resize, tuck in
            CallBubble(
                center: model.center, session: session, participants: model.participants,
                videoScale: scale, isTucked: model.bubble.showsTab,
                resizeVideo: resize, tuck: tuck, open: { model.openFull(showing: .partner) })
        } notices: { below, spot in
            VStack(alignment: spot.isLeading ? .leading : .trailing, spacing: PaeoniaSpacing.space8) {
                if below, let placePill { pill(placePill, below: below, spot: spot) }
                CallNotices(
                    session: session, engine: model.center.engine, partnerName: partnerName, callout: callout,
                    together: together, openCallout: model.openCallout, openTogether: model.openTogether,
                    dismissTogether: model.presence.clearCallTogether,
                    turnOffFront: model.center.engine.toggleFrontCamera,
                    alignment: spot.isLeading ? .leading : .trailing)
                    .environment(\.callNoticeMaxWidth, placement.area.width)
                if !below, let placePill { pill(placePill, below: below, spot: spot) }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.bubbleNoticesFrame = $0 }
        }
    }

    /// On a video the pill touches its edge, a little over the picture, and lines up with its side,
    /// so the two read as one thing rather than a video with a pill near it. The voice bubble's
    /// buttons reach its edge, so there the pill hangs off it, its tap target over the edge, and its
    /// round end sits inside the bubble's round end, sharing its middle.
    private func pill(_ content: PresencePlacePill.Content, below: Bool, spot: CallBubbleSpot) -> some View {
        let showsVideo = CallBubble.showsVideo(session)
        let inset = showsVideo ? 0 : CallBubble.cornerRadius(for: session) - PresencePlacePill.height / 2
        // `CallFloatingWindow` hangs the notices `space8` off the edge.
        let onEdge = showsVideo ? PaeoniaSpacing.space8 + PaeoniaSpacing.space2 : 0
        return CallPlacePill(content: content, open: model.openPartnerPlace)
            .padding(below ? .top : .bottom, -(PresencePlacePill.tapMargin + onEdge))
            .padding(spot.isLeading ? .leading : .trailing, inset)
    }

    private func screenWindow(
        _ screen: Binding<CallFloat>, in placement: CallBubblePlacement, origin: CGPoint
    ) -> some View {
        let partnerName = model.participants.partnerName
        var frame = model.bubble.showsTab ? model.tabFrame : model.bubbleFrame
        let hasNotices = placePill != nil || CallNotices.showsAny(session, callout: callout, together: together)
        if !model.bubble.showsTab, hasNotices, !model.bubbleNoticesFrame.isEmpty {
            frame = frame.union(model.bubbleNoticesFrame)
        }
        return CallFloatingWindow(
            placement: placement, float: screen, zoomBase: CallScreenWindow.size(for: session),
            otherWindow: frame.offsetBy(dx: -origin.x, dy: -origin.y), isShare: true,
            openFull: { model.openFull(showing: .partnerScreen) },
            tabLabel: Text(.callsScreenTab(partnerName)), tabIdentifier: "calls.screenWindow.tab",
            frameChanged: { model.screenFrame = $0 }, tabFrameChanged: { model.screenTabFrame = $0 }
        ) { scale, resize, tuck in
            CallScreenWindow(
                engine: model.center.engine, session: session, partnerName: partnerName, scale: scale,
                resize: resize, tuck: tuck, open: { model.openFull(showing: .partnerScreen) })
        } notices: { _, _ in
            EmptyView()
        }
    }
}

/// The partner's shared screen in a window of its own over the app, in the shape of their screen,
/// with a spinner while its pictures are on their way (`CallPartnerScreenCover`). A tap opens the call
/// screen with it filling the screen.
struct CallScreenWindow: View {
    let engine: any CallEngineActions
    let session: CallSession
    let partnerName: String
    let scale: CGFloat
    let resize: (AccessibilityAdjustmentDirection) -> Void
    let tuck: () -> Void
    let open: () -> Void

    /// Before a pinch, as much area as the bubble's video, in the shape of the partner's screen.
    static func size(for session: CallSession) -> CGSize {
        CallBubble.videoSize(aspectRatio: session.partnerScreenAspectRatio ?? 9 / 19.5)
    }

    var body: some View {
        let size = Self.size(for: session)
        CallVideoView(engine: engine, source: .partnerScreen)
            .overlay { CallPartnerScreenCover(session: session) }
            .clipShape(.rect(cornerRadius: PaeoniaRadius.radius20))
            .overlay {
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius20).strokeBorder(.white.opacity(0.25))
            }
            .background { CallShapeShadow(cornerRadius: PaeoniaRadius.radius20, radius: 16, y: 6) }
            .callMorph(.video(.partnerScreen))
            .frame(width: size.width * scale, height: size.height * scale)
            .contentShape(.rect(cornerRadius: PaeoniaRadius.radius20))
            .onTapGesture(perform: open)
            .accessibilityElement()
            .accessibilityLabel(Text(.callsPartnerScreen(partnerName)))
            .accessibilityValue(CallPartnerScreenCover.accessibilityValue(of: session, partnerName: partnerName))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
            .accessibilityAction(named: Text(.presenceActionTuck), tuck)
            .accessibilityAdjustableAction(resize)
            .accessibilityIdentifier("calls.screenWindow")
    }
}
