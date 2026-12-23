import SwiftUI
import UIKit

/// Fixed parts of the front screen. A message, list row or other scrolling item should
/// never move the partner as it passes underneath.
nonisolated enum PartnerOverlayRegion {
    case writing, controls, avoid, playfield, column, tools, openSpace
    case playerPortrait, boardHeader, boardSideHeader, boardVideo, toolbarAvatar
    /// Comes and goes over any screen, so it is something to keep clear of and never the screen itself.
    case banner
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
    /// The bar of a screen pushed in the front tab. The tab's own screen marks the avatar's place itself.
    private(set) var pushedBar: PartnerOverlayCovers.Bar?
    private(set) var isPushed = false
    /// Where the avatar stood when a screen started to push or pop. It stays until the new one is measured.
    private(set) var heldSlot: CGRect?
    /// The toolbar places of the screen that is on its way out. Its bar reshapes them as it goes.
    private(set) var leaving: Set<ObjectIdentifier> = []

    @ObservationIgnored private var pushes = 0
    /// Each tab's navigation and the screens it last had, the front one last.
    @ObservationIgnored private var stacks: [ObjectIdentifier: [ObjectIdentifier]] = [:]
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
        if leaving.contains(id) { leaving.remove(id) }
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

    /// A screen starts to push or pop in one of the tabs. The new one's marks show only a moment later.
    func willShowScreen(in navigation: UINavigationController, avatarAt slot: CGRect?) {
        let stack = navigation.viewControllers.map(ObjectIdentifier.init)
        let known = stacks.updateValue(stack, forKey: ObjectIdentifier(navigation)) ?? Array(stack.prefix(1))
        // UIKit says the same when a tab comes to the front with the screen it had.
        guard known.last != stack.last else { return refreshPushedBar() }
        let places = Set(marks.filter { $0.value.region == .toolbarAvatar && $0.value.owner == nil }.keys)
        // Going back before the push is over, the screen that was leaving is the one that comes back.
        leaving = stack.count < known.count ? places.subtracting(leaving) : places
        pushes += 1
        let push = pushes
        if let slot { heldSlot = slot }
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            guard push == pushes else { return }
            refreshPushedBar()
            // Going back, the tab's own mark may show only once the pop is over. A new screen's mark
            // swells with the bar's glass until then.
            if isPushed, !marks.contains(where: isToolbarPlace) { return heldSlot = nil }
            try? await Task.sleep(for: .seconds(1))
            if push == pushes { heldSlot = nil }
        }
    }

    /// The front tab's place for the avatar beside its toolbar buttons.
    var toolbarPlace: CGRect? { marks.first(where: isToolbarPlace)?.value.frame }

    private func isToolbarPlace(_ id: ObjectIdentifier, _ mark: Mark) -> Bool {
        mark.region == .toolbarAvatar && mark.owner == nil && !leaving.contains(id)
    }

    /// The screen is in, or a swipe back was let go and the old one stays.
    func didShowScreen(in navigation: UINavigationController, isCancelled: Bool) {
        stacks[ObjectIdentifier(navigation)] = navigation.viewControllers.map(ObjectIdentifier.init)
        pushes += 1
        if isCancelled { leaving = [] }
        refreshPushedBar()
        heldSlot = nil
    }

    func refreshPushedBar() {
        let navigation = PartnerOverlayCovers.pushedNavigation
        let bar = navigation.flatMap(PartnerOverlayCovers.bar(of:))
        if pushedBar != bar { pushedBar = bar }
        if isPushed != (navigation != nil) { isPushed = navigation != nil }
    }

    /// Something whose bar can change is in front.
    var needsFollowing: Bool { isCovered || isPushed }

    /// UIKit doesn't say when a bar's buttons change, such as Edit once a visit is planned, or where a menu opens.
    func followCovers() async {
        while !Task.isCancelled, needsFollowing {
            if isCovered { refreshCovers() }
            if heldSlot == nil { refreshPushedBar() }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}

/// Each tab keeps its own pushed screens, so the front one's bar changes with the tab.
struct PartnerFrontTab: ViewModifier {
    @Environment(\.callBubbleSource) private var model
    @Environment(\.partnerOverlayTabIsActive) private var isActive

    func body(content: Content) -> some View {
        content.onChange(of: isActive) { _, isActive in
            guard isActive, let model else { return }
            DispatchQueue.main.async { model.surroundings.refreshPushedBar() }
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
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.screenWillShow)) { notification in
            guard let navigation = PaeoniaAppWindow.tabNavigation(in: notification) else { return }
            scene.willShowScreen(in: navigation, avatarAt: model.toolbarAvatarSlot)
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.screenDidShow)) { notification in
            guard let navigation = PaeoniaAppWindow.tabNavigation(in: notification) else { return }
            DispatchQueue.main.async { scene.didShowScreen(in: navigation, isCancelled: false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: PaeoniaAppWindow.screenDidCancel)) { notification in
            guard let navigation = PaeoniaAppWindow.tabNavigation(in: notification) else { return }
            DispatchQueue.main.async { scene.didShowScreen(in: navigation, isCancelled: true) }
        }
        .task(id: scene.needsFollowing) { await scene.followCovers() }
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
        presence.hasRoomForAvatar = !result.needsTab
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
