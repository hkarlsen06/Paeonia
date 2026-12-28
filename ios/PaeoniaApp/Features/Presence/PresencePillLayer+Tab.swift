import SwiftUI

// MARK: - Tucked away

extension PresencePillLayer {
    /// Tucked away, the avatar sits just past its edge, shadow and all, and follows the tab along
    /// the edge. Pulled out of the tab, it is under the finger.
    func tuckOffset(in layout: AvatarLayout) -> CGSize {
        guard let edge = tuckedEdge else { return .zero }
        let placement = layout.placement
        if case let .carrying(translation) = tabHold {
            return carriedOffset(
                edge: edge, translation: translation, in: placement, tabY: tabY(edge: edge, in: layout))
        }
        if model.isTuckedByCover { return reduceMotion ? .zero : wayToTab(edge: edge, in: layout) }
        let row = placement.center(of: position(in: placement).spot, bubble: PresenceAvatar.outerSize)
        let alongEdge = tabY(edge: edge, in: layout) - row.y
        return CGSize(width: pastEdge(edge, in: placement), height: alongEdge)
    }

    /// From the avatar's place to its tab's. A cover turns one into the other on the way, so they move as one
    /// thing, with the avatar's round side where the tab's is.
    private func wayToTab(edge: HorizontalEdge, in layout: AvatarLayout) -> CGSize {
        let placement = layout.placement
        let row = placement.center(of: position(in: placement).spot, bubble: PresenceAvatar.outerSize)
        let inward = PresenceTab.size.width - PresenceAvatar.outerSize.width * layout.position.scale / 2
        let x = edge == .leading ? inward : placement.size.width - inward
        return CGSize(width: x - row.x, height: tabY(edge: edge, in: layout) - row.y)
    }

    /// How far the avatar moves sideways to sit just past `edge`, shadow and all.
    func pastEdge(_ edge: HorizontalEdge, in placement: CallBubblePlacement) -> CGFloat {
        let face = PresenceAvatar.outerSize
        let row = placement.center(of: position(in: placement).spot, bubble: face)
        let gap = edge == .leading ? row.x - face.width / 2 : placement.size.width - row.x - face.width / 2
        // Before the first layout reports the width, the face alone is the narrowest it can be.
        let hidden = gap + max(pillWidth, face.width) + PaeoniaSpacing.space16
        return edge == .leading ? -hidden : hidden
    }

    /// How far the avatar's face is from its spot while it hangs under the finger that took hold of
    /// the tab at `edge` and moved by `translation`.
    func carriedOffset(
        edge: HorizontalEdge, translation: CGSize, in placement: CallBubblePlacement, tabY: CGFloat
    ) -> CGSize {
        let row = placement.center(of: position(in: placement).spot, bubble: PresenceAvatar.outerSize)
        let width = PresenceTab.size.width
        let tabX = edge == .leading ? width / 2 : placement.size.width - width / 2
        return CGSize(width: tabX + translation.width - row.x, height: tabY + translation.height - row.y)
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
    func tabY(edge: HorizontalEdge, in layout: AvatarLayout) -> CGFloat {
        let y = restingTabY(edge: edge, in: layout)
        guard case let .sliding(height) = tabHold else { return y }
        return layout.tabPlacement.center(
            of: CallBubbleSpot(edge: edge, height: .center(y + height)), bubble: PresenceAvatar.outerSize).y
    }

    func restingTabY(edge: HorizontalEdge, in layout: AvatarLayout) -> CGFloat {
        guard !layout.holdsTab else { return layout.tabStart }
        let placement = layout.tabPlacement
        // A tab slid along its edge over this cover stays where it was dropped.
        let wasSlid = placement.layout.currentVisit.flatMap { overlay.bubble.adjustments[$0]?.spot } != nil
        let y = wasSlid ? position(in: placement).center.y : layout.tabStart
        return placement.avatarTabHeight(at: y, edge: edge, isChosen: wasSlid || overlay.spot.height != .top)
    }

    func tab(edge: HorizontalEdge, hasWaitingNotice: Bool, in layout: AvatarLayout) -> some View {
        let placement = layout.tabPlacement
        // Over a cover it takes no more taps than it shows, because the cover's own buttons are close to it.
        let width = placement.layout.isCover ? PresenceTab.size.width : PaeoniaSpacing.compactButtonHeight
        let y = restingTabY(edge: edge, in: layout)
        let x = edge == .leading ? width / 2 : placement.size.width - width / 2
        let pastEdge = (width + PaeoniaSpacing.space16) * (edge == .leading ? -1 : 1)
        return PresenceTab(edge: edge, partnerName: partnerName, hasWaitingNotice: hasWaitingNotice)
            .frame(width: width, alignment: edge == .leading ? .leading : .trailing)
            .contentShape(Rectangle())
            .opacity(tabHold?.isCarrying == true ? 0 : 1)
            .animation(Self.tabFade, value: tabHold?.isCarrying == true)
            .onTapGesture { reveal(in: placement) }
            .accessibilityAddTraits(.isButton)
            .gesture(tabDrag(edge: edge, fromY: y, in: placement))
            .accessibilityAction { reveal(in: placement) }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.tabFrame = $0 }
            .onChange(of: model.isTuckedByCover ? y : nil, initial: true) { _, y in coverTabY = y }
            .position(x: x, y: tabY(edge: edge, in: layout))
            .transition(tabTransition(edge: edge, pastEdge: pastEdge, in: layout))
    }

    private func tabTransition(edge: HorizontalEdge, pastEdge: CGFloat, in layout: AvatarLayout) -> AnyTransition {
        guard !reduceMotion else { return .opacity.animation(Self.tabFade) }
        guard model.isTuckedByCover else {
            // It slides out of the edge once the avatar has gone past it, and goes as soon as the
            // avatar comes out.
            return .asymmetric(
                insertion: .offset(x: pastEdge).animation(PaeoniaMotion.callOverlay.delay(0.15)),
                removal: .opacity.animation(Self.tabFade))
        }
        let way = wayToTab(edge: edge, in: layout)
        let travel = AnyTransition.offset(x: -way.width, y: -way.height).animation(PaeoniaMotion.callOverlay)
        return .asymmetric(
            insertion: travel.combined(with: .opacity.animation(Self.tabFade.delay(Self.tabTurnDelay))),
            removal: travel.combined(with: .opacity.animation(Self.tabFade)))
    }

    static let tabFade = PaeoniaMotion.buttonPress
    /// On its way to the edge, the avatar is itself until it is nearly there.
    static let tabTurnDelay: TimeInterval = 0.14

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
                        overlay.bubble.choose(CallBubbleSpot(edge: edge, height: dropped), in: placement.layout)
                        if overlay.avatarNeedsTab { model.tuck(edge) }
                        tabHold = nil
                    }
                    return
                }
                let carried = carriedOffset(
                    edge: edge, translation: value.translation, in: placement, tabY: y)
                let landing = placement.landing(
                    from: position(in: placement).spot, translation: carried, velocity: value.velocity,
                    bubble: PresenceAvatar.outerSize)
                withAnimation(motion) {
                    overlay.bubble.choose(landing.spot, in: placement.layout)
                    held = nil
                    if case let .tucked(spot) = landing { model.tuck(spot.edge) } else { model.untuck() }
                    tabHold = nil
                }
            }
    }

    static let pullOut = Animation.spring(duration: 0.2, bounce: 0)
}
