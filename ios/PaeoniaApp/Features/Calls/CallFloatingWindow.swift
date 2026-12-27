import SwiftUI

/// Where a floating window of the small call sits, how much it was pinched, and whether it waits
/// tucked away as a tab at the edge.
nonisolated struct CallFloat: Equatable {
    var spot: CallBubbleSpot
    /// Until the first pinch, video fills the space offered by the layout.
    var scale: CGFloat?
    var isTucked = false
    var isDisplaced = false
    var showsTab: Bool { isTucked || isDisplaced }

    struct Adjustment: Equatable {
        var spot: CallBubbleSpot?
        var scale: CGFloat?
    }

    // A chat or sheet can sit over another screen with its own manual adjustment.
    var adjustments: [PartnerOverlayLayout.Visit: Adjustment] = [:]

    mutating func choose(_ newSpot: CallBubbleSpot?, scale newScale: CGFloat? = nil, in layout: PartnerOverlayLayout) {
        if let visit = layout.currentVisit {
            if let newSpot { adjustments[visit, default: Adjustment()].spot = newSpot }
            if let newScale { adjustments[visit, default: Adjustment()].scale = newScale }
        } else {
            if let newSpot { spot = newSpot }
            if let newScale { scale = newScale }
        }
    }
}

/// One window of the small call, at its spot (`CallBubblePlacement`): the bubble, or the partner's
/// shared screen. A drag moves it, and it settles against the edge it is thrown toward: a side, at
/// the height it is dropped, or the top or bottom, where it is dropped across the screen. Pushed
/// into the side of the screen, it tucks away as a tab there (`PresenceTab`), which brings it back
/// out. A pinch on a window that `zooms` makes it bigger or smaller and moves it with the fingers at
/// the same time (`CallBubbleGesture`). `notices` hang off its top or bottom edge, toward the middle
/// of the screen.
struct CallFloatingWindow<Content: View, Notices: View>: View {
    let placement: CallBubblePlacement
    @Binding var float: CallFloat
    /// The window's size before a pinch, or nil for one that does not zoom, such as the voice bubble.
    let zoomBase: CGSize?
    var otherWindow: CGRect?
    var hasPlacePill = false
    var isShare = false
    let openFull: () -> Void
    let tabLabel: Text
    let tabIdentifier: String
    var hasWaitingNotice = false
    /// A symbol the tab shows while the window is tucked away (`PresenceTab.mark`).
    var tabMark: String?
    let frameChanged: (CGRect) -> Void
    let tabFrameChanged: (CGRect) -> Void
    /// The window at a scale, with VoiceOver's resize and the tuck it offers.
    @ViewBuilder let content: (
        _ scale: CGFloat, _ resize: @escaping (AccessibilityAdjustmentDirection) -> Void, _ tuck: @escaping () -> Void
    ) -> Content
    /// What hangs off the window, given whether it hangs below it.
    @ViewBuilder var notices: (_ below: Bool, _ spot: CallBubbleSpot) -> Notices

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset = CGSize.zero
    @State private var size = CGSize.zero
    @State private var noticeSize = CGSize.zero
    /// A geometry change while the person holds the video must not move it away from their fingers.
    @State private var held: PartnerPosition?
    @State private var pinch: CGFloat = 1
    /// How far the tab has been dragged up or down along its edge.
    @State private var tabDragHeight: CGFloat = 0

    private var motion: Animation? {
        reduceMotion ? nil : PaeoniaMotion.callOverlay
    }

    private var position: PartnerPosition { held ?? resolve(float) }

    private func resolve(_ candidate: CallFloat) -> PartnerPosition {
        let item: CallBubblePlacement.Item = isShare ? .share : (zoomBase == nil ? .voice : .video)
        return placement.position(
            item, float: candidate, base: zoomBase ?? size, avoiding: otherWindow, pillHeight: reservedForPill)
    }

    private var reservedForPill: CGFloat {
        hasPlacePill ? PresencePlacePill.height + PresencePlacePill.tapMargin : 0
    }

    /// Before the voice bubble has heard its own size, `position` is that of a window with none.
    private var unmeasured: CallWindowPlace.Unmeasured? {
        guard zoomBase == nil, size == .zero else { return nil }
        return .init(placement: placement, float: float, otherWindow: otherWindow, pillHeight: reservedForPill)
    }

    var body: some View {
        let result = position
        return ZStack {
            if float.isTucked || result.needsTab {
                tab(at: result)
            } else {
                window(at: result)
            }
        }
        .onChange(of: result.needsTab, initial: true) { _, needsTab in float.isDisplaced = needsTab }
        .movingPartner(in: placement.layout, held: held != nil, reduceMotion: reduceMotion)
    }

    private func window(at result: PartnerPosition) -> some View {
        let scales = Self.scales(for: zoomBase, in: placement)
        let below = placement.growsDownward(fromY: result.center.y, rowHeight: size.height)
        let window = content(
            pinch == 1 ? result.scale : clamp(result.scale * pinch, to: scales),
            { resize($0, at: result, within: scales) },
            { withAnimation(motion) { float.isTucked = true } }
        )
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        // The window passes every touch outside this frame to the app underneath.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frameChanged($0) }
        .overlay(alignment: Alignment(
            horizontal: result.spot.isLeading ? .leading : .trailing, vertical: below ? .bottom : .top
        )) {
            notices(below, result.spot)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { noticeSize = $0 }
                // No height of its own, so it hangs off the window's bottom or top edge.
                .frame(height: 0, alignment: below ? .top : .bottom)
                .offset(noticeOffset(at: result, below: below))
        }
        .gesture(CallBubbleGesture(zooms: zoomBase != nil) { translation, scale in
            if held == nil { held = result }
            dragOffset = translation
            pinch = scale
        } ended: { translation, scale, velocity in
            drop(from: held ?? result, translation: translation, scale: scale, velocity: velocity, within: scales)
        } cancelled: {
            withAnimation(motion) {
                dragOffset = .zero
                pinch = 1
                held = nil
            }
        })
        return CallWindowPlace(center: result.center, unmeasured: unmeasured) { window }
            .offset(dragOffset)
            .transition(.move(edge: result.spot.isLeading ? .leading : .trailing).combined(with: .opacity))
    }

    /// Notices can be wider than the bubble. Keep them inside the window even when the picture
    /// is centered between players or the person has dragged it along the top edge.
    private func noticeOffset(at result: PartnerPosition, below: Bool) -> CGSize {
        let area = placement.area
        let x = result.center.x
        let start = result.spot.isLeading ? x - size.width / 2 : x + size.width / 2 - noticeSize.width
        let ideal = result.docked ? x - noticeSize.width / 2 : start
        let left = max(area.minX, min(ideal, area.maxX - noticeSize.width))
        let edge = result.center.y + (below ? 1 : -1) * size.height / 2
        let top = below ? edge : edge - noticeSize.height
        let target = top + (below ? PaeoniaSpacing.space8 : -PaeoniaSpacing.space8)
        // Just us keeps the board mounted beneath it, but the board no longer bounds the pill.
        let onBoard = result.docked && placement.layout.slide == 0
        let bottom = onBoard ? min(area.maxY, placement.layout.video?.maxY ?? area.maxY) : area.maxY
        return CGSize(width: left - start, height: max(area.minY, min(target, bottom - noticeSize.height)) - top)
    }

    /// The tab sits at the window's height on the side it was pushed into.
    private func tab(at result: PartnerPosition) -> some View {
        let tabOnLeft = (otherWindow?.midX ?? 0) > placement.area.midX
        let edge = isShare && result.needsTab ? (tabOnLeft ? HorizontalEdge.leading : .trailing) : result.edge
        let width = PresenceTab.size.width
        let y = placement.tabHeight(at: result.center.y, edge: edge)
        let shownY = placement.center(
            of: CallBubbleSpot(edge: edge, height: .center(y + tabDragHeight)), bubble: PresenceTab.size).y
        return PresenceTab(
            edge: edge, label: tabLabel, identifier: tabIdentifier, hasWaitingNotice: hasWaitingNotice, mark: tabMark)
            .onTapGesture { untuck() }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { untuck() }
            .gesture(tabDrag(edge: edge, fromY: y))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tabFrameChanged($0) }
            .position(x: edge == .leading ? width / 2 : placement.size.width - width / 2, y: shownY)
            .transition(.move(edge: edge == .leading ? .leading : .trailing).combined(with: .opacity))
    }

    private func untuck() {
        withAnimation(motion) {
            var revealed = float
            revealed.isTucked = false
            if position.needsTab { revealed.choose(position.spot, in: placement.layout) }
            // Even a manual drop must clear the keyboard and the composer. Keep
            // the previous preference if only the full call is usable right now.
            if resolve(revealed).needsTab {
                openFull()
            } else {
                float = revealed
            }
        }
    }

    /// A window may grow until it fills most of the screen's width or all of the free area's height.
    static func scales(for base: CGSize?, in placement: CallBubblePlacement) -> ClosedRange<CGFloat> {
        let range = CallBubble.videoScales
        guard let base, base.width > 0, base.height > 0 else { return 1...1 }
        let fits = min(placement.area.width * 0.8 / base.width, placement.area.height / base.height)
        return range.lowerBound...max(range.lowerBound, min(range.upperBound, fits))
    }

    private func resize(
        _ direction: AccessibilityAdjustmentDirection, at result: PartnerPosition, within scales: ClosedRange<CGFloat>
    ) {
        let step: CGFloat = 0.25
        let scale = switch direction {
        case .increment: result.scale + step
        case .decrement: result.scale - step
        @unknown default: result.scale
        }
        withAnimation(motion) {
            float.choose(nil, scale: clamp(scale, to: scales), in: placement.layout)
        }
    }

    private func clamp(_ scale: CGFloat, to scales: ClosedRange<CGFloat>) -> CGFloat {
        min(max(scale, scales.lowerBound), scales.upperBound)
    }

    /// The window settles against the edge it was thrown toward, at the size the fingers left it. A
    /// push over the left or right edge, or a hard fling at it, tucks it away.
    private func drop(
        from start: PartnerPosition, translation: CGSize, scale: CGFloat, velocity: CGSize,
        within scales: ClosedRange<CGFloat>
    ) {
        let landing = placement.landing(
            from: start.spot, translation: translation, velocity: velocity, bubble: size)
        let chosen = scale == 1 ? nil : clamp(start.scale * scale, to: scales)
        withAnimation(motion) {
            let resizeOnly = chosen != nil && hypot(translation.width, translation.height) < PaeoniaSpacing.space12
            // Dragging a large automatic picture out of its column should not shrink it.
            // Never copy a temporary fit over the person's own pinch.
            let visit = placement.layout.currentVisit
            let preferred = visit.flatMap { float.adjustments[$0]?.scale } ?? float.scale
            let carry = start.docked && start.scale > 1 && preferred == nil ? start.scale : nil
            float.choose(resizeOnly ? nil : landing.spot, scale: chosen ?? carry, in: placement.layout)
            if !resizeOnly, case .tucked = landing { float.isTucked = true }
            dragOffset = .zero
            pinch = 1
            held = nil
        }
    }

    /// The tab slides up and down its edge with the finger and stays where it is dropped. A pull in
    /// from the edge brings the window out there.
    private func tabDrag(edge: HorizontalEdge, fromY y: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { tabDragHeight = $0.translation.height }
            .onEnded { value in
                let inward = edge == .leading ? value.translation.width : -value.translation.width
                let dropped = placement.settledHeight(y + value.translation.height, bubble: size)
                withAnimation(motion) {
                    float.choose(CallBubbleSpot(edge: edge, height: dropped), in: placement.layout)
                    float.isTucked = inward <= PresenceTab.size.width * 1.5
                    tabDragHeight = 0
                }
            }
    }
}

/// Centers the window at `center`, like `position`. The call screen's photo and background travel to
/// where the bubble is in its first layout, so there it already has the place its size gives it.
/// Otherwise they start out as far off as the bubble moves once it is measured.
private struct CallWindowPlace: Layout {
    struct Unmeasured {
        let placement: CallBubblePlacement
        let float: CallFloat
        let otherWindow: CGRect?
        let pillHeight: CGFloat
    }

    var center: CGPoint
    let unmeasured: Unmeasured?

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(center.x, center.y) }
        set { center = CGPoint(x: newValue.first, y: newValue.second) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let window = subviews.first else { return }
        let center = unmeasured.map {
            $0.placement.position(
                .voice, float: $0.float, base: window.sizeThatFits(proposal), avoiding: $0.otherWindow,
                pillHeight: $0.pillHeight
            ).center
        } ?? center
        window.place(
            at: CGPoint(x: bounds.minX + center.x, y: bounds.minY + center.y), anchor: .center, proposal: proposal)
    }
}
