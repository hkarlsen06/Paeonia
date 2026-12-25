import SwiftUI
import Testing
import UIKit
@testable import PaeoniaApp

/// The paywall on screen starts the claim, calls it off, and lets the person in as Restore does.
@MainActor
@Suite(.serialized)
struct PaywallClaimViewTests {
    @Test func aClaimLetsThePersonInOnce() async throws {
        let claims = HeldClaims()
        let screen = try Screen(claims: claims)
        defer { screen.close() }
        #expect(await waitUntil { claims.started == 1 })
        #expect(screen.letIn == 0)
        claims.finish(true)
        #expect(await waitUntil { screen.letIn == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect((claims.started, screen.letIn) == (1, 1))
    }

    @Test func aFailedClaimShowsNothing() async throws {
        let claims = HeldClaims()
        let screen = try Screen(claims: claims)
        defer { screen.close() }
        #expect(await waitUntil { claims.started == 1 })
        claims.finish(false)
        try await Task.sleep(for: .milliseconds(300))
        #expect((claims.started, screen.letIn) == (1, 0))
        #expect(screen.banners.content == nil)
    }

    @Test func aPaywallTheRootOrTheSceneCoversStartsNone() async throws {
        for covered in [Screen.State(claims: false), Screen.State(phase: .inactive), Screen.State(phase: .background)] {
            let claims = HeldClaims()
            let screen = try Screen(claims: claims, state: covered)
            defer { screen.close() }
            try await Task.sleep(for: .milliseconds(300))
            #expect(claims.started == 0)
        }
    }

    @Test func leavingCallsItOffAndComingBackLooksAgain() async throws {
        let claims = HeldClaims()
        let screen = try Screen(claims: claims)
        defer { screen.close() }
        #expect(await waitUntil { claims.started == 1 })
        screen.state.phase = .background
        #expect(await waitUntil { claims.calledOff == 1 })
        screen.state.phase = .active
        #expect(await waitUntil { claims.started == 2 })
        // SwiftUI can miss a change that comes in the same moment as the one before.
        try await Task.sleep(for: .milliseconds(100))
        screen.state.claims = false
        #expect(await waitUntil { claims.calledOff == 2 })
        #expect(screen.letIn == 0)
    }

    @Test func aPurchaseThePersonGivesUpStartsItAgain() async throws {
        let claims = HeldClaims()
        let screen = try Screen(claims: claims)
        defer { screen.close() }
        #expect(await waitUntil { claims.started == 1 })
        let bought = await screen.model.runPurchase {
            #expect(await waitUntil { claims.calledOff == 1 })
            return false
        }
        #expect(!bought)
        #expect(await waitUntil { claims.started == 2 })
        #expect(screen.letIn == 0)
    }
}

/// Runs until the test ends it or the paywall calls it off.
private final class HeldClaims: SubscriptionClaiming {
    private(set) var started = 0
    private(set) var calledOff = 0
    private var result: Bool?

    func claim(for _: SubscriptionClaimant) async -> Bool {
        started += 1
        while !Task.isCancelled {
            if let result { return result }
            try? await Task.sleep(for: .milliseconds(5))
        }
        calledOff += 1
        return false
    }

    // swiftlint:disable:next async_without_await
    func settle() async -> Bool { false }

    func finish(_ result: Bool) { self.result = result }
}

/// The real paywall in a window.
@MainActor
private final class Screen {
    @Observable final class State {
        var claims: Bool
        var phase: ScenePhase

        init(claims: Bool = true, phase: ScenePhase = .active) {
            self.claims = claims
            self.phase = phase
        }
    }

    let state: State
    let banners = PaeoniaBannerCenter()
    let model: PaywallViewModel
    private(set) var letIn = 0
    private let window: UIWindow

    init(claims: HeldClaims, state: State = State()) throws {
        self.state = state
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        window = UIWindow(windowScene: scene)
        let session = DeveloperScenarioFixture.completeSession
        let resolution = AccessRouteResolution(route: .limitedAuthenticated, snapshot: AccessRouteSnapshot(
            userEntitlement: nil, coupleEntitlement: nil, relationshipState: nil, hasPendingInvite: false
        ))
        let claimant = try #require(SubscriptionClaimant(route: .access(session, resolution), isJoiningPartner: false))
        model = PaywallViewModel(
            userID: session.id,
            storeKitService: DeveloperScenarioStoreKitService(blocksProductLoad: true), claims: claims,
            pairingService: DeveloperScenarioPairingService(mode: .ready),
            operationProvider: DeveloperScenarioOperationProvider()
        )
        let paywall = Paywall(state: state, claimant: claimant, session: session, model: model) { [weak self] in
            self?.letIn += 1
        }
        window.rootViewController = UIHostingController(rootView: paywall.environment(banners))
        window.makeKeyAndVisible()
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    private struct Paywall: View {
        let state: State
        let claimant: SubscriptionClaimant
        let session: AuthSession
        let model: PaywallViewModel
        let onLetIn: () -> Void

        var body: some View {
            PaywallView(
                session: session, audience: .unpaired, claimant: state.claims ? claimant : nil,
                onPurchaseConfirmed: onLetIn, joinCodeSubmission: PairingCodeSubmission(accept: { _ in }),
                onSignOut: {}, onUnpaired: {}, onDeleteAccount: {}, viewModel: model,
                locationSharingGateway: nil, privateTopicsGateway: nil, privacySafetyService: nil
            )
            .environment(\.scenePhase, state.phase)
        }
    }
}
