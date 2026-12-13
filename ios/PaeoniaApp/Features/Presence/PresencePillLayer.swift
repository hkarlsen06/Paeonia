import SwiftUI
import UIKit

/// Places the partner's avatar at the call bubble's spot (`CallBubblePlacement`), or as a tab at its
/// edge while it is tucked away. A notice widens the capsule. A tap opens the partner's status
/// and actions around the face (`PresenceIsland`). A drag moves it along any edge of the
/// screen, as it moves the call's windows. While a sheet or cover is over the app the avatar waits as
/// the tab at its side (`PresencePill`).
struct PresencePillLayer: View {
    let overlay: CallOverlayModel

    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PartnerStatusModel.self) private var partnerStatus: PartnerStatusModel?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @GestureState private var isDragging = false
    @State private var dragOffset = CGSize.zero
    /// What a drag on the tab is doing, while one is under way.
    @State private var tabHold: TabHold?
    /// The avatar's width with the pill under it, which it slides past its edge to tuck away.
    @State private var pillWidth: CGFloat = 0
    /// The avatar has come in from its edge. It waits past the edge until the layer first shows,
    /// unless a call's bubble or ring turns into it.
    @State private var hasEntered: Bool

    init(overlay: CallOverlayModel) {
        self.overlay = overlay
        _hasEntered = State(initialValue: overlay.previousShownLayer != .hidden)
    }

    private var model: PartnerPresenceModel { overlay.presence }
    private var partnerName: String { overlay.participants.partnerName }
    /// A sheet under the avatar holds unsaved work, so nothing here may close it. The avatar asks
    /// each time it changes, and a tap that would close the sheet asks again.
    private var coversHoldUnsavedWork: Bool { AppCovers.holdUnsavedWork }

    private var motion: Animation? {
        reduceMotion ? nil : PaeoniaMotion.callOverlay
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
                            // Tucked at the other edge, it comes out of that edge, not across the screen.
                            .id(edge)
                    }
                    // Tucked away, the avatar waits just past its edge, so it slides out of and
                    // back into the side of the screen, and comes out with a pull on the tab.
                    pill(status, in: placement)
                        .accessibilityElement(children: .contain)
                        .accessibilityAddTraits(model.mode.isExpanded ? .isModal : [])
                        .accessibilityHidden(true, isEnabled: isTucked)
                        .accessibilityAction(.escape) {
                            model.mode.isExpanded ? model.collapse() : model.clearNotice()
                        }
                }
            }
            // It comes in from its edge, or fades in without motion.
            .offset(x: hasEntered || reduceMotion ? 0 : pastEdge(overlay.spot.edge, in: placement))
            .opacity(hasEntered || !reduceMotion ? 1 : 0)
        }
        .coordinateSpace(.named(Self.layerSpace))
        .animation(motion, value: model.mode)
        .animation(motion, value: model.status)
        .animation(motion, value: model.unreadChats.count)
        // A chat's composer comes on screen, or the keyboard lifts it, and the avatar moves above it.
        .animation(motion, value: overlay.controlsTop)
        .onChange(of: isDragging) { _, dragging in
            // A system gesture can cancel either drag without calling onEnded.
            guard !dragging, dragOffset != .zero || tabHold != nil else { return }
            withAnimation(motion) {
                dragOffset = .zero
                tabHold = nil
            }
        }
        // Over a cover, the avatar first shows as its tab, without going there.
        .onAppear {
            var appearing = Transaction()
            appearing.disablesAnimations = true
            withTransaction(appearing) { lookAtCovers() }
            if !hasEntered {
                withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : motion) { hasEntered = true }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverWillOpen)) { notification in
            guard PaeoniaAppWindow.cover(in: notification) != nil else { return }
            model.coverOpened(tuckingAt: overlay.spot.edge)
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverWillClose)) { notification in
            coverClosing(notification)
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverDidClose)) { _ in
            // The cover may still be up while this posts, so look once it is out.
            Task { lookAtCovers() }
        }
        .onDisappear { model.coversClosed() }
        .onChange(of: model.mode.isExpanded) { _, expanded in
            if expanded { PaeoniaHaptics.menuOpened() }
        }
        // The window's layer stays the same, so VoiceOver hears of a new notice only from here.
        .onChange(of: model.mode.shownNotice) { _, notice in
            guard let notice else { return }
            AccessibilityNotification.Announcement(notice.callout.accessibilityLabel(partnerName: partnerName)).post()
        }
    }

    private func lookAtCovers() {
        if PaeoniaAppWindow.isCovered {
            model.coverOpened(tuckingAt: overlay.spot.edge)
        } else {
            model.coversClosed()
        }
    }

    /// The last cover over the app starts to close, and the avatar comes out as it goes. A sheet
    /// swiped down lets it out once the finger lets the sheet go.
    private func coverClosing(_ notification: Notification) {
        guard let closing = PaeoniaAppWindow.cover(in: notification),
              closing === PaeoniaAppWindow.rootViewController?.presentedViewController
        else { return }
        guard let swipe = closing.transitionCoordinator, swipe.isInteractive else {
            model.coversClosed()
            return
        }
        swipe.notifyWhenInteractionChanges { [model] context in
            if !context.isCancelled { model.coversClosed() }
        }
    }
}

// MARK: - The avatar, its notice and its toolbar

extension PresencePillLayer {
    /// A fling can pick one side while the face lands near the other. Along the top and bottom,
    /// expand into the space beside the face, even after the window changes width.
    private func displaySpot(in placement: CallBubblePlacement) -> CallBubbleSpot {
        var spot = overlay.spot
        if spot.x != nil {
            let center = placement.center(of: spot, bubble: PresenceAvatar.outerSize)
            spot.edge = center.x < placement.area.midX ? .leading : .trailing
        }
        return spot
    }

    /// The avatar's capsule against its edge, with the pill that says where the partner is under it,
    /// or over it near the bottom of the screen. A notice or the buttons widen the capsule toward the
    /// middle of the screen, and the face stays where it is. The pill waits while they show, because
    /// the toolbar says the place too.
    private func pill(_ status: PresencePillStatus, in placement: CallBubblePlacement) -> some View {
        let spot = displaySpot(in: placement)
        let center = placement.center(of: spot, bubble: PresenceAvatar.outerSize)
        let rowHeight = PresenceAvatar.outerSize.height
        let downward = placement.growsDownward(fromY: center.y, rowHeight: rowHeight)
        let content = islandContent(status)
        let expanded = model.mode.isExpanded
        let room = (downward ? placement.area.maxY - center.y : center.y - placement.area.minY) - rowHeight / 2
        let width = placement.area.width / 2 + abs(center.x - placement.area.midX) + rowHeight / 2
        let island = PresenceIsland(
            faceEdge: spot.edge, faceRow: downward ? .top : .bottom, showsContent: content != .none, expanded: expanded,
            rowDrag: drag(in: placement, holding: .centered)) {
            islandContent(content, status: status, edge: spot.edge, width: width - rowHeight)
        } face: {
            face(status, in: placement, room: room).modifier(PresenceAvailability(
                isAway: status.isAway, unreadChats: model.unreadChats.count, showsActions: content.showsActions))
        } details: {
            if expanded, let partnerStatus {
                PresenceStatusPanel(
                    partnerName: partnerName, status: partnerStatus, presence: status,
                    downward: downward, room: room, open: content.showsActions ? { open($0) } : nil)
                    .transition(reduceMotion ? .opacity : AnyTransition(
                        PresenceStatusReveal(faceEdge: spot.edge, downward: downward)))
            }
        }
        .frame(width: expanded ? min(width, PresenceStatusPanel.width) : nil)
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
        // The card can open as it untucks. Its new labels need to slide in with the glass.
        .geometryGroup()
        .offset(dragOffset)
        .offset(tuckOffset(in: placement))
        .allowsHitTesting(!isTucked)
    }

    private var isTucked: Bool {
        if case .tucked = model.mode { true } else { false }
    }

    /// Where the partner is, while it is not where this person is. A tap goes there, unless a sheet
    /// over the app holds unsaved work, which nothing here may close. Just after the two meet, it
    /// says so before it goes.
    private func placePill(_ status: PresencePillStatus) -> AnyView? {
        if status.hasJustMet {
            return AnyView(
                PresencePlacePill(content: .withYou, wraps: dynamicTypeSize.isAccessibilitySize)
                    .transition(reduceMotion ? .opacity : .paeoniaPop)
            )
        }
        guard let place = status.pill else { return nil }
        let title = place.pillTitle(topicTitle: model.topicTitle(place))
        return AnyView(
            PresencePlacePill(
                content: .place(place, title: title),
                open: coversHoldUnsavedWork ? nil : { open(.place(place)) },
                wraps: dynamicTypeSize.isAccessibilitySize
            )
            .transition(reduceMotion ? .opacity : .paeoniaPop)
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
    private func islandContent(
        _ content: IslandContent, status: PresencePillStatus, edge: HorizontalEdge, width: CGFloat
    ) -> some View {
        switch content {
        case .none:
            EmptyView()
        case let .callout(callout):
            WidthCap(width) {
                PresenceCalloutContent(
                    callout: callout, partnerName: partnerName,
                    canOpen: !coversHoldUnsavedWork && callout.destination != nil, besideAvatar: true
                ) {
                    if let destination = callout.destination { open(destination, clearingNotice: true) }
                }
            }
        case .actions:
            PresenceActions(
                partnerName: partnerName, status: status, faceEdge: edge,
                messageChat: model.messageTarget, unreadChats: model.unreadChats.count,
                call: call, message: { open(.place(.chat($0))) }
            )
        case .place:
            Text(verbatim: model.status?.headline ?? "")
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 1 : 2)
                .padding(.horizontal, PaeoniaSpacing.space12)
        }
    }

    private func toggleCard(room: CGFloat) {
        if model.mode.isExpanded {
            model.collapse()
        } else if room >= PaeoniaSpacing.buttonHeight + PaeoniaSpacing.space16 {
            model.expandStatusCard()
        } else if coversHoldUnsavedWork, let partnerStatus,
                  let editor = Array(PaeoniaAppWindow.presentedControllers).last {
            // With no room above the keyboard, keep the unsaved editor underneath the sheet.
            let sheet = PartnerStatusSheet(status: partnerStatus, partnerName: partnerName, locationCapturedAt: nil)
            let controller = UIHostingController(rootView: sheet)
            controller.overrideUserInterfaceStyle = .dark
            editor.present(controller, animated: true)
        } else {
            open(.partnerStatus)
        }
    }

    private func face(_ status: PresencePillStatus, in placement: CallBubblePlacement, room: CGFloat) -> some View {
        let pill = coversHoldUnsavedWork ? nil : status.pill
        return PresenceAvatar(participants: overlay.participants, isAway: status.isAway)
            .contentShape(Circle())
            .onTapGesture { toggleCard(room: room) }
            .gesture(drag(in: placement, holding: .whereTaken))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(status.accessibilityLabel(partnerName: partnerName)))
            .accessibilityHint(Text(model.mode.isExpanded ? .presenceStatusHide : .presenceAvatarAccessibilityHint))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { toggleCard(room: room) }
            .accessibilityAction(named: Text(.presenceActionTuck)) { model.tuck(overlay.spot.edge) }
            .accessibilityActions {
                if let pill {
                    Button(.presenceActionGoToPartner(partnerName)) { open(.place(pill)) }
                }
                if !coversHoldUnsavedWork {
                    Button(.homePartnerStatusTitle(partnerName)) { open(.partnerStatus) }
                }
            }
            .accessibilityIdentifier("presence.avatar")
    }

    /// The layer's own space, which stays put while the avatar moves under the finger.
    private static let layerSpace = "PresencePillLayer"

    /// Where the finger holds the face while it drags the avatar.
    private enum Hold {
        /// Where the finger took hold of the face.
        case whereTaken
        /// By its middle, for a drag that starts beside it on the capsule.
        case centered
    }

    /// The avatar follows the finger and settles against the edge it was thrown toward, where it was
    /// dropped along that edge. Only a push over the edge, or a hard fling at it, tucks it away.
    private func drag(in placement: CallBubblePlacement, holding hold: Hold) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(Self.layerSpace))
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                model.collapse()
                switch hold {
                case .whereTaken:
                    dragOffset = value.translation
                case .centered:
                    let face = placement.center(of: overlay.spot, bubble: PresenceAvatar.outerSize)
                    dragOffset = CGSize(width: value.location.x - face.x, height: value.location.y - face.y)
                }
            }
            .onEnded { value in
                let landing = placement.landing(
                    from: overlay.spot, translation: dragOffset, velocity: value.velocity,
                    bubble: PresenceAvatar.outerSize)
                withAnimation(motion) {
                    overlay.spot = landing.spot
                    if case let .tucked(spot) = landing { model.tuck(spot.edge) }
                    dragOffset = .zero
                }
            }
    }
}

// MARK: - Actions

private extension PresencePillLayer {
    /// The sheets and covers over the app close first, so what a tap opens shows on top. Call's night
    /// question is an alert under them in the app's window, so Call waits for them as well.
    func call() {
        model.collapse()
        AppCovers.close { [starter, partnerName] in starter?.start(partnerName: partnerName) }
    }

    /// A notice goes only once what it opens shows, because a sheet that gained unsaved work since
    /// the avatar last drew stays open and opens nothing.
    func open(_ destination: PresenceDestination, clearingNotice: Bool = false) {
        model.collapse()
        AppCovers.close { [model] in
            if clearingNotice { model.clearNotice() }
            model.open(destination)
        }
    }
}

// MARK: - Tucked away

private extension PresencePillLayer {
    /// Tucked away, the avatar sits just past its edge, shadow and all, and follows the tab along
    /// the edge. Pulled out of the tab, it is under the finger.
    func tuckOffset(in placement: CallBubblePlacement) -> CGSize {
        guard case let .tucked(edge, _) = model.mode else { return .zero }
        if case let .carrying(translation) = tabHold {
            return carriedOffset(edge: edge, translation: translation, in: placement)
        }
        let row = placement.center(of: overlay.spot, bubble: PresenceAvatar.outerSize)
        let alongEdge = tabHold == nil ? 0 : tabY(edge: edge, in: placement) - row.y
        return CGSize(width: pastEdge(edge, in: placement), height: alongEdge)
    }

    /// How far the avatar moves sideways to sit just past `edge`, shadow and all.
    func pastEdge(_ edge: HorizontalEdge, in placement: CallBubblePlacement) -> CGFloat {
        let face = PresenceAvatar.outerSize
        let row = placement.center(of: overlay.spot, bubble: face)
        let gap = edge == .leading ? row.x - face.width / 2 : placement.size.width - row.x - face.width / 2
        // Before the first layout reports the width, the face alone is the narrowest it can be.
        let hidden = gap + max(pillWidth, face.width) + PaeoniaSpacing.space16
        return edge == .leading ? -hidden : hidden
    }

    /// How far the avatar's face is from its spot while it hangs under the finger that took hold of
    /// the tab at `edge` and moved by `translation`.
    func carriedOffset(edge: HorizontalEdge, translation: CGSize, in placement: CallBubblePlacement) -> CGSize {
        let row = placement.center(of: overlay.spot, bubble: PresenceAvatar.outerSize)
        let width = PresenceTab.size.width
        let tabX = edge == .leading ? width / 2 : placement.size.width - width / 2
        return CGSize(width: tabX + translation.width - row.x, height: translation.height)
    }

    /// A drag on the tab slides it along its edge until it pulls in from the edge. Then the avatar
    /// comes out under the finger and the tab goes, because the avatar is what the finger holds.
    enum TabHold: Equatable {
        case sliding(height: CGFloat)
        case carrying(CGSize)

        var isCarrying: Bool {
            if case .carrying = self { true } else { false }
        }
    }

    /// Where the tab sits along its edge: at the avatar's height, or where the finger slides it.
    func tabY(edge: HorizontalEdge, in placement: CallBubblePlacement) -> CGFloat {
        let y = placement.center(of: overlay.spot, bubble: PresenceAvatar.outerSize).y
        guard case let .sliding(height) = tabHold else { return y }
        return placement.center(
            of: CallBubbleSpot(edge: edge, height: .center(y + height)), bubble: PresenceAvatar.outerSize).y
    }

    func tab(edge: HorizontalEdge, hasWaitingNotice: Bool, in placement: CallBubblePlacement) -> some View {
        let width = PaeoniaSpacing.compactButtonHeight
        let y = placement.center(of: overlay.spot, bubble: PresenceAvatar.outerSize).y
        let x = edge == .leading ? width / 2 : placement.size.width - width / 2
        let pastEdge = (width + PaeoniaSpacing.space16) * (edge == .leading ? -1 : 1)
        return PresenceTab(edge: edge, partnerName: partnerName, hasWaitingNotice: hasWaitingNotice)
            .frame(width: width, alignment: edge == .leading ? .leading : .trailing)
            .contentShape(Rectangle())
            .opacity(tabHold?.isCarrying == true ? 0 : 1)
            .animation(Self.tabFade, value: tabHold?.isCarrying == true)
            .onTapGesture { model.untuck() }
            .accessibilityAddTraits(.isButton)
            .gesture(tabDrag(edge: edge, fromY: y, in: placement))
            .accessibilityAction { model.untuck() }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.tabFrame = $0 }
            .position(x: x, y: tabY(edge: edge, in: placement))
            // It slides out of the edge once the avatar has gone past it, and goes as soon as the
            // avatar comes out.
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .offset(x: pastEdge).animation(PaeoniaMotion.callOverlay.delay(0.15)),
                removal: .opacity.animation(Self.tabFade)
            ))
    }

    static let tabFade = PaeoniaMotion.buttonPress

    /// The tab slides up and down its edge with the finger and stays where it is dropped. A pull in
    /// from the edge takes the avatar out under the finger, and it settles as it does after a drag
    /// of its own, which tucks it away again only when it goes back over the edge.
    func tabDrag(edge: HorizontalEdge, fromY y: CGFloat, in placement: CallBubblePlacement) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .updating($isDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                let inward = edge == .leading ? value.translation.width : -value.translation.width
                if tabHold?.isCarrying == true {
                    tabHold = .carrying(value.translation)
                } else if inward > PresenceTab.size.width / 2 {
                    // The avatar jumps from past the edge to the finger.
                    withAnimation(reduceMotion ? nil : Self.pullOut) { tabHold = .carrying(value.translation) }
                } else {
                    tabHold = .sliding(height: value.translation.height)
                }
            }
            .onEnded { value in
                guard tabHold?.isCarrying == true else {
                    let dropped = placement.settledHeight(
                        y + value.translation.height, bubble: PresenceAvatar.outerSize)
                    withAnimation(motion) {
                        overlay.spot = CallBubbleSpot(edge: edge, height: dropped)
                        tabHold = nil
                    }
                    return
                }
                let carried = carriedOffset(edge: edge, translation: value.translation, in: placement)
                let landing = placement.landing(
                    from: overlay.spot, translation: carried, velocity: value.velocity,
                    bubble: PresenceAvatar.outerSize)
                withAnimation(motion) {
                    overlay.spot = landing.spot
                    if case let .tucked(spot) = landing { model.tuck(spot.edge) } else { model.untuck() }
                    tabHold = nil
                }
            }
    }

    static let pullOut = Animation.spring(duration: 0.2, bounce: 0)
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
