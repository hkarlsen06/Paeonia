import SwiftUI
import UIKit

@MainActor @Observable
final class PartnerOverlayScene: PartnerRegionTracking {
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
    /// The cover grows out of something on the screen, and its marks are known once it is open.
    var isCoverGrowing = false
    /// The avatar stands in for the partner's own picture on the front screen.
    var avatarIsInPicture = false
    var keepsAvatarStill: Bool { isMeasuring || isCoverGrowing }
    var slide = Slide()
    /// How far a finger has dragged the game chat's panel down, from open to gone.
    var panelDrag = Slide()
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
    /// The avatar's places in the front cover that are gone, until the new one is marked.
    @ObservationIgnored private var replaced: Set<ObjectIdentifier> = []
    @ObservationIgnored private var nextOrder = 0

    func report(id: ObjectIdentifier, region: PartnerOverlayRegion, frame: CGRect, owner: UIViewController?) {
        covered.remove(id)
        replaced.remove(id)
        let known = marks[id]
        let mark = Mark(
            region: region, frame: frame, owner: owner.map(ObjectIdentifier.init), order: known?.order ?? nextOrder)
        if known == nil { nextOrder += 1 }
        if known != mark { marks[id] = mark }
        if owner != nil, cover?.id == mark.owner { refreshCovers() }
    }

    func report(id: ObjectIdentifier, region: PartnerOverlayRegion, frame: CGRect, from view: UIView) {
        let owner = Array(PaeoniaAppWindow.presentedControllers).last { controller in
            controller.viewIfLoaded.map { view.isDescendant(of: $0) } == true
        }
        report(id: id, region: region, frame: frame, owner: owner)
    }

    func leaveWindow(_ id: ObjectIdentifier) {
        if isCovered { covered.insert(id) } else { remove(id) }
    }

    func remove(_ id: ObjectIdentifier) {
        covered.remove(id)
        if leaving.contains(id) { leaving.remove(id) }
        guard let mark = marks[id] else { return }
        guard isAvatarPlace(mark), let cover, mark.owner == cover.id else { return drop(id) }
        // From one story to the next the avatar's place can be gone before the new one is marked. With
        // no place at all it would start to tuck away.
        replaced.insert(id)
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            if replaced.remove(id) != nil { drop(id) }
        }
    }

    private func drop(_ id: ObjectIdentifier) {
        marks[id] = nil
        endVisit?(.screen(id))
    }

    private func isAvatarPlace(_ mark: Mark) -> Bool {
        mark.region == .toolbarAvatar || mark.region == .partnerPicture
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

    /// The front cover runs its own closing move, such as a story that shrinks back into its avatar.
    func closeFront() {
        if let front = Array(PaeoniaAppWindow.presentedControllers).last { close(front) }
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
        if visit == .gameChat { surroundings.panelDrag = .init() }
        if bubble.adjustments[visit] != nil { bubble.adjustments[visit] = nil }
        if screenWindow?.adjustments[visit] != nil { screenWindow?.adjustments[visit] = nil }
    }

    /// With `underPanel`, as if the game chat's panel were gone.
    func placement(
        in proxy: GeometryProxy, over ground: PartnerOverlayLayout.Ground = .front, underPanel: Bool = false
    ) -> CallBubblePlacement {
        placement(in: proxy.frame(in: .global), over: ground, underPanel: underPanel)
    }

    func placement(
        in frame: CGRect, over ground: PartnerOverlayLayout.Ground = .front, underPanel: Bool = false
    ) -> CallBubblePlacement {
        let layout = PartnerOverlayLayout(
            scene: surroundings, frame: frame, controlsTop: controlsTop, panelTop: underPanel ? nil : panelTop,
            ground: ground)
        return CallBubblePlacement(size: frame.size, layout: layout)
    }
}
