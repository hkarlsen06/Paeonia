import SwiftUI
import UIKit

/// On iPad the tab bar sits at the top, and the selected tab's navigation bar shares its
/// row. A tab view that appears in a window already on screen, as it does after launch or
/// pairing, puts that tab's bar on its own row below instead, until the tab changes or the
/// window's width class does. So the tab view shows another tab, drawn empty so its screen
/// neither appears nor counts as seen, and returns to the selected tab once the empty one is
/// up. The tab view stays hidden meanwhile.
///
/// A pass made while the launch overlay or the tabs' copy of it (`LaunchScreenHold`)
/// covers the tabs leaves the bar where it is, so it waits until neither does. Until the
/// pass is over the tabs stay hidden and their content holds its launch entrance, so the
/// overlay fades to the plain background and Home fades in with its bar already in place.
extension MainTabView {
    /// The tabs wait for the pass. Only an iPad makes one.
    var isWaitingForPassThrough: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && tabPassThrough != .done
    }

    /// The camera never becomes the selection. It opens over the tab that is showing.
    var tabViewSelection: Binding<MainTabBarItem> {
        Binding(get: { .tab(tabPassThrough.passingTab ?? selection.wrappedValue) }, set: { item in
            switch item {
            case let .tab(tab): selectTab(tab)
            case .camera: openCamera()
            }
        })
    }

    @ViewBuilder
    func tabRoot(for tab: MainTab) -> some View {
        if tab == tabPassThrough.passingTab {
            Color.clear.onAppear { tabPassThrough = .done }
        } else {
            content(for: tab)
        }
    }

    /// Runs once, after the launch overlay has gone, and never again when a cover over the
    /// tabs closes.
    func passThroughTab() async {
        guard tabPassThrough == .pending, !launchScreenCoversTabs else { return }
        guard UIDevice.current.userInterfaceIdiom == .pad,
              let other = MainTab.allCases.first(where: { $0 != selection.wrappedValue })
        else {
            tabPassThrough = .done
            return
        }
        tabPassThrough = .passing(other)
        // The empty tab ends the pass as it appears. This ends it if the tab never does,
        // so the tabs can't stay hidden.
        try? await Task.sleep(for: .seconds(1))
        tabPassThrough = .done
    }
}

enum TabPassThrough: Equatable {
    case pending
    case passing(MainTab)
    case done

    var passingTab: MainTab? {
        if case let .passing(tab) = self { tab } else { nil }
    }
}

/// Home measures the cards and places the portraits before the first reveal, both on
/// cold launch and after pairing. A missing snapshot must not keep the app covered.
extension MainTabView {
    var isWaitingForTabs: Bool { isWaitingForPassThrough || isWaitingForHomeLayout }

    /// The avatar lives in a second window. Reveal it with the tab underneath it.
    var tabsRevealed: Bool {
        launchContentRevealed && !isWaitingForTabs && launchScreenHold != .holding && usArrival?.isActive != true
    }

    /// Us is built behind the pairing celebration (`UsArrival`).
    var isBehindCelebration: Bool { usArrival?.coversTabs == true }

    /// The celebration has settled, so the tabs load behind it and are ready for Continue.
    var loadsMayStart: Bool { launchIntroComplete || isBehindCelebration }

    var isWaitingForHomeLayout: Bool {
        guard selection.wrappedValue == .us else { return false }
        return !isHomeLayoutSettled || firstStepsLanding?.isPending == true
    }

    /// The initial map state determines whether the portraits sit in a row or over
    /// the map. The map tiles themselves can load after the page is visible.
    var homeHasFirstLayout: Bool {
        (launchScreenHold != .holding || locationMapState != .loading)
            && dailyChallengeViewModel.homeCardState.kind != .loading && models.visits.hasLoaded
            && milestoneViewModel.isPresentationReady && coupleDatesViewModel.hasLoaded
            && storiesViewModel.hasLoaded
    }

    /// Start when the tabs can run their loads. Rebuilding a view or opening
    /// the question keeps the same deadline.
    func startHomeLayoutWait() -> ContinuousClock.Instant {
        if let homeLayoutDeadline { return homeLayoutDeadline }
        let limit = launchScreenHold == .holding ? TodaysQuestionCheck.launchScreenWait : .seconds(2)
        let deadline = ContinuousClock.now + limit
        homeLayoutDeadline = deadline
        return deadline
    }

    /// A change of readiness can end the wait early, but it never restarts the clock.
    func settleHomeLayout() async {
        guard !isHomeLayoutSettled else { return }
        guard selection.wrappedValue == .us, !homeHasFirstLayout else {
            isHomeLayoutSettled = true
            return
        }
        try? await Task.sleep(until: startHomeLayoutWait())
        guard !Task.isCancelled else { return }
        isHomeLayoutSettled = true
    }
}

extension View {
    /// Hides the tab view until its pass is over and Home's first layout is in, then fades it
    /// in and cues its content's launch entrance (`launchEntrance(order:)`).
    func revealedAfterPassThrough(_ tabs: MainTabView) -> some View {
        let isWaiting = tabs.isWaitingForTabs || tabs.isBehindCelebration
        // After the celebration the plum over Us opens instead (`UsArrivalCover`).
        let fades = !tabs.reduceMotion && tabs.launchScreenHold == .done && tabs.usArrival?.isHolding != true
        // Home's entrance also waits for the tabs' copy of the launch screen to start fading.
        return environment(\.launchContentRevealed, tabs.tabsRevealed)
            .onChange(of: tabs.isWaitingForTabs, initial: true) { _, isWaiting in
                tabs.usArrival?.tabsAreReady = !isWaiting
            }
            // Hidden changes land in place, so nothing still moves once the tabs fade in.
            .transaction { transaction in
                guard isWaiting || tabs.launchScreenHold == .holding else { return }
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .animation(fades ? PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionDefault) : nil) {
                $0.opacity(isWaiting ? 0 : 1)
            }
            .task(id: tabs.launchScreenCoversTabs) { await tabs.passThroughTab() }
            .allowsHitTesting(!isWaiting)
            .accessibilityHidden(isWaiting)
            .background { TabsAccessibilityHiding(isHidden: isWaiting) }
            .task(id: tabs.homeHasFirstLayout) {
                await tabs.settleHomeLayout()
            }
    }
}

/// `accessibilityHidden` does not reach the screens inside a `TabView`, which is a UIKit controller.
/// Without this, VoiceOver finds all of Us behind the pairing celebration, before Continue.
private struct TabsAccessibilityHiding: UIViewControllerRepresentable {
    let isHidden: Bool

    func makeUIViewController(context _: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context _: Context) {
        controller.isHidden = isHidden
        controller.apply()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator _: ()) {
        controller.isHidden = false
        controller.apply()
    }

    final class Controller: UIViewController {
        var isHidden = false
        /// The view this one hid, so the same one is always shown again.
        private weak var hiddenView: UIView?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
        }

        // The tab view can join the screen after this controller.
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            apply()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        func apply() {
            guard isHidden else {
                hiddenView?.accessibilityElementsHidden = false
                hiddenView = nil
                return
            }
            guard hiddenView == nil, let tabs = parent.flatMap(Self.tabBarController) else { return }
            tabs.view.accessibilityElementsHidden = true
            hiddenView = tabs.view
        }

        private static func tabBarController(in controller: UIViewController) -> UITabBarController? {
            if let tabs = controller as? UITabBarController { return tabs }
            return controller.children.lazy.compactMap { tabBarController(in: $0) }.first
        }
    }
}
