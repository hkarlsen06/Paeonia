import SwiftUI
import UIKit

/// Places the partner's avatar at the call bubble's spot (`CallBubblePlacement`), or as a tab at its
/// edge while it is tucked away. A notice widens the capsule. A tap opens the partner's status
/// and actions around the face (`PresenceIsland`). A drag moves it along any edge of the
/// screen, as it moves the call's windows. While something over the app needs its place the avatar
/// waits as the tab at its side (`AvatarStanding`).
struct PresencePillLayer: View {
    let overlay: CallOverlayModel

    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(PartnerStatusModel.self) private var partnerStatus: PartnerStatusModel?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.callMorph) var callMorph
    @GestureState var isDragging = false
    @State var held: PartnerPosition?
    @State private var dragOffset = CGSize.zero
    /// What a drag on the tab is doing, while one is under way.
    @State var tabHold: TabHold?
    /// The avatar's width with the pill under it, which it slides past its edge to tuck away.
    @State var pillWidth: CGFloat = 0
    /// The height of the tab that a cover tucked the avatar into. It stays there until it would hide something
    /// or turns back into the avatar.
    @State var coverTabY: CGFloat?
    /// Where the avatar stands until a cover that just started to open has been measured.
    @State private var lastStanding = AvatarStanding()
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
            let standing = overlay.surroundings.isMeasuring ? lastStanding : overlay.avatarStanding(in: proxy)
            let layout = avatarLayout(in: proxy, standing: standing)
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
                        tab(edge: edge, hasWaitingNotice: hasPendingNotice, in: layout)
                            // Tucked at the other edge, it comes out of that edge, not across the screen.
                            .id(edge)
                    }
                    avatar(status, in: layout)
                }
            }
            // A toolbar face fades in where the bar measured it. Only a floating
            // face needs to travel in from the edge.
            .onChange(of: layout.position, initial: true) { _, result in overlay.showAvatar(at: result) }
            .onChange(of: layout.standsInPicture, initial: true) { _, stands in
                overlay.surroundings.avatarIsInPicture = stands
            }
            .onChange(of: layout.placement.toolbarAvatar != nil, initial: true) { _, isIn in
                overlay.avatarIsInToolbar = isIn
            }
            .onChange(of: toolbarCard(in: layout)) { _, card in overlay.toolbarCard = card }
            .onChange(of: standing, initial: true) { old, new in stand(new, animated: old != new) }
            .movingPartner(in: layout.placement.layout, held: isDragging, panel: panelDrag, reduceMotion: reduceMotion)
            .offset(x: hasEntered || reduceMotion || layout.placement.toolbarAvatar != nil
                ? 0 : pastEdge(overlay.spot.edge, in: layout.placement))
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
        .onAppear {
            if !hasEntered {
                withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : motion) { hasEntered = true }
            }
        }
        .onChange(of: overlay.surroundings.isCovered) { _, isCovered in
            if isCovered { model.collapse() }
        }
        .onDisappear {
            overlay.avatarSpot = nil
            overlay.surroundings.avatarIsInPicture = false
            overlay.isDocked = false
            overlay.avatarIsInToolbar = false
            overlay.toolbarCard = nil
            overlay.avatarNeedsTab = false
            model.hasRoomForAvatar = true
            model.makeRoom(at: nil)
        }
        .onChange(of: model.mode.isExpanded) { _, expanded in
            if expanded { PaeoniaHaptics.menuOpened() }
        }
        // The window's layer stays the same, so VoiceOver hears of a new notice only from here.
        .onChange(of: model.mode.shownNotice) { _, notice in
            guard let notice else { return }
            ScreenAnnouncement(notice.callout.accessibilityLabel(partnerName: partnerName)).post()
        }
    }
}

// MARK: - The avatar, its notice and its toolbar

extension PresencePillLayer {
    private var panelDrag: PartnerOverlayScene.Slide { overlay.surroundings.panelDrag }

    /// Tucked away for a cover, the avatar keeps its place, so it leaves from there and comes back to it.
    private func avatarLayout(in proxy: GeometryProxy, standing: AvatarStanding) -> AvatarLayout {
        var layout = avatarLayout(in: overlay.placement(in: proxy, over: standing.ground))
        if panelDrag.progress > 0, layout.placement.layout.visit == .gameChat {
            // The game chat's panel is on its way down with the finger, and the avatar to its place in the game.
            let game = avatarLayout(in: overlay.placement(in: proxy, over: standing.ground, underPanel: true))
            layout.position = layout.position.moved(toward: game.position, by: panelDrag.progress)
        }
        // A tab that was there before a pop-up stays there.
        let hadTab = model.isPutAway || layout.position.needsTab
        if hadTab { layout.tabStart = layout.placement.tabHeight(at: layout.tabStart, edge: overlay.spot.edge) }
        layout.tabPlacement = overlay.placement(in: proxy, over: hadTab ? .underPopup : .front)
        if model.isTuckedByCover, let coverTabY {
            layout.tabStart = coverTabY
            layout.holdsTab = standing.tuckEdge == nil || overlay.surroundings.isMeasuring
        }
        return layout
    }

    /// Over a cover, the avatar first shows as its tab, without going there.
    private func stand(_ standing: AvatarStanding, animated: Bool) {
        var transaction = Transaction()
        transaction.disablesAnimations = !animated
        withTransaction(transaction) {
            lastStanding = standing
            if standing.tuckEdge == nil { coverTabY = nil }
            model.makeRoom(at: standing.tuckEdge)
        }
    }

    /// In a toolbar the avatar's floating spot still anchors the layout, for a notice that moves it there.
    /// The open card grows from the toolbar, so the face stays where it was tapped.
    private func avatarLayout(in standard: CallBubblePlacement) -> AvatarLayout {
        let floating = position(in: standard)
        let normal = AvatarLayout(
            placement: standard, tabPlacement: standard, tabStart: floating.center.y,
            position: floating, anchor: floating)
        guard let edge = overlay.toolbarAvatarEdge, model.mode.isExpanded || model.status?.callout == nil else {
            return normal
        }
        let compact = standard.fittingToolbarAvatar(at: edge)
        guard compact.toolbarAvatar != nil else { return normal }
        let docked = position(in: compact)
        // In the partner's picture on the other side, the card grows from there.
        return AvatarLayout(
            placement: compact, tabPlacement: compact, tabStart: docked.center.y,
            position: docked, anchor: docked.edge == floating.edge ? floating : docked,
            standsInPicture: compact.layout.partnerPicture != nil)
    }

    /// Where the open card lies across a toolbar, from side to side. Nil while it opens anywhere else.
    private func toolbarCard(in layout: AvatarLayout) -> ClosedRange<CGFloat>? {
        guard model.mode.isExpanded, layout.placement.toolbarAvatar != nil else { return nil }
        let face = PresenceAvatar.outerSize.width * layout.position.scale / 2
        let width = cardWidth(in: layout) - 2 * PresenceAvatar.glassInset(scale: layout.position.scale)
        let x = overlay.avatarLayerFrame.minX + layout.position.center.x
        return layout.position.edge == .leading ? x - face ... x - face + width : x + face - width ... x + face
    }

    /// The width of the open card, with the room a toolbar's smaller glass leaves around it.
    private func cardWidth(in layout: AvatarLayout) -> CGFloat {
        min(islandWidth(in: layout), PresenceStatusPanel.width)
    }

    /// As wide as anything beside the face can get.
    private func islandWidth(in layout: AvatarLayout) -> CGFloat {
        let area = layout.placement.area
        return area.width / 2 + abs(layout.position.center.x - area.midX) + PresenceAvatar.outerSize.width / 2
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
        // The app's toolbar makes room for the avatar in the same movement.
        withAnimation(motion) { model.untuck() }
    }

    /// A new activity briefly appears below the avatar, or above it near the bottom of the screen.
    /// A notice or the buttons widen the capsule toward the middle of the screen.
    func pill(_ status: PresencePillStatus, in layout: AvatarLayout) -> some View {
        let placement = layout.placement
        let result = layout.position
        let spot = result.spot
        let center = placement.center(of: spot, bubble: PresenceAvatar.outerSize)
        let rowHeight = PresenceAvatar.outerSize.height
        let downward = placement.growsDownward(fromY: center.y, rowHeight: rowHeight)
        let content = islandContent(status, in: placement)
        let usePortrait = overlay.playerOpensCard && overlay.portraitDrag == nil
        let anchor = PresencePlacePill.AvatarAnchor(edge: spot.edge, belowFace: downward, faceScale: result.scale)
        let placePill = content == .none ? placePill(status, avatar: usePortrait ? nil : anchor) : nil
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
                            partner: status.presence, unreadChats: model.unreadChats.count, showsActions: false,
                            hasNameBelow: true))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else {
                    island(status, in: layout, content: content)
                }
                if usePortrait, spot.isLeading, let placePill { placePill }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.avatarRowFrame = $0 }
            if downward, !usePortrait, let placePill { placePill }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.avatarFrame = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pillWidth = $0 }
        .padding(layout.insets)
        .placed(at: layout.anchor.spot, rowHeight: rowHeight, in: placement)
        .offset(overlay.portraitDrag ?? dragOffset)
        .offset(tuckOffset(in: layout))
        .allowsHitTesting(!isTucked)
    }

    private func island(_ status: PresencePillStatus, in layout: AvatarLayout, content: IslandContent) -> some View {
        let placement = layout.placement
        let spot = layout.position.spot
        let center = placement.center(of: spot, bubble: PresenceAvatar.outerSize)
        let rowHeight = PresenceAvatar.outerSize.height
        let downward = placement.growsDownward(fromY: center.y, rowHeight: rowHeight)
        let expanded = model.mode.isExpanded
        let room = (downward ? placement.area.maxY - center.y : center.y - placement.area.minY) - rowHeight / 2
        return PresenceIsland(
            faceEdge: spot.edge, faceRow: downward ? .top : .bottom, faceScale: layout.position.scale,
            showsContent: content != .none, holdsSentence: content == .callout(.partnerSeesYou),
            coversButtons: content.isPill, expanded: expanded,
            rowDrag: drag(in: placement, holding: .centered)) {
            islandContent(content, width: islandWidth(in: layout) - rowHeight, in: layout)
        } face: {
            face(status, in: placement, room: room).modifier(PresenceAvailability(
                partner: status.presence, unreadChats: model.unreadChats.count, showsActions: content.showsActions,
                hasLineBelow: expanded && downward))
        } details: {
            if expanded, let partnerStatus {
                PresenceStatusPanel(
                    partnerName: partnerName, status: partnerStatus, presence: status,
                    downward: downward, room: room, open: content.showsActions ? { open($0) } : nil)
                    .transition(reduceMotion ? .opacity : AnyTransition(
                        PresenceStatusReveal(faceEdge: spot.edge, downward: downward)))
            }
        }
        .frame(width: expanded ? cardWidth(in: layout) : nil)
    }

    var isTucked: Bool {
        tuckedEdge != nil
    }

    private func placePill(_ status: PresencePillStatus, avatar: PresencePlacePill.AvatarAnchor?) -> AnyView? {
        guard let content = pillContent(status) else { return nil }
        let pill = PresencePlacePill(
            content: content, open: pillAction(content), wraps: dynamicTypeSize.isAccessibilitySize, avatar: avatar)
        return AnyView(pill.transition(content == .withYou && !reduceMotion ? .paeoniaPop : .opacity))
    }

    private func pillContent(_ status: PresencePillStatus) -> PresencePlacePill.Content? {
        if status.hasJustMet { return .withYou }
        return status.pill.map { .place($0, title: $0.pillTitle(topicTitle: model.topicTitle($0))) }
    }

    /// A tap joins the partner unless an editor holds unsaved work.
    private func pillAction(_ content: PresencePlacePill.Content) -> (() -> Void)? {
        guard case let .place(place, _) = content, !coversHoldUnsavedWork else { return nil }
        return { open(.place(place)) }
    }

    /// What the capsule holds beside the face.
    private enum IslandContent: Equatable {
        case none
        case callout(PresenceCallout)
        /// In a game's bar, what the pill under the face says elsewhere.
        case pill(PresencePlacePill.Content)
        case actions
        /// The name takes the buttons' place when an editor must stay open.
        case name

        var showsActions: Bool {
            if case .actions = self { true } else { false }
        }

        var isPill: Bool {
            if case .pill = self { true } else { false }
        }
    }

    /// The open toolbar shows the buttons, and otherwise a callout shows while there is one.
    private func islandContent(_ status: PresencePillStatus, in placement: CallBubblePlacement) -> IslandContent {
        if model.mode.isExpanded { return coversHoldUnsavedWork ? .name : .actions }
        if let callout = status.callout { return .callout(callout) }
        // A game's first line starts right under its bar, so nothing may hang from the face there.
        guard placement.toolbarAvatar != nil, model.viewer.gameChat != nil else { return .none }
        return pillContent(status).map(IslandContent.pill) ?? .none
    }

    @ViewBuilder
    private func islandContent(_ content: IslandContent, width: CGFloat, in layout: AvatarLayout) -> some View {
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
        case let .pill(content):
            PresencePlacePill(content: content, open: pillAction(content), isInCapsule: true)
        case .actions:
            PresenceActions(
                faceEdge: layout.position.spot.edge,
                margin: PresenceAvatar.glassInset(scale: layout.position.scale) + PaeoniaSpacing.space12,
                partnerName: partnerName, messageChat: model.messageTarget, unreadChats: model.unreadChats.count,
                call: call, message: { open(.place(.chat($0))) }
            )
        case .name:
            Text(verbatim: partnerName)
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
        let destination = coversHoldUnsavedWork ? nil : status.joinablePlace
        let showingLaunchPhoto = !hasEntered && placement.toolbarAvatar != nil && !reduceMotion
        return PresenceAvatar(overlay: overlay, isAway: status.isAway || showingLaunchPhoto)
            .contentShape(Circle())
            .onTapGesture { toggleCard(room: room) }
            .gesture(drag(in: placement, holding: .whereTaken))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(status.accessibilityLabel(partnerName: partnerName)))
            .accessibilityHint(Text(model.mode.isExpanded ? .presenceStatusHide : .presenceAvatarAccessibilityHint))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { toggleCard(room: room) }
            .accessibilityAction(named: Text(.presenceActionTuck)) {
                withAnimation(motion) { model.tuck(position(in: placement).edge) }
            }
            .accessibilityActions {
                if let destination {
                    Button(.presenceActionGoToPartner(partnerName)) { open(.place(destination)) }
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
