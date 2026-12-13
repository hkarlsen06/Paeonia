import AppIntents
import ClerkKit
import Intents
import SwiftUI

@main
struct PaeoniaApp: App {
    @UIApplicationDelegateAdaptor(PaeoniaAppDelegate.self) private var appDelegate
    @State private var deepLink: PaeoniaDeepLink?
    @State private var pendingJoinInvite = UserDefaultsPairingJoinInviteStore.shared.loadInvite()
    @State private var notificationRouter = PaeoniaNotificationRouter.shared
    @State private var gateMonitor = AppGateMonitor.shared
    @Environment(\.scenePhase) private var scenePhase
    /// Built once, in `init` or at the first unlock after a restart. `RootView`'s initializer runs
    /// on every update of this body, so defaults built there would be made and thrown away each time.
    @State private var root: LaunchedRoot?
    private let usesClerk: Bool
    #if DEBUG
    @State private var developerDestination = DeveloperScenarioLaunch.destination()
    #endif

    init() {
        // Clerk must be configured before anything reads `Clerk.shared`. An empty
        // publishable key leaves it unconfigured and auth reports itself unavailable.
        // The view models below read it, so they are created after this call.
        let usesClerk = !Self.isHostingUnitTests && PaeoniaClerk.configureIfPossible()
        if !Self.isHostingUnitTests {
            PaeoniaAnalytics.configure()
        }
        self.usesClerk = usesClerk
        // A ring or a significant move can start the app before the first unlock after a restart,
        // when the local store cannot open. Calls ring without it, so the root waits for the unlock.
        // Developer scenarios supply their own models. Returning to the app
        // from the catalog creates the real root in launchRootIfReadable().
        if Self.opensProductionRoot, PaeoniaLocalStore.isReadable {
            _root = State(initialValue: LaunchedRoot(usesClerk: usesClerk))
        }
    }

    var body: some Scene {
        WindowGroup {
            gatedContent
            .modifier(PaeoniaInterfacePreferences())
            .modifier(PaeoniaPetalShowerHost())
            .modifier(PaeoniaScreenWaveHost())
            .modifier(PaeoniaContrastPreference())
            .environment(CallCenter.shared)
            .onChange(of: scenePhase, initial: true) { _, phase in watchGate(in: phase) }
            // A call back from the Phone app's Recents, or a call asked of Siri, reaches
            // `PaeoniaSceneDelegate`, because a scene delegate takes user activities from SwiftUI.
            .onOpenURL { url in
                if let deepLink = PaeoniaDeepLink(url) {
                    self.deepLink = deepLink
                    return
                }

                if let invite = PairingJoinURL.inviteCode(from: url).flatMap(PendingJoinInvite.init(code:)) {
                    pendingJoinInvite = invite
                }
            }
            .onChange(of: pendingJoinInvite) { _, invite in
                if let invite {
                    UserDefaultsPairingJoinInviteStore.shared.saveInvite(invite)
                } else {
                    UserDefaultsPairingJoinInviteStore.shared.clearInvite()
                }
            }
            // Tapped notifications route through the same typed deep-link path
            // as app URLs, so launches, widgets, and pushes share navigation.
            .onChange(of: notificationRouter.pendingDeepLink, initial: true) { _, deepLink in
                guard let deepLink else {
                    return
                }

                self.deepLink = deepLink
                notificationRouter.consumePendingDeepLink()
            }
        }
    }

    /// Unit tests run inside this app. The real app would sign in, sync and write
    /// the same local stores the tests use, and slow every test run down.
    static let isHostingUnitTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Whether the app opens the real root. Developer scenarios open their own
    /// screens and must not start a sign-in check.
    static var opensProductionRoot: Bool {
        #if DEBUG
        if case .production = DeveloperScenarioLaunch.destination() {
            return true
        }
        return false
        #else
        true
        #endif
    }

    /// Instead of the app, not over it: a sheet or cover presented from the root would sit above an
    /// overlay. `root` stays alive, so the app comes back as it was.
    @ViewBuilder
    private var gatedContent: some View {
        if gateMonitor.gate == .open {
            appContent
        } else {
            AppGateScreen(gate: gateMonitor.gate)
        }
    }

    private func watchGate(in phase: ScenePhase) {
        guard !Self.isHostingUnitTests, Self.opensProductionRoot else { return }
        if phase == .active {
            gateMonitor.start()
        } else {
            gateMonitor.stop()
        }
    }

    @ViewBuilder
    private var appContent: some View {
        if Self.isHostingUnitTests {
            Color.clear
        } else {
            launchedContent
        }
    }

    @ViewBuilder
    private var launchedContent: some View {
        #if DEBUG
        Group {
            switch developerDestination {
            case .production:
                productionRoot
            case .menu:
                DeveloperScenarioMenu {
                    developerDestination = .production
                }
            case .scenario(let scenario):
                DeveloperScenarioHost(scenario: scenario) {
                    developerDestination = .menu
                }
            case .tour:
                DeveloperScenarioTour()
            }
        }
        // The production root too, so the App Store captures, which drive the app through
        // an XCTest runner that counts as assistive technology, can hide the optional tools.
        .modifier(DeveloperAssistiveTechnologyEnvironment())
        #else
        productionRoot
        #endif
    }

    /// Whether Clerk still holds an active session, read from its observable
    /// state without a network call. `nil` until Clerk has loaded, so a cold
    /// launch is never mistaken for a sign-out.
    @MainActor
    static func clerkSessionIsActive() -> Bool? {
        guard Clerk.shared.isLoaded else {
            return nil
        }
        return PaeoniaClerk.currentAccountID() != nil
    }

    @ViewBuilder
    private var productionRoot: some View {
        if let root {
            RootView(
                deepLink: $deepLink,
                pendingJoinInvite: $pendingJoinInvite,
                viewModel: root.viewModel,
                locationViewModel: root.locationViewModel
            )
            .environment(\.mediaAlternativeEditingService, MediaAlternativeEditingService.live())
        } else {
            Color.clear
                .onAppear(perform: launchRootIfReadable)
                .onReceive(NotificationCenter.default.publisher(
                    for: UIApplication.protectedDataDidBecomeAvailableNotification
                )) { _ in launchRootIfReadable() }
        }
    }

    private func launchRootIfReadable() {
        guard root == nil, PaeoniaLocalStore.isReadable else { return }
        root = LaunchedRoot(usesClerk: usesClerk)
    }
}

/// The root's view models, which open the local store.
@MainActor
private struct LaunchedRoot {
    let viewModel: RootViewModel
    let locationViewModel = LocationMapViewModel()

    init(usesClerk: Bool) {
        let sessionIsActive: (@MainActor () -> Bool?)? = usesClerk ? PaeoniaApp.clerkSessionIsActive : nil
        let appleIsLinked: (@MainActor () async -> Bool)? = usesClerk ? ClerkSignInMethodLinker.appleIsLinked : nil
        viewModel = RootViewModel(
            authProviderSessionIsActive: sessionIsActive,
            appleIsLinked: appleIsLinked,
            storedSessionIsReadable: { ClerkKeychainState.current() != .locked }
        )
        guard usesClerk, PaeoniaApp.opensProductionRoot else { return }
        // The launch call and its Clerk token take a while. Starting them now
        // lets them run while the scene is set up, instead of after it.
        viewModel.beginLaunch()
        // Siri and Spotlight act for the account the root signs in. Intents can launch the
        // app in the background, so the index follows writes without a screen.
        SiriAppContext.shared.connect(to: viewModel)
        SiriEntityIndexer.shared.start()
        // A push that starts the partner's game activity launches the app in the background.
        LiveActivityTokenService.shared.resumeAfterLaunch()
        #if SIRI_AI
        if #available(iOS 27.3, *) {
            PaeoniaChatShortcuts.updateAppShortcutParameters()
        }
        #endif
    }
}

/// Also covers native controls presented from sheets and full-screen covers.
private struct PaeoniaInterfacePreferences: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .tint(.paeoniaAccentPrimary)
            .symbolEffectsRemoved(reduceMotion)
    }
}
