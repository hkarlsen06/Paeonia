import SwiftUI
import UIKit

/// Fixed parts of the front screen. A message, list row or other scrolling item should
/// never move the partner as it passes underneath.
nonisolated enum PartnerOverlayRegion {
    case writing, controls, avoid, playfield, column, tools, openSpace
    case playerPortrait, boardHeader, boardSideHeader, boardVideo, toolbarAvatar
}

extension EnvironmentValues {
    @Entry var partnerOverlayTabIsActive = true
}

extension View {
    func partnerOverlayRegion(_ region: PartnerOverlayRegion, isActive: Bool = true) -> some View {
        background {
            if isActive { PartnerRegionReader(region: region) }
        }
    }

    /// A sheet without a navigation bar has nothing in its top corner, so the partner's avatar can stay
    /// there, where a bar's button would be.
    func partnerAvatarCorner(isEmpty: Bool = true) -> some View {
        overlay(alignment: .topTrailing) {
            Color.clear
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .partnerOverlayRegion(.toolbarAvatar, isActive: isEmpty)
                .padding(PaeoniaSpacing.space16)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct PartnerRegionReader: View {
    let region: PartnerOverlayRegion

    @Environment(\.callBubbleSource) private var model
    @Environment(\.partnerOverlayTabIsActive) private var active
    @Environment(\.partnerOverlayContentScrolls) private var scrolls

    var body: some View {
        if let model, active, !scrolls {
            GeometryReader { proxy in
                PartnerRegionMarker(scene: model.surroundings, region: region, frame: proxy.frame(in: .global))
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Preferences stop at a sheet, and SwiftUI's global space starts over there.
/// Identify the presentation that owns the marker and measure in the app window.
private struct PartnerRegionMarker: UIViewRepresentable {
    let scene: PartnerOverlayScene
    let region: PartnerOverlayRegion
    let frame: CGRect

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.accessibilityElementsHidden = true
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        marker.scene = scene
        marker.region = region
        marker.measuredSize = frame.size
        marker.report()
    }

    static func dismantleUIView(_ marker: Marker, coordinator: ()) {
        marker.removeRegion()
    }

    final class Marker: UIView {
        weak var scene: PartnerOverlayScene?
        // Only the origin needs a view. A full-size UIKit view can obscure the controls
        // it measures from accessibility hit testing even with interaction disabled.
        var measuredSize = CGSize.zero
        var region = PartnerOverlayRegion.avoid
        private var pending = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        func report() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pending = false
                let rect = CGRect(origin: .zero, size: measuredSize)
                guard let window else { return leaveWindow() }
                guard !rect.isEmpty else { return removeRegion() }
                let owner = Array(PaeoniaAppWindow.presentedControllers).last { controller in
                    controller.viewIfLoaded.map { self.isDescendant(of: $0) } == true
                }
                scene?.report(
                    id: ObjectIdentifier(self), region: region, frame: convert(rect, to: window), owner: owner)
            }
        }

        private func leaveWindow() {
            scene?.leaveWindow(ObjectIdentifier(self))
        }

        func removeRegion() {
            let id = ObjectIdentifier(self)
            DispatchQueue.main.async { [weak scene] in scene?.remove(id) }
        }
    }
}

@MainActor @Observable
final class PartnerOverlayScene {
    struct Mark: Equatable {
        let region: PartnerOverlayRegion
        let frame: CGRect
        let owner: ObjectIdentifier?
        /// Marks count in the order they first showed, so a banner that comes later doesn't become the screen.
        let order: Int
    }

    struct Slide: Equatable {
        var progress: CGFloat = 0
        var interactive = false
    }

    @ObservationIgnored var endVisit: ((PartnerOverlayLayout.Visit) -> Void)?
    private(set) var marks: [ObjectIdentifier: Mark] = [:]
    /// The sheet or cover that is the front screen. Nil from when the last one starts to close.
    private(set) var cover: PartnerOverlayCovers.Screen?
    /// The menu, popover, dialog or alert over the front screen.
    private(set) var popup: CGRect?
    /// Something is over the app's screens, or still closing.
    private(set) var isCovered = false
    /// A cover's bar and marks are known a moment after it starts to open. Until then the avatar stays put.
    private(set) var isMeasuring = false
    var slide = Slide()

    @ObservationIgnored private weak var closing: UIViewController?
    @ObservationIgnored private var coverIDs: [ObjectIdentifier] = []
    /// iOS takes a screen out of the window under a full-screen cover. Its marks still say where
    /// everything is when the cover closes.
    @ObservationIgnored private var covered: Set<ObjectIdentifier> = []
    @ObservationIgnored private var nextOrder = 0

    func report(id: ObjectIdentifier, region: PartnerOverlayRegion, frame: CGRect, owner: UIViewController?) {
        covered.remove(id)
        let known = marks[id]
        let mark = Mark(
            region: region, frame: frame, owner: owner.map(ObjectIdentifier.init), order: known?.order ?? nextOrder)
        if known == nil { nextOrder += 1 }
        if known != mark { marks[id] = mark }
        if owner != nil, cover?.id == mark.owner { refreshCovers() }
    }

    func leaveWindow(_ id: ObjectIdentifier) {
        if isCovered { covered.insert(id) } else { remove(id) }
    }

    func remove(_ id: ObjectIdentifier) {
        covered.remove(id)
        guard marks[id] != nil else { return }
        marks[id] = nil
        endVisit?(.screen(id))
    }

    func open(_ controller: UIViewController) {
        refreshCovers(opening: controller)
        isMeasuring = true
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            refreshCovers()
            isMeasuring = false
        }
    }

    /// The cover no longer counts once it starts to close, or once the finger that swipes it lets it go.
    func close(_ controller: UIViewController) {
        guard let swipe = controller.transitionCoordinator, swipe.isInteractive else {
            closing = controller
            return refreshCovers()
        }
        swipe.notifyWhenInteractionChanges { [weak self, weak controller] context in
            guard !context.isCancelled else { return }
            self?.closing = controller
            self?.refreshCovers()
        }
    }

    func didClose() {
        closing = nil
        refreshCovers()
        guard !isCovered else { return }
        covered.forEach(remove)
    }

    func refreshCovers(opening: UIViewController? = nil) {
        let covers = PartnerOverlayCovers(opening: opening, closing: closing)
        if cover != covers.screen { cover = covers.screen }
        if popup != covers.popup { popup = covers.popup }
        let isUp = opening != nil || PaeoniaAppWindow.isCovered
        if isCovered != isUp { isCovered = isUp }
        let gone = coverIDs.filter { !covers.ids.contains($0) }
        coverIDs = covers.ids
        gone.forEach { endVisit?(.screen($0)) }
    }

    /// UIKit doesn't say when a bar's buttons change, such as Edit once a visit is planned, or where a menu opens.
    func followCovers() async {
        while !Task.isCancelled, isCovered {
            refreshCovers()
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

extension View {
    func followingPartnerCovers(_ model: CallOverlayModel) -> some View {
        let scene = model.surroundings
        return onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverWillOpen)) { notification in
            if let controller = PaeoniaAppWindow.cover(in: notification) { scene.open(controller) }
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverWillClose)) { notification in
            if let controller = PaeoniaAppWindow.cover(in: notification) { scene.close(controller) }
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.coverDidClose)) { _ in
            // The cover may still be up while this posts, so look once it is out.
            DispatchQueue.main.async { scene.didClose() }
        }
        .task(id: scene.isCovered) { await scene.followCovers() }
        .onPreferenceChange(PaeoniaBannerBottomEdgeKey.self) { model.controlsTop = $0 }
        .onPreferenceChange(CallBubbleBottomEdgeKey.self) { model.panelTop = $0 }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in scene.refreshCovers() }
    }
}

struct CallBubbleBottomEdgeKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        guard let next = nextValue() else { return }
        value = value.map { min($0, next) } ?? next
    }
}

extension View {
    /// Where the bubble must stay above, in global coordinates, such as the top of the game chat
    /// panel. The bubble also stays above the bottom controls that `paeoniaBannerBottomEdge` reports,
    /// such as a chat's composer.
    func callBubbleBottomEdge(_ edge: CGFloat?) -> some View {
        preference(key: CallBubbleBottomEdgeKey.self, value: edge)
    }
}

extension CallOverlayModel {
    func showAvatar(at result: PartnerPosition) {
        avatarSpot = result.spot
        isDocked = result.docked
        avatarNeedsTab = result.needsTab
    }

    func endVisit(_ visit: PartnerOverlayLayout.Visit) {
        if bubble.adjustments[visit] != nil { bubble.adjustments[visit] = nil }
        if screenWindow?.adjustments[visit] != nil { screenWindow?.adjustments[visit] = nil }
    }

    func placement(in proxy: GeometryProxy, over ground: PartnerOverlayLayout.Ground = .front) -> CallBubblePlacement {
        placement(in: proxy.frame(in: .global), over: ground)
    }

    func placement(in frame: CGRect, over ground: PartnerOverlayLayout.Ground = .front) -> CallBubblePlacement {
        let layout = PartnerOverlayLayout(
            scene: surroundings, frame: frame, controlsTop: controlsTop, panelTop: panelTop, ground: ground)
        return CallBubblePlacement(size: frame.size, layout: layout)
    }
}
