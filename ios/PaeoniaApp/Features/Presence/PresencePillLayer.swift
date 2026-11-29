import SwiftUI
import UIKit

/// Places the partner's avatar at the call bubble's spot (`CallBubblePlacement`), or as a tab at its
/// edge while it is tucked away. A notice or the Call, Message and Join buttons widen the avatar's
/// capsule toward the middle of the screen (`PresenceIsland`). A drag moves it along any edge of the
/// screen, as it moves the call's windows. While a sheet or cover is over the app the avatar waits as
/// the tab at its side (`PresencePill`).
struct PresencePillLayer: View {
    let overlay: CallOverlayModel

    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset = CGSize.zero
    /// How far the tab has been dragged along its edge, and in from it.
    @State private var tabPull = CGSize.zero
    /// The avatar's width with the pill under it, which it slides past its edge to tuck away.
    @State private var pillWidth: CGFloat = 0
    /// A sheet under the avatar holds unsaved work, so nothing here may close it.
    @State private var coversHoldUnsavedWork = false

    private var model: PartnerPresenceModel { overlay.presence }
    private var partnerName: String { overlay.participants.partnerName }

    private var motion: Animation {
        reduceMotion ? PaeoniaMotion.stateChange : PaeoniaMotion.callOverlay
    }

    var body: some View {
        GeometryReader { proxy in
            let placement = overlay.placement(in: proxy)
            ZStack {
                if model.mode.isExpanded {
                    // The window takes every touch while the toolbar is open, so a tap beside it
                    // closes it and goes no further.
                    Color.clear
                        .contentShape(.rect)
                        .onTapGesture { model.collapse() }
                        .accessibilityHidden(true)
                }
                if let status = model.status {
                    if case let .tucked(edge, pending) = model.mode {
                        tab(edge: edge, hasWaitingNotice: pending != nil || !model.unreadChats.isEmpty, in: placement)
                    }
                    // Tucked away, the avatar waits just past its edge, so it slides out of and
                    // back into the side of the screen, and comes out with a pull on the tab.
                    pill(status, in: placement)
                }
            }
        }
        .animation(motion, value: model.mode)
        .animation(motion, value: model.status)
        .animation(motion, value: model.unreadChats.count)
        // A chat's composer comes on screen, or the keyboard lifts it, and the avatar moves above it.
        .animation(motion, value: overlay.controlsTop)
        .task { await followCovers() }
        // The window's layer stays the same, so VoiceOver hears of a new notice only from here.
        .onChange(of: model.mode.shownNotice) { _, notice in
            guard let notice else { return }
            AccessibilityNotification.Announcement(notice.callout.accessibilityLabel(partnerName: partnerName)).post()
        }
    }

    /// UIKit sends no event when something is presented over the app's window, so the layer looks
    /// four times a second, and only while the avatar is on screen.
    private func followCovers() async {
        defer { model.coversClosed() }
        while !Task.isCancelled {
            if PaeoniaAppWindow.isCovered {
                model.coverOpened(tuckingAt: overlay.spot.edge)
            } else {
                model.coversClosed()
            }
            let holdsUnsavedWork = AppCovers.holdUnsavedWork
            if holdsUnsavedWork != coversHoldUnsavedWork { coversHoldUnsavedWork = holdsUnsavedWork }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    // MARK: - The avatar, its notice and its toolbar

    /// The avatar's capsule against its edge, with the pill that says where the partner is under it,
    /// or over it near the bottom of the screen. A notice or the buttons widen the capsule toward the
    /// middle of the screen, and the face stays where it is. The pill waits while they show, because
    /// the toolbar says the place too.
    private func pill(_ status: PresencePillStatus, in placement: CallBubblePlacement) -> some View {
        let spot = overlay.spot
        let rowY = placement.center(of: spot, bubble: PresenceAvatar.outerSize).y
        let rowHeight = PresenceAvatar.outerSize.height
        let downward = placement.growsDownward(fromY: rowY, rowHeight: rowHeight)
        let content = islandContent(status)
        let island = PresenceIsland(
            faceEdge: spot.edge,
            faceRow: downward ? .top : .bottom,
            showsContent: content != .none
        ) {
            islandContent(content)
        } face: {
            face(status, in: placement)
                .overlay(alignment: .topTrailing) {
                    // Message carries the count while the buttons show.
                    if !model.unreadChats.isEmpty, !content.showsActions {
                        PresenceUnreadBadge(count: model.unreadChats.count)
                            .offset(x: PaeoniaSpacing.space4, y: -PaeoniaSpacing.space4)
                            .transition(.paeoniaPop)
                    }
                }
        }
        let placePill = content == .none ? placePill(status) : nil
        return VStack(alignment: spot.edge == .leading ? .leading : .trailing, spacing: 0) {
            if !downward, let placePill { placePill }
            island
            if downward, let placePill { placePill }
        }
        // The window passes every touch outside this frame to the app underneath.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.avatarFrame = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pillWidth = $0 }
        .placed(at: spot, rowHeight: rowHeight, in: placement)
        .offset(dragOffset)
        .offset(tuckOffset(in: placement))
        .allowsHitTesting(!isTucked)
        .accessibilityHidden(isTucked)
    }

    private var isTucked: Bool {
        if case .tucked = model.mode { true } else { false }
    }

    /// Tucked away, the avatar sits just past its edge, shadow and all, and follows the tab along
    /// the edge. A pull in from the edge brings it out with the finger.
    private func tuckOffset(in placement: CallBubblePlacement) -> CGSize {
        guard case let .tucked(edge, _) = model.mode else { return .zero }
        let face = PresenceAvatar.outerSize
        let row = placement.center(of: overlay.spot, bubble: face)
        let gap = edge == .leading ? row.x - face.width / 2 : placement.size.width - row.x - face.width / 2
        // Before the first layout reports the width, the face alone is the narrowest it can be.
        let hidden = gap + max(pillWidth, face.width) + PaeoniaSpacing.space16
        let inward = edge == .leading ? tabPull.width : -tabPull.width
        let out = hidden - min(max(inward, 0), hidden)
        let alongEdge = tabPull.height == 0 ? 0 : tabY(edge: edge, in: placement) - row.y
        return CGSize(width: edge == .leading ? -out : out, height: alongEdge)
    }

    /// Where the partner is, while it is not where this person is. A tap goes there, unless a sheet
    /// over the app holds unsaved work, which nothing here may close. Just after the two meet, it
    /// says so before it goes.
    private func placePill(_ status: PresencePillStatus) -> AnyView? {
        if status.hasJustMet {
            return AnyView(
                PresencePlacePill(content: .withYou)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            )
        }
        guard let place = status.pill else { return nil }
        let title = place.pillTitle(topicTitle: model.topicTitle(place))
        return AnyView(
            PresencePlacePill(
                content: .place(place, title: title),
                open: coversHoldUnsavedWork ? nil : { open(.place(place)) }
            )
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
        )
    }

    /// What the capsule holds beside the face.
    private enum IslandContent: Equatable {
        case none
        case callout(PresenceCallout)
        case actions
        /// Where the partner is, for an open toolbar over a sheet that holds unsaved work, which
        /// nothing here may close.
        case place

        var showsActions: Bool {
            if case .actions = self { true } else { false }
        }
    }

    /// The open toolbar shows the buttons, and otherwise a callout shows while there is one.
    private func islandContent(_ status: PresencePillStatus) -> IslandContent {
        if model.mode.isExpanded { return coversHoldUnsavedWork ? .place : .actions }
        return status.callout.map(IslandContent.callout) ?? .none
    }

    @ViewBuilder
    private func islandContent(_ content: IslandContent) -> some View {
        switch content {
        case .none:
            EmptyView()
        case let .callout(callout):
            PresenceCalloutContent(
                callout: callout, partnerName: partnerName,
                canOpen: !coversHoldUnsavedWork && callout.destination != nil
            ) {
                if let destination = callout.destination { open(destination, clearingNotice: true) }
            }
        case .actions:
            PresenceActions(
                partnerName: partnerName, status: model.status, faceEdge: overlay.spot.edge,
                messageChat: model.messageTarget, unreadChats: model.unreadChats.count,
                call: call, message: { open(.place(.chat($0))) },
                open: { open($0, clearingNotice: true) }
            )
            .accessibilityAction(.escape) { model.mode.isExpanded ? model.collapse() : model.clearNotice() }
        case .place:
            Text(verbatim: model.status?.headline ?? "")
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .lineLimit(1)
                .padding(.horizontal, PaeoniaSpacing.space12)
        }
    }

    private func face(_ status: PresencePillStatus, in placement: CallBubblePlacement) -> some View {
        let pill = coversHoldUnsavedWork ? nil : status.pill
        return PresenceAvatar(participants: overlay.participants, isAway: status.isAway)
            .contentShape(Circle())
            .onTapGesture { model.toggleToolbar() }
            .gesture(drag(in: placement))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(status.accessibilityLabel(partnerName: partnerName)))
            .accessibilityValue(
                model.unreadChats.isEmpty
                    ? Text(verbatim: "") : Text(.presenceAvatarUnreadChats(model.unreadChats.count)))
            .accessibilityHint(Text(.presenceAvatarAccessibilityHint))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.toggleToolbar() }
            .accessibilityAction(named: Text(.presenceActionTuck)) { model.tuck(overlay.spot.edge) }
            .accessibilityActions {
                if let pill {
                    Button(.presenceActionGoToPartner(partnerName)) { open(.place(pill)) }
                }
            }
            .accessibilityIdentifier("presence.avatar")
    }

    // MARK: - Tucked away

    /// Where the tab sits along its edge: at the avatar's height, or where the finger has it.
    private func tabY(edge: HorizontalEdge, in placement: CallBubblePlacement) -> CGFloat {
        let y = placement.center(of: overlay.spot, bubble: PresenceAvatar.outerSize).y
        return placement.center(
            of: CallBubbleSpot(edge: edge, height: .center(y + tabPull.height)), bubble: PresenceAvatar.outerSize).y
    }

    private func tab(edge: HorizontalEdge, hasWaitingNotice: Bool, in placement: CallBubblePlacement) -> some View {
        let width = PresenceTab.size.width
        let y = placement.center(of: overlay.spot, bubble: PresenceAvatar.outerSize).y
        let x = edge == .leading ? width / 2 : placement.size.width - width / 2
        let pastEdge = (width + PaeoniaSpacing.space16) * (edge == .leading ? -1 : 1)
        return PresenceTab(edge: edge, partnerName: partnerName, hasWaitingNotice: hasWaitingNotice)
            .onTapGesture { model.untuck() }
            .accessibilityAddTraits(.isButton)
            .gesture(tabDrag(edge: edge, fromY: y, in: placement))
            .accessibilityAction { model.untuck() }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.tabFrame = $0 }
            .position(x: x, y: tabY(edge: edge, in: placement))
            // It slides out of the edge once the avatar has gone past it.
            .transition(.asymmetric(
                insertion: .offset(x: pastEdge).animation(motion.delay(0.15)),
                removal: .offset(x: pastEdge)
            ))
    }

    /// The tab slides up and down its edge with the finger and stays where it is dropped. A pull in
    /// from the edge brings the avatar out with the finger, and it stays out when let go far enough
    /// in or thrown in.
    private func tabDrag(edge: HorizontalEdge, fromY y: CGFloat, in placement: CallBubblePlacement) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { tabPull = $0.translation }
            .onEnded { value in
                let thrown = value.predictedEndTranslation.width
                let inward = edge == .leading ? thrown : -thrown
                let dropped = placement.settledHeight(y + value.translation.height, bubble: PresenceAvatar.outerSize)
                withAnimation(motion) {
                    overlay.spot = CallBubbleSpot(edge: edge, height: dropped)
                    if inward > PresenceTab.size.width * 1.5 { model.untuck() }
                    tabPull = .zero
                }
            }
    }

    /// The avatar follows the finger and settles against the edge it was thrown toward, where it was
    /// dropped along that edge. Only a push over the edge, or a hard fling at it, tucks it away.
    private func drag(in placement: CallBubblePlacement) -> some Gesture {
        // In global space, because the avatar moves under the finger.
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { value in
                model.collapse()
                dragOffset = value.translation
            }
            .onEnded { value in
                let landing = placement.landing(
                    from: overlay.spot, translation: value.translation, velocity: value.velocity,
                    bubble: PresenceAvatar.outerSize)
                withAnimation(motion) {
                    overlay.spot = landing.spot
                    if case let .tucked(spot) = landing { model.tuck(spot.edge) }
                    dragOffset = .zero
                }
            }
    }

    // MARK: - Actions

    /// The sheets and covers over the app close first, so what a tap opens shows on top. Call's night
    /// question is an alert under them in the app's window, so Call waits for them as well.
    private func call() {
        model.collapse()
        AppCovers.close { [starter, partnerName] in starter?.start(partnerName: partnerName) }
    }

    /// A notice goes only once what it opens shows, because a sheet that gained unsaved work since
    /// the avatar last drew stays open and opens nothing.
    private func open(_ destination: PresenceDestination, clearingNotice: Bool = false) {
        model.collapse()
        AppCovers.close { [model] in
            if clearingNotice { model.clearNotice() }
            model.open(destination)
        }
    }
}

/// The sheets and covers over the app's screens, in the app's own window.
@MainActor
enum AppCovers {
    /// One of them holds unsaved work or a save in progress, which `interactiveDismissDisabled`
    /// marks, so it must stay open. SwiftUI answers that through the presentation's delegate and
    /// leaves `isModalInPresentation` false, so both are asked.
    static var holdUnsavedWork: Bool {
        PaeoniaAppWindow.presentedControllers.contains { controller in
            if controller.isModalInPresentation { return true }
            guard let presentation = controller.presentationController else { return false }
            return presentation.delegate?.presentationControllerShouldDismiss?(presentation) == false
        }
    }

    /// Closes all of them, then runs `then`. It runs at once when none is up, and never while one
    /// holds unsaved work.
    /// Returns false when a sheet with unsaved work keeps everything open, and `then` never runs.
    @discardableResult
    static func close(then: @escaping @MainActor () -> Void) -> Bool {
        guard let root = PaeoniaAppWindow.rootViewController, root.presentedViewController != nil else {
            then()
            return true
        }
        guard !holdUnsavedWork else { return false }
        root.dismiss(animated: true, completion: then)
        return true
    }
}
