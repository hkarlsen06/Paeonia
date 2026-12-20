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
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(PartnerStatusModel.self) private var partnerStatus: PartnerStatusModel?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @GestureState var isDragging = false
    @State var held: PartnerPosition?
    @State private var dragOffset = CGSize.zero
    /// What a drag on the tab is doing, while one is under way.
    @State var tabHold: TabHold?
    /// The avatar's width with the pill under it, which it slides past its edge to tuck away.
    @State var pillWidth: CGFloat = 0
    /// The avatar has come in from its edge. It waits past the edge until the layer first shows,
    /// unless a call's bubble or ring turns into it.
    @State private var hasEntered: Bool

    init(overlay: CallOverlayModel) {
        self.overlay = overlay
        _hasEntered = State(initialValue: overlay.previousShownLayer != .hidden)
    }

    var model: PartnerPresenceModel { overlay.presence }
    var partnerName: String { overlay.participants.partnerName }
    /// A sheet under the avatar holds unsaved work, so nothing here may close it. The avatar asks
    /// each time it changes, and a tap that would close the sheet asks again.
    private var coversHoldUnsavedWork: Bool { AppCovers.holdUnsavedWork }

    var motion: Animation? {
        reduceMotion ? nil : PaeoniaMotion.callOverlay
    }

    var body: some View {
        GeometryReader { proxy in
            let standard = overlay.placement(in: proxy)
            let placement = usesToolbar ? standard.fittingToolbarAvatar() : standard
            let result = position(in: placement)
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
                    if let edge = tuckedEdge {
                        tab(edge: edge, hasWaitingNotice: hasPendingNotice, in: placement)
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
            .onChange(of: result, initial: true) { _, result in overlay.showAvatar(at: result) }
            .movingPartner(in: placement.layout, held: isDragging, reduceMotion: reduceMotion)
            .offset(x: hasEntered || reduceMotion ? 0 : pastEdge(overlay.spot.edge, in: placement))
            .opacity(hasEntered || !reduceMotion ? 1 : 0)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.avatarLayerFrame = $0 }
        .coordinateSpace(.named(Self.layerSpace))
        .animation(motion, value: model.mode)
        .animation(motion, value: model.status)
        .animation(motion, value: model.unreadChats.count)
        .animation(motion, value: overlay.avatarNeedsTab)
        .onChange(of: isDragging) { _, dragging in
            // A system gesture can cancel either drag without calling onEnded.
            guard !dragging, dragOffset != .zero || tabHold != nil else { return }
            withAnimation(motion) {
                held = nil
                dragOffset = .zero
                tabHold = nil
            }
        }
        // Over a cover, the avatar first shows as its tab, without going there.
        .onAppear {
            var appearing = Transaction()
            appearing.disablesAnimations = true
            withTransaction(appearing) { AppCovers.update(overlay) }
            if !hasEntered {
                withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : motion) { hasEntered = true }
            }
        }
        .followingAvatarCovers(overlay)
        .onDisappear {
            overlay.avatarSpot = nil
            overlay.isDocked = false
            overlay.avatarNeedsTab = false
            model.coversClosed()
        }
        .onChange(of: model.mode.isExpanded) { _, expanded in
            if expanded { PaeoniaHaptics.menuOpened() }
        }
        // The window's layer stays the same, so VoiceOver hears of a new notice only from here.
        .onChange(of: model.mode.shownNotice) { _, notice in
            guard let notice else { return }
            AccessibilityNotification.Announcement(notice.callout.accessibilityLabel(partnerName: partnerName)).post()
        }
    }
}

// MARK: - The avatar, its notice and its toolbar

extension PresencePillLayer {
    // Keep the toolbar buttons in place while a wider notice or card opens below them.
    private var usesToolbar: Bool {
        overlay.toolbarAvatarEdge != nil && !model.mode.isExpanded && model.status?.callout == nil
    }

    func position(in placement: CallBubblePlacement) -> PartnerPosition {
        held ?? placement.position(.avatar, float: overlay.bubble, base: PresenceAvatar.outerSize)
    }

    private var hasPendingNotice: Bool {
        if case let .tucked(_, pending) = model.mode, pending != nil { return true }
        return model.mode.shownNotice != nil || !model.unreadChats.isEmpty
    }

    var tuckedEdge: HorizontalEdge? {
        if case let .tucked(edge, _) = model.mode { return edge }
        return overlay.avatarNeedsTab && !model.mode.isExpanded ? overlay.spot.edge : nil
    }

    func reveal(in placement: CallBubblePlacement) {
        if overlay.avatarNeedsTab {
            if placement.area.height < PresenceAvatar.outerSize.height {
                model.expandStatusCard()
                return
            }
            overlay.bubble.choose(position(in: placement).spot, in: placement.layout)
        }
        model.untuck()
    }

    /// The avatar's capsule against its edge, with the pill that says where the partner is under it,
    /// or over it near the bottom of the screen. A notice or the buttons widen the capsule toward the
    /// middle of the screen, and the face stays where it is. The pill waits while they show, because
    /// the toolbar says the place too.
    private func pill(_ status: PresencePillStatus, in placement: CallBubblePlacement) -> some View {
        let result = position(in: placement)
        let spot = result.spot
        let center = placement.center(of: spot, bubble: PresenceAvatar.outerSize)
        let rowHeight = PresenceAvatar.outerSize.height
        let downward = placement.growsDownward(fromY: center.y, rowHeight: rowHeight)
        let content = islandContent(status)
        let usePortrait = overlay.playerOpensCard && overlay.portraitDrag == nil
        let island = island(status, in: placement, spot: spot, content: content)
        let placePill = content == .none ? placePill(status) : nil
        return VStack(alignment: spot.edge == .leading ? .leading : .trailing, spacing: 0) {
            if !downward, !usePortrait, let placePill { placePill }
            HStack(spacing: PaeoniaSpacing.space8) {
                if usePortrait, !spot.isLeading, let placePill { placePill }
                if usePortrait {
                    // Keep the timed indicator in this window. Putting its timeline inside
                    // the measured player row continually invalidates the navigation layout.
                    Color.clear
                        .frame(width: rowHeight, height: rowHeight)
                        .modifier(PresenceAvailability(
                            isAway: status.isAway, unreadChats: model.unreadChats.count, showsActions: false))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else {
                    island.scaleEffect(result.scale)
                }
                if usePortrait, spot.isLeading, let placePill { placePill }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.avatarRowFrame = $0 }
            if downward, !usePortrait, let placePill { placePill }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.avatarFrame = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pillWidth = $0 }
        .placed(at: spot, rowHeight: rowHeight, in: placement)
        .offset(overlay.portraitDrag ?? dragOffset)
        .offset(tuckOffset(in: placement))
        .allowsHitTesting(!isTucked)
    }

    private func island(
        _ status: PresencePillStatus, in placement: CallBubblePlacement, spot: CallBubbleSpot,
        content: IslandContent
    ) -> some View {
        let center = placement.center(of: spot, bubble: PresenceAvatar.outerSize)
        let rowHeight = PresenceAvatar.outerSize.height
        let downward = placement.growsDownward(fromY: center.y, rowHeight: rowHeight)
        let expanded = model.mode.isExpanded
        let room = (downward ? placement.area.maxY - center.y : center.y - placement.area.minY) - rowHeight / 2
        let width = placement.area.width / 2 + abs(center.x - placement.area.midX) + rowHeight / 2
        return PresenceIsland(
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
    }

    private var isTucked: Bool {
        tuckedEdge != nil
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
            Text(verbatim: status.isAway && partnerStatus != nil ? partnerName : status.headline)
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

    private func face(
        _ status: PresencePillStatus, in placement: CallBubblePlacement, room: CGFloat
    ) -> some View {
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
            .accessibilityAction(named: Text(.presenceActionTuck)) { model.tuck(position(in: placement).edge) }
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
                if held == nil { held = position(in: placement) }
                model.collapse()
                switch hold {
                case .whereTaken:
                    dragOffset = value.translation
                case .centered:
                    let face = placement.center(of: position(in: placement).spot, bubble: PresenceAvatar.outerSize)
                    dragOffset = CGSize(width: value.location.x - face.x, height: value.location.y - face.y)
                }
            }
            .onEnded { value in
                let landing = placement.landing(
                    from: position(in: placement).spot, translation: dragOffset, velocity: value.velocity,
                    bubble: PresenceAvatar.outerSize)
                withAnimation(motion) {
                    overlay.bubble.choose(landing.spot, in: placement.layout)
                    held = nil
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
